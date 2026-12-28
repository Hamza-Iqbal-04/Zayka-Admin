import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../Widgets/CashFlowPanel.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/ExportReportDialog.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';

class CashFlowFullScreen extends StatefulWidget {
  const CashFlowFullScreen({super.key});

  @override
  State<CashFlowFullScreen> createState() => _CashFlowFullScreenState();
}

class _CashFlowFullScreenState extends State<CashFlowFullScreen> {
  DateTimeRange _dateRange = DateTimeRange(
    start: TimeUtils.startOfRestaurantDay(
      TimeUtils.nowQatar().subtract(const Duration(days: 6)),
    ),
    end: TimeUtils.endOfRestaurantDay(TimeUtils.nowQatar()),
  );

  void _setDateRange(DateTimeRange range) {
    setState(() => _dateRange = range);
  }

  Future<void> _pickCustomDateRange() async {
    final colors = context.appColors;
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: TimeUtils.nowQatar(),
      initialDateRange: _dateRange,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
                  primary: colors.primary,
                  onPrimary: colors.onPrimary,
                  surface: colors.surface,
                  onSurface: colors.textPrimary,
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
    final colors = context.appColors;
    final now = TimeUtils.nowQatar();
    final startPreset = duration.inDays <= 1
        ? TimeUtils.startOfRestaurantDay(now)
        : TimeUtils.startOfRestaurantDay(
            now.subtract(Duration(days: duration.inDays - 1)),
          );
    final endPreset = TimeUtils.endOfRestaurantDay(now);
    final isSelected = _dateRange.start.year == startPreset.year &&
        _dateRange.start.month == startPreset.month &&
        _dateRange.start.day == startPreset.day &&
        _dateRange.end.year == endPreset.year &&
        _dateRange.end.month == endPreset.month &&
        _dateRange.end.day == endPreset.day;

    return InkWell(
      onTap: () {
        _setDateRange(DateTimeRange(start: startPreset, end: endPreset));
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? colors.primary : colors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? colors.primary : colors.border,
            width: 1.5,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? colors.onPrimary : colors.textPrimary,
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

    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color cardBg = colors.surface;
    final Color innerBoxBg = colors.surfaceSubtle;
    final Color glassBorder = colors.border;
    final Color appText = colors.textPrimary;
    final Color appTextVariant = colors.textMuted;

    return QoreMobileScaffold(
      appBar: AppBar(
        title: const Text(
          'Financial Statements',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10.0),
            child: IconButton.filledTonal(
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
              tooltip: 'Export',
            ),
          ),
        ],
      ),
      child: Column(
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
                        color: colors.shadow.withValues(alpha: 0.08),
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
