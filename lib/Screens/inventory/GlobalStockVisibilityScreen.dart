import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../services/inventory/central_kitchen_service.dart';
import 'package:provider/provider.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/inventory/stock_status.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../services/inventory/replenishment_service.dart';
import '../../services/export/csv_export_service.dart';
import '../../constants.dart';
import '../purchases/CreatePurchaseOrderScreen.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';

class _Debouncer {
  final int milliseconds;
  VoidCallback? action;
  Timer? _timer;

  _Debouncer({required this.milliseconds});

  void run(VoidCallback action) {
    if (_timer != null) {
      _timer!.cancel();
    }
    _timer = Timer(Duration(milliseconds: milliseconds), action);
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

String _safeStockText(dynamic value, {String fallback = ''}) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? fallback : text;
}

String _stockQty(double value) {
  final safe = value.isFinite ? value : 0.0;
  return safe.toStringAsFixed(safe == safe.roundToDouble() ? 0 : 1);
}

bool _safeBool(dynamic value) {
  return value == true || value?.toString().toLowerCase() == 'true';
}

bool _isActiveBranch(Map<String, dynamic> branch) {
  return branch['isActive'] != false && branch['active'] != false;
}

String _branchName(Map<String, dynamic>? branch, {String fallback = ''}) {
  if (branch == null) return fallback;
  return _safeStockText(
    branch['name'] ?? branch['branchName'],
    fallback: fallback,
  );
}

List<Map<String, dynamic>> _safeStockItems(dynamic raw) {
  if (raw is! Iterable) return <Map<String, dynamic>>[];
  final items = <Map<String, dynamic>>[];
  for (final item in raw) {
    if (item is Map) {
      items.add(Map<String, dynamic>.from(item));
    }
  }
  return items;
}

void _showStockNotice(BuildContext context, String message) {
  showAppErrorDialog(context, Exception(message));
}

/// ═══════════════════════════════════════════════════════════════════════════
/// GLOBAL STOCK VISIBILITY SCREEN
/// ═══════════════════════════════════════════════════════════════════════════
/// Network-wide stock grid showing every ingredient's stock breakdown across
/// all branches. Supports search, category filter, status filter, and
/// drill-down into per-branch stock breakdown panels.
/// ═══════════════════════════════════════════════════════════════════════════
class GlobalStockVisibilityScreen extends StatefulWidget {
  const GlobalStockVisibilityScreen({super.key});

