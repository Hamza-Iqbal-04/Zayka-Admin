import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../main.dart';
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
  String _selectedPeriod = '7d';
  bool _isLoading = false;
  Map<String, dynamic>? _report;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _branchNames = await _replenishmentService.getBranchNames();
    if (mounted) {
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final ids = branchFilter.getFilterBranchIds(userScope.branchIds);
      if (ids.isNotEmpty) {
        _selectedBranchId = ids.first;
        _loadReport();
      }
      setState(() {});
    }
  }

  DateTimeRange _getDateRange() {
    final now = DateTime.now();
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
    setState(() => _isLoading = true);
    try {
      final range = _getDateRange();
      final report = await _varianceService.getVarianceSummary(
        branchId: _selectedBranchId!,
        startDate: range.start,
        endDate: range.end,
      );
      if (mounted)
        setState(() {
          _report = report;
          _isLoading = false;
        });
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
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
    if (branchIds.isNotEmpty &&
        (_selectedBranchId == null || !branchIds.contains(_selectedBranchId))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _selectedBranchId = branchIds.first);
        _loadReport();
      });
    }
    final branchItems = SafeDropdown.uniqueItems(
      branchIds.map(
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
          child: Row(
            children: [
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
                        fontSize: 14, color: theme.textTheme.bodyMedium?.color),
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
              ...['7d', '14d', '30d'].map((p) => Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Center(
                          child: Text(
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
                        ),
                        selected: _selectedPeriod == p,
                        selectedColor: primary,
                        onSelected: (_) {
                          _selectedPeriod = p;
                          _loadReport();
                        },
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  )),
              IconButton(
                  onPressed: _loadReport,
                  icon: const Icon(Icons.refresh, size: 18),
                  tooltip: 'Refresh'),
            ],
          ),
        ),
        // Content
        Expanded(
          child: _isLoading
              ? Center(child: CircularProgressIndicator(color: primary))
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
    final critical = _report!['critical'] as int;
    final concerning = _report!['concerning'] as int;
    final items = _report!['report'] as List<StockVariance>;
    final acceptable =
        items.where((v) => v.varianceCategory == 'acceptable').length;
    final total = _report!['totalItems'] as int;
    final avgVariance = _report!['avgVariancePercent'] as double;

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
        Row(
          children: [
            _summaryCard(
                'Total Items', '$total', Icons.inventory_2, primary, theme),
            const SizedBox(width: 12),
            _summaryCard(
                'Critical', '$critical', Icons.error, Colors.red, theme),
            const SizedBox(width: 12),
            _summaryCard('Concerning', '$concerning', Icons.warning,
                Colors.orange, theme),
            const SizedBox(width: 12),
            _summaryCard('Acceptable', '$acceptable', Icons.check_circle,
                Colors.green, theme),
            const SizedBox(width: 12),
            _summaryCard('Avg Difference', '${avgVariance.toStringAsFixed(1)}%',
                Icons.analytics, Colors.blue, theme),
          ],
        ),
        const SizedBox(height: 20),
        // Table header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: primary.withOpacity(0.05),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
        // Rows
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
          final totalIn = v.purchases + v.transfersIn;
          final totalOut = v.posDeductions + v.transfersOut + v.wasteLogged;

          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              border: Border(
                  bottom:
                      BorderSide(color: theme.dividerColor.withOpacity(0.5))),
              color: v.hasSignificantVariance ? vColor.withOpacity(0.03) : null,
            ),
            child: Row(
              children: [
                Expanded(
                    flex: 3,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(v.ingredientName,
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: theme.textTheme.bodyLarge?.color)),
                          Text(v.unit,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: theme.textTheme.bodySmall?.color)),
                        ])),
                Expanded(
                    flex: 2,
                    child: Text(v.openingStock.toStringAsFixed(1),
                        style: TextStyle(
                            fontSize: 14,
                            color: theme.textTheme.bodyMedium?.color),
                        textAlign: TextAlign.right)),
                Expanded(
                    flex: 2,
                    child: Text('+${totalIn.toStringAsFixed(1)}',
                        style:
                            const TextStyle(fontSize: 14, color: Colors.green),
                        textAlign: TextAlign.right)),
                Expanded(
                    flex: 2,
                    child: Text('-${totalOut.toStringAsFixed(1)}',
                        style: const TextStyle(fontSize: 14, color: Colors.red),
                        textAlign: TextAlign.right)),
                Expanded(
                    flex: 2,
                    child: Text(v.theoreticalClosing.toStringAsFixed(1),
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: theme.textTheme.bodyLarge?.color),
                        textAlign: TextAlign.right)),
                Expanded(
                    flex: 2,
                    child: Text(v.actualClosing.toStringAsFixed(1),
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: theme.textTheme.bodyLarge?.color),
                        textAlign: TextAlign.right)),
                Expanded(
                    flex: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                          color: vColor.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(4)),
                      child: Text(
                        '${v.variance >= 0 ? '+' : ''}${v.variance.toStringAsFixed(1)} (${v.variancePercent.toStringAsFixed(1)}%)',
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
    );
  }

  Widget _summaryCard(
      String label, String value, IconData icon, Color color, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    return Expanded(
      child: Container(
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
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value,
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1.0,
                  color: theme.textTheme.bodyLarge?.color,
                )),
            Text(label.toUpperCase(),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: theme.textTheme.bodySmall?.color?.withOpacity(0.6),
                  letterSpacing: 0.5,
                )),
          ]),
        ]),
      ),
    );
  }
}
