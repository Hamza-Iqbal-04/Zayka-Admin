import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../Widgets/CashFlowPanel.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/ExportReportDialog.dart';

class CashFlowFullScreen extends StatefulWidget {
  const CashFlowFullScreen({super.key});

  @override
  State<CashFlowFullScreen> createState() => _CashFlowFullScreenState();
}

class _CashFlowFullScreenState extends State<CashFlowFullScreen> {
  DateTimeRange _dateRange = DateTimeRange(
    start: DateTime.now().subtract(const Duration(days: 7)),
    end: DateTime.now(),
  );

  void _setDateRange(DateTimeRange range) {
    setState(() => _dateRange = range);
  }

  Future<void> _pickCustomDateRange() async {
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: _dateRange,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: Colors.deepPurple,
              onPrimary: Colors.white,
              onSurface: Colors.black,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null) {
      _setDateRange(picked);
    }
  }

  Widget _buildDatePresetChip(String label, Duration duration) {
    final now = DateTime.now();
    final isSelected = _dateRange.start.year == now.subtract(duration).year &&
        _dateRange.start.month == now.subtract(duration).month &&
        _dateRange.start.day == now.subtract(duration).day &&
        _dateRange.end.year == now.year &&
        _dateRange.end.month == now.month &&
        _dateRange.end.day == now.day;

    return InkWell(
      onTap: () {
        _setDateRange(DateTimeRange(start: now.subtract(duration), end: now));
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? Colors.deepPurple : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? Colors.deepPurple : Colors.grey.shade300,
            width: 1.5,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? Colors.white : Colors.black87,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final Color scaffoldBg =
        isDark ? const Color(0xFF121212) : const Color(0xFFF3F4F6);
    final Color cardBg = isDark ? const Color(0xFF1E1E2E) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF2A2A3E) : const Color(0xFFF8F8FC);
    final Color glassBorder = isDark
        ? Colors.white.withOpacity(0.08)
        : Colors.black.withOpacity(0.07);
    final Color appText = isDark ? Colors.white : Colors.black87;
    final Color appTextVariant = isDark ? Colors.white70 : Colors.black54;

    return Scaffold(
      backgroundColor: scaffoldBg,
      appBar: AppBar(
        title: const Text('Financial Statements',
            style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: cardBg,
        foregroundColor: appText,
        elevation: 0,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16.0),
            child: ElevatedButton.icon(
              onPressed: () {
                ExportReportDialog.show(
                  context,
                  initialDateRange: _dateRange,
                  preSelectedSections: {
                    'cash_flow',
                    'balance_sheet',
                    'expense_summary',
                  },
                );
              },
              icon: const Icon(Icons.download_rounded, size: 20),
              label: const Text('Export'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.deepPurple,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Filter Bar
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: cardBg,
              border: Border(bottom: BorderSide(color: glassBorder)),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 720;
                final showBranchFilter =
                    userScope.branchIds.length > 1 || userScope.isSuperAdmin;
                final branchOptions = <String, String>{
                  for (final id in userScope.branchIds.toSet())
                    id: branchFilter.getBranchName(id),
                  ...branchFilter.branchNames,
                };
                final selectedBranchId = branchFilter.selectedBranchId;
                final safeBranchValue = selectedBranchId != null &&
                        branchOptions.containsKey(selectedBranchId)
                    ? selectedBranchId
                    : BranchFilterService.allBranchesValue;

                Widget branchFilterControl() {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Branch Filter',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: appTextVariant)),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: glassBorder),
                          color: innerBoxBg,
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: safeBranchValue,
                            isExpanded: true,
                            icon: Icon(Icons.arrow_drop_down, color: appText),
                            dropdownColor: cardBg,
                            items: [
                              const DropdownMenuItem(
                                  value: BranchFilterService.allBranchesValue,
                                  child: Text('All Branches')),
                              ...branchOptions.entries.map((e) {
                                return DropdownMenuItem(
                                  value: e.key,
                                  child: Text(e.value,
                                      overflow: TextOverflow.ellipsis),
                                );
                              }),
                            ],
                            onChanged: (val) {
                              if (val != null) {
                                if (val ==
                                    BranchFilterService.allBranchesValue) {
                                  branchFilter.selectBranch(null);
                                } else {
                                  branchFilter.selectBranch(val);
                                }
                              }
                            },
                          ),
                        ),
                      ),
                    ],
                  );
                }

                final customDateButton = ElevatedButton.icon(
                  onPressed: _pickCustomDateRange,
                  icon: const Icon(Icons.date_range, size: 20),
                  label: Text(
                    '${DateFormat('MMM d').format(_dateRange.start)} - ${DateFormat('MMM d').format(_dateRange.end)}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: innerBoxBg,
                    foregroundColor: appText,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: glassBorder),
                    ),
                  ),
                );

                Widget dateRangeControl() {
                  final presetChips = [
                    _buildDatePresetChip('Last 24h', const Duration(hours: 24)),
                    _buildDatePresetChip(
                        'Last 7 Days', const Duration(days: 7)),
                    _buildDatePresetChip(
                        'Last 15 Days', const Duration(days: 15)),
                    _buildDatePresetChip(
                        'Last 30 Days', const Duration(days: 30)),
                  ];

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Date Range',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: appTextVariant)),
                      const SizedBox(height: 8),
                      if (isCompact)
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [...presetChips, customDateButton],
                        )
                      else
                        Row(
                          children: [
                            for (final chip in presetChips) ...[
                              Expanded(child: chip),
                              const SizedBox(width: 8),
                            ],
                            customDateButton,
                          ],
                        ),
                    ],
                  );
                }

                if (isCompact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showBranchFilter) ...[
                        branchFilterControl(),
                        const SizedBox(height: 16),
                      ],
                      dateRangeControl(),
                    ],
                  );
                }

                return Row(
                  children: [
                    if (showBranchFilter) ...[
                      Expanded(flex: 1, child: branchFilterControl()),
                      const SizedBox(width: 24),
                    ],
                    Expanded(flex: 3, child: dateRangeControl()),
                  ],
                );
              },
            ),
          ),
          // Cash Flow Panel
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: CashFlowPanel(
                    branchIds: effectiveBranchIds,
                    dateRange: _dateRange,
                    isDark: isDark,
                    cardBg: cardBg,
                    innerBoxBg: innerBoxBg,
                    glassBorder: glassBorder,
                    appText: appText,
                    appTextVariant: appTextVariant,
                    shadows: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.05),
                        blurRadius: 20,
                        offset: const Offset(0, 10),
                      )
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