  @override
  State<GlobalStockVisibilityScreen> createState() =>
      _GlobalStockVisibilityScreenState();
}

class _GlobalStockVisibilityScreenState
    extends State<GlobalStockVisibilityScreen> {
  final ReplenishmentService _replenishmentService = ReplenishmentService();
  final CentralKitchenService _ckService = CentralKitchenService();
  final TextEditingController _searchController = TextEditingController();
  final _Debouncer _debouncer = _Debouncer(milliseconds: 300);

  String _searchQuery = '';
  String _categoryFilter = 'all';
  String _statusFilter = 'all';
  String? _selectedIngredientId;
  Stream<Map<String, String>>? _branchNamesStream;
  Stream<List<NetworkStockSummary>>? _networkStockStream;
  String _networkStreamKey = '';

  Stream<List<NetworkStockSummary>> _getNetworkStockStream(
    List<String> branchIds,
    Map<String, String> branchNames,
    bool isSuperAdmin,
  ) {
    final sortedBranches = List<String>.from(branchIds)..sort();
    final sortedNames = branchNames.keys.toList()..sort();
    final key =
        '${sortedBranches.join('|')}::$isSuperAdmin::${sortedNames.join(',')}';
    if (_networkStockStream == null || _networkStreamKey != key) {
      _networkStreamKey = key;
      _networkStockStream = _replenishmentService.streamNetworkStock(
        branchIds: branchIds,
        branchNames: branchNames,
        isSuperAdmin: isSuperAdmin,
      );
    }
    return _networkStockStream!;
  }

  @override
  void initState() {
    super.initState();
    _branchNamesStream = _replenishmentService.streamBranchNames();
  }

  @override
  void dispose() {
    _debouncer.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.watch<UserScopeService>();
    // For Network Stock, we show all ingredients the user has access to,
    // bypassing the active branch filter to provide a full network overview.
    final branchIds = userScope.branchIds;

    return StreamBuilder<Map<String, String>>(
        stream: _branchNamesStream,
        builder: (context, branchSnap) {
          if (branchSnap.hasError) {
            return _buildUnavailableState(
              theme,
              'Stock network unavailable',
              'Branch metadata could not refresh. Please reload or try again.',
            );
          }
          if (!branchSnap.hasData) {
            return const QoreAnalyticsSkeleton(showChart: false, tableRows: 7);
          }

          final branchNames = branchSnap.data ?? const <String, String>{};

          return StreamBuilder<List<NetworkStockSummary>>(
            stream: _getNetworkStockStream(
              branchIds,
              branchNames,
              userScope.isSuperAdmin,
            ),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return _buildUnavailableState(
                  theme,
                  'Stock network unavailable',
                  'Inventory data could not refresh. Please reload or try again.',
                );
              }
              if (!snapshot.hasData) {
                return const _ShimmerGrid();
              }

              final allItems = snapshot.data!;

              // Apply filters
              var filtered = allItems.where((item) {
                if (_searchQuery.isNotEmpty &&
                    !item.ingredientName.toLowerCase().contains(_searchQuery) &&
                    !item.category.toLowerCase().contains(_searchQuery)) {
                  return false;
                }
                if (_categoryFilter != 'all' &&
                    item.category != _categoryFilter) {
                  return false;
                }
                if (_statusFilter != 'all') {
                  switch (_statusFilter) {
                    case 'critical':
                      return item.worstStatus == StockStatus.outOfStock ||
                          item.worstStatus == StockStatus.critical;
                    case 'low':
                      return item.worstStatus == StockStatus.low;
                    case 'below_par':
                      return item.worstStatus == StockStatus.belowPar;
                    case 'normal':
                      return item.worstStatus == StockStatus.normal;
                    case 'overstocked':
                      return item.worstStatus == StockStatus.overstocked;
                  }
                }
                return true;
              }).toList();

              final categories =
                  allItems.map((i) => i.category).toSet().toList()..sort();
              final visibleBranches =
                  branchIds.isNotEmpty ? branchIds : branchNames.keys.toList();

              // Stats
              final criticalCount = allItems
                  .where((i) =>
                      i.worstStatus == StockStatus.outOfStock ||
                      i.worstStatus == StockStatus.critical)
                  .length;
              final lowCount = allItems
                  .where((i) => i.worstStatus == StockStatus.low)
                  .length;
              final belowParCount = allItems
                  .where((i) => i.worstStatus == StockStatus.belowPar)
                  .length;

              return LayoutBuilder(
                builder: (context, constraints) {
                  final hasSelection = _selectedIngredientId != null;
                  final useBottomDetail = hasSelection &&
                      constraints.maxWidth < 950 &&
                      constraints.maxHeight >= constraints.maxWidth;
                  final bottomDetailHeight = (constraints.maxHeight * 0.56)
                      .clamp(320.0, 520.0)
                      .toDouble();
                  final mainGrid = Column(
                    children: [
                      _buildFilterBar(
                        theme: theme,
                        isDark: isDark,
                        primary: primary,
                        categories: categories,
                        criticalCount: criticalCount,
                        lowCount: lowCount,
                        belowParCount: belowParCount,
                        userScope: userScope,
                        filteredItems: filtered,
                        visibleBranches: visibleBranches,
                        branchNames: branchNames,
                      ),
                      Expanded(
                        child: filtered.isEmpty
                            ? _buildEmptyState(theme)
                            : _buildStockGrid(theme, isDark, primary, filtered,
                                visibleBranches, branchNames),
                      ),
                    ],
                  );

                  if (useBottomDetail) {
                    return Column(
                      children: [
                        Expanded(flex: 3, child: mainGrid),
                        Divider(height: 1, color: theme.dividerColor),
                        SizedBox(
                          height: bottomDetailHeight,
                          child: _buildDetailPanel(
                              theme, isDark, primary, allItems, branchNames),
                        ),
                      ],
                    );
                  }

                  return Row(
                    children: [
                      Expanded(
                        flex: hasSelection ? 3 : 1,
                        child: mainGrid,
                      ),
                      if (hasSelection) ...[
                        const VerticalDivider(width: 1),
                        Expanded(
                          flex: 2,
                          child: _buildDetailPanel(
                              theme, isDark, primary, allItems, branchNames),
                        ),
                      ],
                    ],
                  );
                },
              );
            },
          );
        });
  }

  Widget _buildFilterBar({
    required ThemeData theme,
    required bool isDark,
    required Color primary,
    required List<String> categories,
    required int criticalCount,
    required int lowCount,
    required int belowParCount,
    required UserScopeService userScope,
    required List<NetworkStockSummary> filteredItems,
    required List<String> visibleBranches,
    required Map<String, String> branchNames,
  }) {
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    final categoryItems = SafeDropdown.uniqueItems(
      [
        const DropdownMenuItem<String>(
            value: 'all', child: Text('All Categories')),
        ...categories.map(
          (c) => DropdownMenuItem<String>(
            value: c,
            child: Text(IngredientModel.categoryLabel(c)),
          ),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      decoration: BoxDecoration(
        color: cardBg,
        border: Border(bottom: BorderSide(color: glassBorder)),
      ),
      child: Column(
        children: [
          // Status chips and actions wrap on 10-inch tablets instead of
          // squeezing the branch/task controls off-screen.
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _statusChip('All', 'all', Icons.grid_view, primary, theme),
              _statusChip('Critical ($criticalCount)', 'critical', Icons.error,
                  Colors.red, theme),
              _statusChip('Low ($lowCount)', 'low', Icons.warning,
                  Colors.orange, theme),
              _statusChip('Below PAR ($belowParCount)', 'below_par',
                  Icons.trending_down, Colors.amber, theme),
              _statusChip(
                  'Normal', 'normal', Icons.check_circle, Colors.green, theme),
              // Category dropdown
              Container(
                constraints: const BoxConstraints(maxWidth: 220),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  border: Border.all(
                      color: isDark
                          ? const Color(0xFF3C4043).withOpacity(0.15)
                          : Colors.black.withOpacity(0.06)),
                  borderRadius: BorderRadius.circular(16),
                  color: isDark
                      ? const Color(0xFF202124)
                      : const Color(0xFFF9FAFB),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: SafeDropdown.value(
                      _categoryFilter,
                      categoryItems,
                      fallback: 'all',
                    ),
                    isDense: true,
                    style: TextStyle(
                        fontSize: 14, color: theme.textTheme.bodyMedium?.color),
                    items: categoryItems,
                    onChanged: (v) =>
                        setState(() => _categoryFilter = v ?? 'all'),
                  ),
                ),
              ),
              // Pending tasks button
              _buildPendingTasksButton(theme, primary, userScope),
              // Export button
              OutlinedButton.icon(
                onPressed: filteredItems.isEmpty
                    ? null
                    : () => _exportNetworkStock(
                          context,
                          filteredItems,
                          visibleBranches,
                          branchNames,
                        ),
                icon: const Icon(Icons.download_rounded, size: 16),
                label: const Text('Export Matrix'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Search
          TextField(
            controller: _searchController,
            style: TextStyle(
                fontSize: 14, color: theme.textTheme.bodyLarge?.color),
            decoration: InputDecoration(
              hintText: 'Search ingredients across the network...',
              hintStyle: TextStyle(
                  fontSize: 14,
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
              prefixIcon: Icon(Icons.search,
                  size: 20,
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
              filled: true,
              fillColor:
                  isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none),
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              isDense: true,
            ),
            onChanged: (v) {
              _debouncer.run(() {
                setState(() => _searchQuery = v.toLowerCase());
              });
            },
          ),
        ],
      ),
    );
  }

  Future<void> _exportNetworkStock(
    BuildContext context,
    List<NetworkStockSummary> items,
    List<String> visibleBranches,
    Map<String, String> branchNames,
  ) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Export Network Stock Matrix',
            style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.table_view, color: Colors.green),
              title: const Text('CSV Format (.csv)'),
              subtitle: const Text('Spreadsheet compatible format'),
              onTap: () => Navigator.pop(ctx, 'csv'),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf, color: Colors.red),
              title: const Text('PDF Format (.pdf)'),
              subtitle: const Text('Printable matrix document'),
              onTap: () => Navigator.pop(ctx, 'pdf'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;

    final nowStr = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());

    if (choice == 'csv') {
      final rows = <List<dynamic>>[];
      final header = [
        'Ingredient Name',
        'Category',
        'Unit',
        'Unit Cost (QAR)',
        'Total On-Hand',
        'Total Reserved',
        'Total In-Transit',
        'Total Available',
        'Network Value (QAR)',
        'Worst Status',
        ...visibleBranches.map((b) => '${branchNames[b] ?? b} (Available)'),
      ];
      rows.add(header);

      for (final item in items) {
        final row = [
          item.ingredientName,
          IngredientModel.categoryLabel(item.category),
          item.unit,
          item.costPerUnit,
          item.totalOnHand,
          item.totalReserved,
          item.totalInTransit,
          item.totalAvailable,
          item.totalValue,
          item.worstStatus.label,
          ...visibleBranches.map((b) {
            final bs = item.perBranch[b];
            return bs != null ? bs.available : 0.0;
          }),
        ];
        rows.add(row);
      }

      await CsvExportService.exportCustomRows(
        context,
        'Network_Stock_Matrix_$nowStr.csv',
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
                        width: 38,
                        height: 38,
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
                        pw.Text('Global Network Stock Matrix',
                            style: pw.TextStyle(
                                fontSize: 16, fontWeight: pw.FontWeight.bold)),
                        pw.Text('Chowking Restaurant Management',
                            style: const pw.TextStyle(
                                fontSize: 9, color: PdfColors.grey700)),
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
                  const pw.BoxDecoration(color: PdfColors.deepPurple700),
              cellStyle: const pw.TextStyle(fontSize: 8),
              headers: [
                'Ingredient',
                'Category',
                'On-Hand',
                'Reserved',
                'Available',
                'Status',
                ...visibleBranches.take(5).map((b) => branchNames[b] ?? b),
              ],
              data: items
                  .map((i) => [
                        i.ingredientName,
                        IngredientModel.categoryLabel(i.category),
                        '${i.totalOnHand.toStringAsFixed(2)} ${i.unit}',
                        '${i.totalReserved.toStringAsFixed(2)} ${i.unit}',
                        '${i.totalAvailable.toStringAsFixed(2)} ${i.unit}',
                        i.worstStatus.label,
                        ...visibleBranches.take(5).map((b) {
                          final bs = i.perBranch[b];
                          return bs != null
                              ? bs.available.toStringAsFixed(1)
                              : '-';
                        }),
                      ])
                  .toList(),
            ),
          ],
        ),
      );
      await Printing.layoutPdf(
        onLayout: (format) async => pdf.save(),
        name: 'Network_Stock_Matrix_$nowStr.pdf',
      );
    }
  }

  Widget _statusChip(
      String label, String value, IconData icon, Color color, ThemeData theme) {
    final selected = _statusFilter == value;
    return InkWell(
      onTap: () => setState(() => _statusFilter = value),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color.withOpacity(0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? color : theme.dividerColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 14,
                color: selected ? color : theme.textTheme.bodySmall?.color),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                  color: selected ? color : theme.textTheme.bodySmall?.color,
                )),
          ],
        ),
      ),
    );
  }

  Widget _buildStockGrid(
      ThemeData theme,
      bool isDark,
      Color primary,
      List<NetworkStockSummary> items,
      List<String> branchIds,
      Map<String, String> branchNames) {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final isSelected = _selectedIngredientId == item.ingredientId;

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? primary.withOpacity(isDark ? 0.15 : 0.05)
                : (isDark ? const Color(0xFF303134) : Colors.white),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? primary
                  : (isDark
                      ? const Color(0xFF3C4043).withOpacity(0.15)
                      : Colors.black.withOpacity(0.06)),
              width: isSelected ? 1.5 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? Colors.black.withOpacity(0.15)
                    : Colors.black.withOpacity(0.04),
                blurRadius: 16,
                spreadRadius: -2,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() =>
                _selectedIngredientId = isSelected ? null : item.ingredientId),
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 720) {
                  return _buildCompactStockTile(
                    theme,
                    primary,
                    item,
                    branchIds,
                    branchNames,
                  );
                }
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      // Status indicator
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _statusColor(item.worstStatus),
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Name & category
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.ingredientName,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: theme.textTheme.bodyLarge?.color,
                                ),
                                overflow: TextOverflow.ellipsis),
                            Text(
                                '${IngredientModel.categoryLabel(item.category)} · ${item.unit}',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: theme.textTheme.bodySmall?.color),
                                overflow: TextOverflow.ellipsis),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Per-branch stock bars (scrollable horizontally)
                      Expanded(
                        flex: 4,
                        child: _branchStockStrip(
                          theme,
                          item,
                          branchIds,
                          branchNames,
                          chipWidth: 72,
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Total available
                      SizedBox(
                        width: 70,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text('Total',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: theme.textTheme.bodySmall?.color)),
                            Text(_stockQty(item.totalAvailable),
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: item.totalAvailable < 0
                                      ? Colors.red
                                      : primary,
                                )),
                          ],
                        ),
                      ),
                      if (item.worstStatus != StockStatus.outOfStock) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color:
                                _statusColor(item.worstStatus).withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(item.worstStatus.label,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: _statusColor(item.worstStatus),
                                  letterSpacing: 0.3)),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompactStockTile(
    ThemeData theme,
    Color primary,
    NetworkStockSummary item,
    List<String> branchIds,
    Map<String, String> branchNames,
  ) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 8,
                height: 8,
                margin: const EdgeInsets.only(top: 7),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _statusColor(item.worstStatus),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.ingredientName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${IngredientModel.categoryLabel(item.category)} · ${item.unit}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.textTheme.bodySmall?.color,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('Available',
                      style: TextStyle(
                          fontSize: 11,
                          color: theme.textTheme.bodySmall?.color)),
                  Text(
                    _stockQty(item.totalAvailable),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      color: item.totalAvailable < 0 ? Colors.red : primary,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          _branchStockStrip(theme, item, branchIds, branchNames, chipWidth: 68),
        ],
      ),
    );
  }

  Widget _branchStockStrip(
    ThemeData theme,
    NetworkStockSummary item,
    List<String> branchIds,
    Map<String, String> branchNames, {
    required double chipWidth,
  }) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: branchIds.map((bid) {
          final breakdown = item.perBranch[bid];
          if (breakdown == null) {
            return Container(
              width: chipWidth,
              alignment: Alignment.center,
              child: Text('—',
                  style: TextStyle(
                      fontSize: 12, color: theme.textTheme.bodySmall?.color)),
            );
          }
          final label =
              branchNames[bid]?.split(' ').first ?? bid.split('_').first;
          return Container(
            width: chipWidth,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Column(
              children: [
                Text(
                  label,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color:
                          theme.textTheme.bodySmall?.color?.withOpacity(0.6)),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _statusColor(breakdown.status).withOpacity(0.1),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    _stockQty(breakdown.onHand),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: _statusColor(breakdown.status),
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildDetailPanel(ThemeData theme, bool isDark, Color primary,
      List<NetworkStockSummary> allItems, Map<String, String> branchNames) {
    final item = allItems
        .where((i) => i.ingredientId == _selectedIngredientId)
        .firstOrNull;
    if (item == null) {
      if (_selectedIngredientId != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _selectedIngredientId = null);
        });
      }
      return Center(
          child: Text('Select an ingredient',
              style: TextStyle(color: theme.textTheme.bodySmall?.color)));
    }

    return Container(
      color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
      child: Column(
        children: [
          // Header
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: theme.dividerColor)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.ingredientName,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: theme.textTheme.bodyLarge?.color,
                          )),
                      const SizedBox(height: 6),
                      Text(
                          '${IngredientModel.categoryLabel(item.category)} · ${item.unit} · ${AppConstants.currencySymbol}${item.costPerUnit.toStringAsFixed(2)}/unit',
                          style: TextStyle(
                              fontSize: 14,
                              color: theme.textTheme.bodySmall?.color)),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _selectedIngredientId = null),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
          ),
          // Network summary
          Padding(
            padding: const EdgeInsets.all(16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final tileWidth = constraints.maxWidth < 420
                    ? (constraints.maxWidth - 8) / 2
                    : (constraints.maxWidth - 24) / 4;
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _summaryTile(
                        'On-Hand', item.totalOnHand, Colors.blue, theme,
                        width: tileWidth),
                    _summaryTile(
                        'Reserved', item.totalReserved, Colors.orange, theme,
                        width: tileWidth),
                    _summaryTile(
                        'In-Transit', item.totalInTransit, Colors.indigo, theme,
                        width: tileWidth),
                    _summaryTile(
                        'Available', item.totalAvailable, Colors.green, theme,
                        width: tileWidth),
                  ],
                );
              },
            ),
          ),
          // ── Actions ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final stack = constraints.maxWidth < 360;
                final isCkAllowed = FeatureAccessMatrix.requirementForRouteKey('central_kitchen')
                    .allowsOperational(context.read<AppFeatureService>());
                final request = ElevatedButton.icon(
                  onPressed: () =>
                      _showRequestStockDialog(context, item, branchNames),
                  icon: const Icon(Icons.swap_horiz, size: 16),
                  label: const Text('REQUEST STOCK',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.indigo,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                );
                final procure = ElevatedButton.icon(
                  onPressed: () => _showPurchaseDialog(context, item),
                  icon: const Icon(Icons.shopping_cart_outlined, size: 16),
                  label: const Text('PROCURE',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                );
                if (stack) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (isCkAllowed) ...[
                        request,
                        const SizedBox(height: 8),
                      ],
                      procure,
                    ],
                  );
                }
                return Row(
                  children: [
                    if (isCkAllowed) ...[
                      Expanded(child: request),
                      const SizedBox(width: 12),
                    ],
                    Expanded(child: procure),
                  ],
                );
              },
            ),
          ),
          Divider(color: theme.dividerColor, height: 1),
          // Per-branch breakdown
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text('PER-BRANCH BREAKDOWN',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1,
                      color: theme.textTheme.bodySmall?.color?.withOpacity(0.6),
                    )),
                const SizedBox(height: 12),
                ...item.perBranch.entries.map((entry) {
                  final b = entry.value;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF303134) : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isDark
                            ? const Color(0xFF3C4043).withOpacity(0.15)
                            : Colors.black.withOpacity(0.06),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: isDark
                              ? Colors.black.withOpacity(0.2)
                              : Colors.black.withOpacity(0.04),
                          blurRadius: 16,
                          spreadRadius: -2,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _statusColor(b.status),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(b.branchName,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                    color: theme.textTheme.bodyLarge?.color,
                                  )),
                            ),
                            if (b.status != StockStatus.outOfStock)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color:
                                      _statusColor(b.status).withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(b.status.label,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: _statusColor(b.status),
                                    )),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        // Stock bars
                        _stockBar(
                            'On-Hand',
                            b.onHand,
                            b.parLevel > 0 ? b.parLevel * 1.5 : b.onHand + 10,
                            Colors.blue,
                            theme),
                        const SizedBox(height: 4),
                        _stockBar('Reserved', b.reserved,
                            b.onHand > 0 ? b.onHand : 10, Colors.orange, theme),
                        const SizedBox(height: 4),
                        _stockBar(
                            'In-Transit',
                            b.inTransit,
                            b.parLevel > 0 ? b.parLevel : 10,
                            Colors.indigo,
                            theme),
                        const SizedBox(height: 4),
                        _stockBar(
                            'Available',
                            b.available,
                            b.parLevel > 0
                                ? b.parLevel * 1.5
                                : b.available + 10,
                            Colors.green,
                            theme),
                        if (b.expired > 0) ...[
                          const SizedBox(height: 4),
                          _stockBar(
                            'Expired',
                            b.expired,
                            b.onHand > 0 ? b.onHand : b.expired + 10,
                            Colors.red,
                            theme,
                          ),
                        ],
                        if (b.unknownExpiry > 0) ...[
                          const SizedBox(height: 4),
                          _stockBar(
                            'Needs Expiry Review',
                            b.unknownExpiry,
                            b.onHand > 0 ? b.onHand : b.unknownExpiry + 10,
                            Colors.amber,
                            theme,
                          ),
                        ],
                        const SizedBox(height: 8),
                        // PAR & Reorder
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _metricChip(
                                'PAR Level', b.parLevel, primary, theme),
                            _metricChip('Reorder Point', b.reorderPoint,
                                Colors.orange, theme),
                            if (b.reorderSuggestion > 0)
                              _metricChip('Reorder Qty', b.reorderSuggestion,
                                  Colors.red, theme),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryTile(String label, double value, Color color, ThemeData theme,
      {double? width}) {
    final isDark = theme.brightness == Brightness.dark;
    return SizedBox(
      width: width,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withOpacity(0.2)),
        ),
        child: Column(
          children: [
            Text(value.toStringAsFixed(3),
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: color,
                  letterSpacing: -0.5,
                )),
            const SizedBox(height: 4),
            Text(label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: theme.textTheme.bodySmall?.color,
                  letterSpacing: 0.3,
                )),
          ],
        ),
      ),
    );
  }

  Widget _stockBar(
      String label, double value, double max, Color color, ThemeData theme) {
    final ratio = max > 0 ? (value / max).clamp(0.0, 1.0) : 0.0;
    return Row(
      children: [
        SizedBox(
            width: 65,
            child: Text(label,
                style: TextStyle(
                    fontSize: 12, color: theme.textTheme.bodySmall?.color))),
        Expanded(
          child: Container(
            height: 6,
            decoration: BoxDecoration(
              color: theme.dividerColor.withOpacity(0.3),
              borderRadius: BorderRadius.circular(3),
            ),
            child: FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: ratio,
              child: Container(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
            width: 40,
            child: Text(
              value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: theme.textTheme.bodyLarge?.color),
              textAlign: TextAlign.right,
            )),
      ],
    );
  }

  Widget _metricChip(String label, double value, Color color, ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: color.withOpacity(0.3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label: ',
              style: TextStyle(
                  fontSize: 12, color: theme.textTheme.bodySmall?.color)),
          Text(value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1),
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.bold, color: color)),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.inventory_2_outlined,
              size: 48,
              color: theme.textTheme.bodySmall?.color?.withOpacity(0.3)),
          const SizedBox(height: 12),
          Text('No ingredients match your filters',
              style: TextStyle(
                fontSize: 14,
                color: theme.textTheme.bodySmall?.color,
              )),
        ],
      ),
    );
  }

  Widget _buildUnavailableState(
    ThemeData theme,
    String title,
    String body, {
    IconData icon = Icons.cloud_off_outlined,
  }) {
    final primary = theme.colorScheme.primary;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: primary.withOpacity(0.65)),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: theme.textTheme.bodyLarge?.color,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                body,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  color: theme.textTheme.bodySmall?.color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showRequestStockDialog(BuildContext context, NetworkStockSummary item,
      Map<String, String> branchNames) {
    showDialog(
      context: context,
      builder: (ctx) => _RequestStockDialog(
        ckService: _ckService,
        ingredient: item,
        branchNames: branchNames,
      ),
    );
  }

  void _showPurchaseDialog(BuildContext context, NetworkStockSummary item) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => CreatePurchaseOrderScreen(
          prefilledIngredient: item.ingredientId,
          prefilledIngredientName: item.ingredientName,
          prefilledUnit: item.unit,
          prefilledCost: item.costPerUnit,
        ),
      ),
    );
  }

  Color _statusColor(StockStatus status) {
    switch (status) {
      case StockStatus.outOfStock:
        return Colors.red;
      case StockStatus.critical:
        return const Color(0xFFD32F2F);
      case StockStatus.low:
        return Colors.orange;
      case StockStatus.belowPar:
        return Colors.amber.shade700;
      case StockStatus.normal:
        return Colors.green;
      case StockStatus.overstocked:
        return Colors.blue;
    }
  }

  Widget _buildPendingTasksButton(
      ThemeData theme, Color primary, UserScopeService userScope) {
    final isCkAllowed = FeatureAccessMatrix.requirementForRouteKey('central_kitchen')
        .allowsOperational(context.read<AppFeatureService>());
    if (!isCkAllowed) return const SizedBox.shrink();

    final branchFilter = context.watch<BranchFilterService>();
    final activeBranchId = branchFilter.selectedBranchId;

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _ckService.streamTransfers(userScope.branchIds,
          isSuperAdmin: userScope.isSuperAdmin),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Tooltip(
            message: 'Pending transfer tasks could not refresh.',
            child: Icon(Icons.warning_amber_rounded,
                size: 20, color: Colors.orange.shade700),
          );
        }
        final transfers = snapshot.data ?? [];

        final pendingApproval = transfers.where((t) {
          if (t['status'] != AppConstants.transferStatusPending) return false;
          final sid = _safeStockText(t['sourceBranchId']);
          if (sid.isEmpty) return false;
          if (activeBranchId != null && sid != activeBranchId) return false;
          return userScope.isSuperAdmin || userScope.branchIds.contains(sid);
        }).length;

        final pendingReceipt = transfers.where((t) {
          if (t['status'] != AppConstants.transferStatusInTransit) return false;
          final did = _safeStockText(t['destinationBranchId']);
          if (did.isEmpty) return false;
          if (activeBranchId != null && did != activeBranchId) return false;
          return userScope.isSuperAdmin || userScope.branchIds.contains(did);
        }).length;

        final totalTasks = pendingApproval + pendingReceipt;
        if (totalTasks == 0) return const SizedBox.shrink();

        return InkWell(
          onTap: () => _showPendingTransfersDialog(context, userScope),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.orange.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.orange.withOpacity(0.5)),
            ),
            child: Row(
              children: [
                const Icon(Icons.notification_important,
                    size: 16, color: Colors.orange),
                const SizedBox(width: 8),
                Text('$totalTasks PENDING TASKS',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.orange,
                    )),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showPendingTransfersDialog(
      BuildContext context, UserScopeService userScope) {
    showDialog(
      context: context,
      builder: (ctx) => _PendingTransfersDialog(
        ckService: _ckService,
        userScope: userScope,
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  REQUEST STOCK DIALOG
// ═══════════════════════════════════════════════════════════════════════════
class _RequestStockDialog extends StatefulWidget {
  final CentralKitchenService ckService;
  final NetworkStockSummary ingredient;
  final Map<String, String> branchNames;

  const _RequestStockDialog({
    required this.ckService,
    required this.ingredient,
    required this.branchNames,
  });

  @override
  State<_RequestStockDialog> createState() => _RequestStockDialogState();
}

class _RequestStockDialogState extends State<_RequestStockDialog> {
  String? _sourceBranchId;
  String? _destBranchId;
  final _qtyCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  bool _isLoading = false;
  bool _isLoadingBranches = true;
  String? _loadError;
  List<Map<String, dynamic>> _branches = [];

  List<Map<String, dynamic>> _uniqueBranches(List<Map<String, dynamic>> rows) {
    final byId = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final id = (row['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      if (!_isActiveBranch(row)) continue;
      byId[id] = {
        ...row,
        'id': id,
        'name': _branchName(row, fallback: id),
      };
    }
    final values = byId.values.toList()
      ..sort((a, b) =>
          (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
    return values;
  }

  String? _safeBranchValue(
    String? selectedId,
    List<Map<String, dynamic>> options,
  ) {
    if (selectedId == null || selectedId.isEmpty) return null;
    final count =
        options.where((b) => (b['id'] ?? '').toString() == selectedId).length;
    return count == 1 ? selectedId : null;
  }

  List<Map<String, dynamic>> get _centralKitchens => _branches
      .where((b) => _safeBool(b['isCentralKitchen']))
      .toList()
    ..sort((a, b) =>
        (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));

  List<Map<String, dynamic>> _sourceOptionsForDestination(
      String? destinationId) {
    return _centralKitchens
        .where((b) => (b['id'] ?? '').toString() != destinationId)
        .toList()
      ..sort((a, b) =>
          (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
  }

  String? _defaultSourceForDestination(String? destinationId) {
    final options = _sourceOptionsForDestination(destinationId);
    if (options.isEmpty) return null;
    return (options.first['id'] ?? '').toString();
  }

  void _setDestinationBranch(String? branchId) {
    final nextSourceOptions = _sourceOptionsForDestination(branchId);
    final sourceStillValid =
        _safeBranchValue(_sourceBranchId, nextSourceOptions) != null;
    setState(() {
      _destBranchId = branchId;
      if (!sourceStillValid || _sourceBranchId == branchId) {
        _sourceBranchId = nextSourceOptions.length == 1
            ? (nextSourceOptions.first['id'] ?? '').toString()
            : null;
      }
    });
  }

  List<Map<String, dynamic>> _receivingBranches(UserScopeService userScope) {
    final allowed = userScope.branchIds.toSet();
    return _branches.where((b) {
      final id = (b['id'] ?? '').toString();
      if (id.isEmpty) return false;
      if (_safeBool(b['isCentralKitchen'])) return false;
      return userScope.isSuperAdmin || allowed.contains(id);
    }).toList()
      ..sort((a, b) =>
          (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
  }

  Map<String, dynamic>? _branchById(String? branchId) {
    if (branchId == null || branchId.isEmpty) return null;
    for (final branch in _branches) {
      if (branch['id'] == branchId) return branch;
    }
    return null;
  }

  StockBreakdown? get _selectedSourceStock {
    if (_sourceBranchId == null) return null;
    return widget.ingredient.perBranch[_sourceBranchId!];
  }

  @override
  void initState() {
    super.initState();
    _qtyCtrl.addListener(_onQtyChanged);
    _loadBranches();
  }

  void _onQtyChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadBranches() async {
    try {
      final branches = _uniqueBranches(await widget.ckService.getAllBranches());
      if (!mounted) return;

      final branchFilter = context.read<BranchFilterService>();
      final userScope = context.read<UserScopeService>();
      final activeBranchId = branchFilter.selectedBranchId;
      final allowedBranchIds = userScope.branchIds.toSet();
      final receivingBranches = branches.where((b) {
        final id = (b['id'] ?? '').toString();
        if (id.isEmpty) return false;
        if (_safeBool(b['isCentralKitchen'])) return false;
        return userScope.isSuperAdmin || allowedBranchIds.contains(id);
      }).toList();

      String? defaultDestinationId;
      if (activeBranchId != null &&
          receivingBranches.any((b) => b['id'] == activeBranchId)) {
        defaultDestinationId = activeBranchId;
      } else if (receivingBranches.length == 1) {
        defaultDestinationId = _safeStockText(receivingBranches.first['id']);
      }

      setState(() {
        _branches = branches;
        _destBranchId = defaultDestinationId;
        _sourceBranchId = _defaultSourceForDestination(defaultDestinationId);
        _isLoadingBranches = false;
        _loadError = null;
      });
    } catch (error) {
      debugPrint('Stock request branch load failed: $error');
      if (!mounted) return;
      setState(() {
        _isLoadingBranches = false;
        _loadError =
            'Branch information could not load. Close this dialog and try again.';
      });
    }
  }

  @override
  void dispose() {
    _qtyCtrl.removeListener(_onQtyChanged);
    _qtyCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  double _requestedQuantity() {
    final qty = double.tryParse(_qtyCtrl.text.trim()) ?? 0.0;
    return qty.isFinite ? qty : 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final activeBranchId = branchFilter.selectedBranchId;
    final centralKitchens = _centralKitchens;
    final receivingBranches = _receivingBranches(userScope);
    final sourceBranch = _branchById(_sourceBranchId);
    final destinationBranch = _branchById(_destBranchId);
    final destinationOptions = receivingBranches
        .where((b) => (b['id'] ?? '').toString() != _sourceBranchId)
        .toList();
    final sourceOptions = _sourceOptionsForDestination(_destBranchId);
    final canChooseSource = sourceOptions.length > 1;
    final canChooseDestination =
        activeBranchId == null && receivingBranches.length > 1;
    final safeDestinationId =
        _safeBranchValue(_destBranchId, destinationOptions);
    final safeSourceId = _safeBranchValue(_sourceBranchId, sourceOptions);
    const sourceLabel = 'SOURCE CENTRAL KITCHEN (PROVIDER)';
    const sourceHint = 'Select source kitchen';
    const sourceFallback = 'No central kitchen available';
    final noSourceAvailable = _destBranchId != null && sourceOptions.isEmpty;
    final dialogWidth =
        math.min(500.0, MediaQuery.sizeOf(context).width * 0.86);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(children: [
        Icon(Icons.swap_horiz, color: primary),
        const SizedBox(width: 10),
        const Expanded(
            child: Text('Request Stock From Central Kitchen',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close, size: 20)),
      ]),
      content: SizedBox(
        width: dialogWidth,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('REQUESTING FOR: ${widget.ingredient.ingredientName}',
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.blue)),
              const SizedBox(height: 20),

              if (_isLoadingBranches)
                _buildRouteWarning(
                  theme,
                  'Loading branch routes...',
                )
              else if (_loadError != null)
                _buildRouteWarning(theme, _loadError!)
              else if (centralKitchens.isEmpty)
                _buildRouteWarning(
                  theme,
                  'No central kitchen is configured. Mark at least one branch as a central kitchen before requesting stock.',
                )
              else if (receivingBranches.isEmpty)
                _buildRouteWarning(
                  theme,
                  'No receiving branch is available for this user. Assign a branch to request stock.',
                )
              else if (noSourceAvailable)
                _buildRouteWarning(
                  theme,
                  'No central kitchen is available for the selected receiving branch.',
                ),
              if (_isLoadingBranches ||
                  _loadError != null ||
                  centralKitchens.isEmpty ||
                  receivingBranches.isEmpty ||
                  noSourceAvailable)
                const SizedBox(height: 16),

              // Destination (Requester)
              _buildLabel(theme, 'DESTINATION BRANCH (RECEIVER)'),
              const SizedBox(height: 8),
              canChooseDestination
                  ? DropdownButtonFormField<String>(
                      value: safeDestinationId,
                      hint: const Text('Select receiving branch'),
                      isExpanded: true,
                      items: destinationOptions
                          .map((b) => DropdownMenuItem(
                              value: _safeStockText(b['id']),
                              child: Text(
                                _branchName(b),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )))
                          .toList(),
                      onChanged: _setDestinationBranch,
                      decoration: _inputDecoration(),
                    )
                  : _fixedBranchField(
                      theme,
                      destinationBranch,
                      fallback: 'Select one receiving branch',
                      icon: Icons.store_outlined,
                    ),
              const SizedBox(height: 16),

              // Source
              _buildLabel(theme, sourceLabel),
              const SizedBox(height: 8),
              canChooseSource
                  ? DropdownButtonFormField<String>(
                      value: safeSourceId,
                      hint: Text(sourceHint),
                      isExpanded: true,
                      items: sourceOptions
                          .map((b) => DropdownMenuItem(
                              value: _safeStockText(b['id']),
                              child: Text(
                                _branchName(b),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )))
                          .toList(),
                      onChanged: (v) => setState(() {
                        _sourceBranchId = v;
                        if (_sourceBranchId == _destBranchId) {
                          _destBranchId = null;
                        }
                      }),
                      decoration: _inputDecoration(),
                    )
                  : _fixedBranchField(
                      theme,
                      sourceBranch,
                      fallback: sourceFallback,
                      icon: Icons.factory_outlined,
                    ),
              const SizedBox(height: 16),

              // Quantity
              _buildLabel(theme, 'QUANTITY (${widget.ingredient.unit})'),
              const SizedBox(height: 8),
              TextField(
                controller: _qtyCtrl,
                keyboardType: TextInputType.number,
                decoration: _inputDecoration(hint: '0.00'),
              ),
              if (_sourceBranchId != null) ...[
                Builder(
                  builder: (context) {
                    final qty = _requestedQuantity();
                    final availableStock =
                        _selectedSourceStock?.available ?? 0.0;

                    if (qty > availableStock && qty > 0) {
                      return Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.red.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                            border:
                                Border.all(color: Colors.red.withOpacity(0.5)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.error_outline,
                                  color: Colors.red, size: 16),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Error: Insufficient stock at source branch. Available: $availableStock ${widget.ingredient.unit}. Please reduce quantity.',
                                  style: const TextStyle(
                                      color: Colors.red,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),
              ],
              const SizedBox(height: 16),

              // Notes
              _buildLabel(theme, 'NOTES'),
              const SizedBox(height: 8),
              TextField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration:
                    _inputDecoration(hint: 'Optional reason for request...'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        Builder(builder: (context) {
          final qty = _requestedQuantity();
          final availableStock = _selectedSourceStock?.available ?? 0.0;
          final isInsufficient = qty > availableStock && qty > 0;
          final hasRouteError = _isLoadingBranches ||
              _loadError != null ||
              centralKitchens.isEmpty ||
              receivingBranches.isEmpty ||
              noSourceAvailable ||
              safeSourceId == null ||
              safeDestinationId == null ||
              _sourceBranchId == _destBranchId;

          return ElevatedButton(
            onPressed: (_isLoading || isInsufficient || hasRouteError)
                ? null
                : _submitRequest,
            style: ElevatedButton.styleFrom(
              backgroundColor: isInsufficient ? Colors.grey : primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: _isLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2))
                : const Text('Send Request'),
          );
        }),
      ],
    );
  }

  Widget _fixedBranchField(
    ThemeData theme,
    Map<String, dynamic>? branch, {
    required String fallback,
    required IconData icon,
  }) {
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withOpacity(0.04)
            : Colors.black.withOpacity(0.035),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _branchName(branch, fallback: fallback),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: branch == null ? FontWeight.w500 : FontWeight.w700,
                color: branch == null
                    ? theme.textTheme.bodySmall?.color
                    : theme.textTheme.bodyLarge?.color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRouteWarning(ThemeData theme, String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withOpacity(0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withOpacity(0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded,
              size: 18, color: Colors.orange),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodyMedium?.color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLabel(ThemeData theme, String text) {
    return Text(text,
        style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: theme.textTheme.bodySmall?.color,
            letterSpacing: 1));
  }

  InputDecoration _inputDecoration({String? hint}) {
    return InputDecoration(
      hintText: hint,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      isDense: true,
    );
  }

  Future<void> _submitRequest() async {
    if (_isLoading) return;
    if (_sourceBranchId == null ||
        _destBranchId == null ||
        _qtyCtrl.text.trim().isEmpty) {
      _showStockNotice(context, 'Please fill all required fields.');
      return;
    }

    if (_sourceBranchId == _destBranchId) {
      _showStockNotice(
        context,
        'Source and destination branches cannot be the same.',
      );
      return;
    }

    final sourceBranch = _branchById(_sourceBranchId);
    final destBranch = _branchById(_destBranchId);
    if (sourceBranch == null || destBranch == null) {
      _showStockNotice(
        context,
        'Selected branch is no longer available. Refresh and try again.',
      );
      return;
    }
    final sourceAllowed = _safeBranchValue(
          _sourceBranchId,
          _sourceOptionsForDestination(_destBranchId),
        ) !=
        null;
    if (!sourceAllowed) {
      _showStockNotice(
        context,
        'Selected source branch is not valid for this route.',
      );
      return;
    }
    if (_safeBool(destBranch['isCentralKitchen'])) {
      _showStockNotice(
        context,
        'Choose a regular branch as the receiving destination.',
      );
      return;
    }
    if (!_safeBool(sourceBranch['isCentralKitchen'])) {
      _showStockNotice(
        context,
        'Stock Network requests must be sourced from a central kitchen.',
      );
      return;
    }
    final qty = _requestedQuantity();
    if (qty <= 0) {
      _showStockNotice(context, 'Quantity must be greater than 0.');
      return;
    }
    final availableStock = _selectedSourceStock?.available ?? 0.0;
    if (qty > availableStock) {
      showAppErrorDialog(
        context,
        Exception(
          'Insufficient stock at source. Available: $availableStock ${widget.ingredient.unit}.',
        ),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final userScope = context.read<UserScopeService>();

      await widget.ckService.createTransfer(
        sourceBranchId: _sourceBranchId!,
        sourceBranchName: _branchName(sourceBranch, fallback: _sourceBranchId!),
        destinationBranchId: _destBranchId!,
        destinationBranchName:
            _branchName(destBranch, fallback: _destBranchId!),
        transferType: AppConstants.transferTypeBranchRequest,
        items: [
          {
            'itemType': AppConstants.transferItemTypeIngredient,
            'ingredientId': widget.ingredient.ingredientId,
            'ingredientName': widget.ingredient.ingredientName,
            'quantity': qty,
            'unit': widget.ingredient.unit,
            'costPerUnit': widget.ingredient.costPerUnit,
          }
        ],
        createdBy: userScope.userIdentifier,
        notes: _notesCtrl.text.trim(),
      );

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Stock request sent!'),
            backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) showAppErrorDialog(context, e);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  PENDING TRANSFERS DIALOG
// ═══════════════════════════════════════════════════════════════════════════
class _PendingTransfersDialog extends StatelessWidget {
  final CentralKitchenService ckService;
  final UserScopeService userScope;

  const _PendingTransfersDialog({
    required this.ckService,
    required this.userScope,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final branchFilter = context.watch<BranchFilterService>();
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = math.min(680.0, size.width * 0.88);
    final dialogHeight = math.min(560.0, size.height * 0.72);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          const Icon(Icons.pending_actions, color: Colors.orange),
          const SizedBox(width: 12),
          const Expanded(
              child: Text('Pending Transfers & Requests',
                  style: TextStyle(fontWeight: FontWeight.bold))),
          IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close, size: 20)),
        ],
      ),
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: StreamBuilder<List<Map<String, dynamic>>>(
          stream: ckService.streamTransfers(userScope.branchIds,
              isSuperAdmin: userScope.isSuperAdmin),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return _dialogState(
                theme,
                Icons.cloud_off_outlined,
                'Pending transfers unavailable',
                'Transfer tasks could not refresh. Close this dialog and try again.',
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }

            final activeBranchId =
                branchFilter.selectedBranchId; // Null if 'All Branches'
            final all = snapshot.data!;

            // Approval: Only show to the SENDING branch (source)
            final toApprove = all.where((t) {
              final isPending =
                  t['status'] == AppConstants.transferStatusPending;
              if (!isPending) return false;

              final sourceId = _safeStockText(t['sourceBranchId']);
              if (sourceId.isEmpty) return false;
              // If specific branch selected, only show if it is the source
              if (activeBranchId != null && sourceId != activeBranchId) {
                return false;
              }

              // Ensure user has access to this source branch
              return userScope.isSuperAdmin ||
                  userScope.branchIds.contains(sourceId);
            }).toList();

            // Receiving: Only show to the RECEIVING branch (destination)
            final toReceive = all.where((t) {
              final isInTransit =
                  t['status'] == AppConstants.transferStatusInTransit;
              if (!isInTransit) return false;

              final destId = _safeStockText(t['destinationBranchId']);
              if (destId.isEmpty) return false;
              // If specific branch selected, only show if it is the destination
              if (activeBranchId != null && destId != activeBranchId) {
                return false;
              }

              // Ensure user has access to this destination branch
              return userScope.isSuperAdmin ||
                  userScope.branchIds.contains(destId);
            }).toList();

            if (toApprove.isEmpty && toReceive.isEmpty) {
              return const Center(
                  child: Text('All caught up! No pending tasks.'));
            }

            return ListView(
              children: [
                if (toApprove.isNotEmpty) ...[
                  _sectionHeader(theme, 'NEEDS APPROVAL (INCOMING REQUESTS)'),
                  ...toApprove.map((t) => _TransferTaskTile(
                        transfer: t,
                        ckService: ckService,
                        userScope: userScope,
                        mode: _TransferTaskMode.approve,
                      )),
                ],
                if (toReceive.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  _sectionHeader(theme, 'INCOMING STOCK (NEEDS RECEIVING)'),
                  ...toReceive.map((t) => _TransferTaskTile(
                        transfer: t,
                        ckService: ckService,
                        userScope: userScope,
                        mode: _TransferTaskMode.receive,
                      )),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _sectionHeader(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: theme.textTheme.bodySmall?.color,
            letterSpacing: 1,
          )),
    );
  }

  Widget _dialogState(
    ThemeData theme,
    IconData icon,
    String title,
    String body,
  ) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: theme.colorScheme.primary),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: theme.textTheme.bodySmall?.color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _TransferTaskMode { approve, receive }

class _TransferTaskTile extends StatefulWidget {
  final Map<String, dynamic> transfer;
  final CentralKitchenService ckService;
  final UserScopeService userScope;
  final _TransferTaskMode mode;

  const _TransferTaskTile({
    required this.transfer,
    required this.ckService,
    required this.userScope,
    required this.mode,
  });

  @override
  State<_TransferTaskTile> createState() => _TransferTaskTileState();
}

class _TransferTaskTileState extends State<_TransferTaskTile> {
  bool _isProcessing = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = widget.transfer;
    final transferId = _safeStockText(t['id']);
    final items = _safeStockItems(t['items']);
    final itemNames = items
        .map((i) => _safeStockText(
              i['ingredientName'] ?? i['itemName'],
              fallback: 'Unknown item',
            ))
        .where((name) => name.isNotEmpty)
        .join(', ');
    final sourceName =
        _safeStockText(t['sourceBranchName'], fallback: 'Unknown source');
    final destinationName = _safeStockText(
      t['destinationBranchName'],
      fallback: 'Unknown destination',
    );
    final isMalformed = transferId.isEmpty ||
        _safeStockText(t['sourceBranchId']).isEmpty ||
        _safeStockText(t['destinationBranchId']).isEmpty ||
        items.isEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.brightness == Brightness.dark
            ? Colors.white.withOpacity(0.05)
            : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_safeStockText(t['transferNumber'], fallback: 'N/A'),
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14)),
                    const SizedBox(height: 4),
                    Text('$sourceName → $destinationName',
                        style: TextStyle(
                            fontSize: 13,
                            color: theme.textTheme.bodySmall?.color)),
                  ],
                ),
              ),
              Expanded(
                  child: Text(itemNames.isEmpty ? 'No valid items' : itemNames,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right)),
            ],
          ),
          if (isMalformed) ...[
            const SizedBox(height: 10),
            _malformedTransferNotice(theme),
          ],
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (widget.mode == _TransferTaskMode.approve) ...[
                TextButton(
                  onPressed: (_isProcessing || isMalformed)
                      ? null
                      : () => _handleAction('reject'),
                  child: const Text('REJECT',
                      style: TextStyle(
                          color: Colors.red, fontWeight: FontWeight.bold)),
                ),
                ElevatedButton(
                  onPressed: (_isProcessing || isMalformed)
                      ? null
                      : () => _handleAction('approve'),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white),
                  child: _isProcessing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2))
                      : const Text('APPROVE & DISPATCH'),
                ),
              ] else ...[
                ElevatedButton(
                  onPressed: (_isProcessing || isMalformed)
                      ? null
                      : () => _handleAction('receive'),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: theme.colorScheme.primary,
                      foregroundColor: Colors.white),
                  child: _isProcessing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2))
                      : const Text('MARK RECEIVED'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _malformedTransferNotice(ThemeData theme) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.orange.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.orange.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded,
              size: 16, color: Colors.orange),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'This transfer record is incomplete. Open Central Kitchen or refresh before acting.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodyMedium?.color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleAction(String action) async {
    if (_isProcessing) return;
    final transferId = _safeStockText(widget.transfer['id']);
    if (transferId.isEmpty) {
      _showStockNotice(context, 'This transfer record is missing its ID.');
      return;
    }
    setState(() => _isProcessing = true);
    try {
      if (action == 'approve') {
        await widget.ckService.approveAndDispatch(
          transferId: transferId,
          approvedBy: widget.userScope.userIdentifier,
        );
      } else if (action == 'reject') {
        await widget.ckService.cancelTransfer(
          transferId: transferId,
          cancelledBy: widget.userScope.userIdentifier,
          reason: 'Rejected from Network Stock screen',
        );
      } else if (action == 'receive') {
        await widget.ckService.receiveTransfer(
          transferId: transferId,
          receivedBy: widget.userScope.userIdentifier,
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('✅ Successfully processed $action!'),
            backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  CUSTOM SHIMMER EFFECT
// ═══════════════════════════════════════════════════════════════════════════
class _ShimmerGrid extends StatefulWidget {
  const _ShimmerGrid();
  @override
  State<_ShimmerGrid> createState() => _ShimmerGridState();
}

class _ShimmerGridState extends State<_ShimmerGrid>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1500))
      ..repeat();
    _animation = Tween<double>(begin: -2, end: 2).animate(
        CurvedAnimation(parent: _controller, curve: Curves.easeInOutSine));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final baseColor = isDark
        ? Colors.white.withOpacity(0.05)
        : Colors.black.withOpacity(0.05);
    final highlightColor =
        isDark ? Colors.white.withOpacity(0.15) : Colors.black.withOpacity(0.1);

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: 8,
      itemBuilder: (context, index) {
        return AnimatedBuilder(
          animation: _animation,
          builder: (context, child) {
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              height: 70,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [baseColor, highlightColor, baseColor],
                  stops: [0.0, _animation.value, 1.0],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
