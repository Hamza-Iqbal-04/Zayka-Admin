import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/Permissions.dart';
import '../../../main.dart';
import '../../../services/core/app_feature_service.dart';
import '../../../services/core/feature_access_matrix.dart';
import '../../../services/staff/payroll_service.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../utils/responsive_helper.dart';
import '../../../theme/app_theme_tokens.dart';

class RunPayrollTab extends StatefulWidget {
  const RunPayrollTab({super.key});

  @override
  State<RunPayrollTab> createState() => _RunPayrollTabState();
}

class _RunPayrollTabState extends State<RunPayrollTab>
    with AutomaticKeepAliveClientMixin {
  DateTime _selectedDate = DateTime.now();
  bool _isLoading = false;
  List<PayrollSummary>? _previewData;
  String? _lastSavedRunId;
  DateTime? _dataComputedAt;
  List<String>? _lastComputedBranchIds;

  @override
  bool get wantKeepAlive => true;

  bool _canUsePayrollForCurrentTier() {
    final features = context.read<AppFeatureService>();
    return FeatureAccessMatrix.forTab(AppTab.payroll)
        .allows(features, isDevAdmin: false);
  }

  void _showPayrollDisabledNotice() {
    showAppErrorDialog(
      context,
      Exception(PayrollService.payrollFeatureDisabledMessage),
    );
  }

  @override
  void initState() {
    super.initState();
    _isLoading = false; // EC-11: guarantee clean state on tab re-entry
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkIfAlreadySaved();
    });
  }

  Future<void> _checkIfAlreadySaved() async {
    // EC-9: guard against unmounted context and Provider not yet ready
    if (!mounted) return;
    try {
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );
      final runId = await PayrollService().findExistingPayrollRunId(
        month: _selectedDate.month,
        year: _selectedDate.year,
        branchIds: branchIds,
      );
      if (mounted) setState(() => _lastSavedRunId = runId);
    } catch (e) {
      debugPrint('⚠️ [RunPayrollTab] _checkIfAlreadySaved error: $e');
    }
  }

  Future<void> _runGeneration() async {
    if (_isLoading) return;
    if (!_canUsePayrollForCurrentTier()) {
      _showPayrollDisabledNotice();
      return;
    }
    setState(() => _isLoading = true);
    try {
      final config = context.read<PayrollConfigService>();
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );

      final data = await PayrollService().computeForBranch(
        month: _selectedDate.month,
        year: _selectedDate.year,
        config: config,
        branchIds: branchIds,
      );

      await _checkIfAlreadySaved();

      if (mounted) {
        setState(() {
          _previewData = data;
          _dataComputedAt = DateTime.now();
          _lastComputedBranchIds = List.from(branchIds);
        });
      }
    } catch (e) {
      debugPrint('🔥 Firestore Index Error (Run Payroll): $e');
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _savePayroll() async {
    if (_isLoading) return;
    if (_previewData == null || _previewData!.isEmpty) return;
    if (!_canUsePayrollForCurrentTier()) {
      _showPayrollDisabledNotice();
      return;
    }
    if (_lastSavedRunId != null) {
      showAppErrorDialog(
        context,
        Exception(
          'This payroll period is already approved and locked. Use adjustments for corrections.',
        ),
      );
      return;
    }
    setState(() => _isLoading = true);
    try {
      final config = context.read<PayrollConfigService>();
      final user = context.read<UserScopeService>().userEmail;
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );

      final newRunId = await PayrollService().savePayrollRun(
        month: _selectedDate.month,
        year: _selectedDate.year,
        runBy: user,
        summaries: _previewData!,
        branchIds: branchIds,
        config: config,
      );

      if (mounted) {
        setState(() => _lastSavedRunId = newRunId);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Payroll saved successfully! Ref: $newRunId'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        final message =
            e.toString().contains(PayrollService.payrollFeatureDisabledMessage)
                ? PayrollService.payrollFeatureDisabledMessage
                : 'Failed to save payroll. Please try again.';
        showAppErrorDialog(context, Exception(message));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool get _isStalePreview {
    // EC-10: guard against empty list crash (.first throws on empty)
    if (_previewData == null ||
        _previewData!.isEmpty ||
        _dataComputedAt == null) {
      return false;
    }
    final pd = _previewData!.first;
    if (pd.month != _selectedDate.month || pd.year != _selectedDate.year) {
      return true;
    }

    // Check if the selected branches have changed since we last computed
    try {
      final currentBranchIds =
          context.read<BranchFilterService>().getFilterBranchIds(
                context.read<UserScopeService>().branchIds,
              );
      if (_lastComputedBranchIds != null) {
        if (_lastComputedBranchIds!.length != currentBranchIds.length ||
            !_lastComputedBranchIds!.every(currentBranchIds.contains)) {
          return true;
        }
      }
    } catch (_) {}

    return false;
  }

  bool get _isPartialMonth {
    final now = DateTime.now();
    return _selectedDate.month == now.month && _selectedDate.year == now.year;
  }

  bool get _hasZeroSalary {
    if (_previewData == null) return false;
    return _previewData!.any((s) => s.hasSalaryWarning);
  }

  Widget _buildMobilePayrollCard({
    required PayrollSummary summary,
    required String initials,
    required NumberFormat numberFormat,
    required AppThemeColors colors,
  }) {
    Widget avatar() {
      return Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              colors.primary.withValues(alpha: 0.72),
              colors.primary,
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Center(
          child: Text(
            initials,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
        ),
      );
    }

    Widget staffDetails() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            summary.staffName,
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            '${summary.staffRole.isEmpty ? 'Staff' : summary.staffRole}  •  ${summary.presentDays}d present',
            style: TextStyle(fontSize: 12, color: colors.textMuted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (summary.hasSalaryWarning)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '⚠ No salary set',
                style: TextStyle(fontSize: 11, color: colors.danger),
              ),
            ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              _InfoChip('Base', summary.grossBasePay, summary.currency),
              if (summary.housingAllowance > 0)
                _InfoChip(
                    'Housing', summary.housingAllowance, summary.currency),
              if (summary.transportAllowance > 0)
                _InfoChip(
                    'Transport', summary.transportAllowance, summary.currency),
              if (summary.overtimePay > 0)
                _InfoChip('OT', summary.overtimePay, summary.currency),
              if (summary.totalDeductions > 0)
                _InfoChip(
                  'Deds',
                  -summary.totalDeductions,
                  summary.currency,
                  isNegative: true,
                ),
            ],
          ),
        ],
      );
    }

    Widget netPayBadge({required bool alignEnd}) {
      return Column(
        crossAxisAlignment:
            alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(
            'Net Pay',
            style: TextStyle(
              fontSize: 10,
              color: colors.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: summary.netPay > 0
                  ? colors.success.withValues(alpha: 0.10)
                  : colors.warning.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '${summary.currency} ${numberFormat.format(summary.netPay)}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: summary.netPay > 0 ? colors.success : colors.warning,
              ),
            ),
          ),
          if (summary.totalDeductions > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '-${summary.currency} ${numberFormat.format(summary.totalDeductions)}',
                style: TextStyle(fontSize: 10, color: colors.danger),
              ),
            ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.all(14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 520;
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    avatar(),
                    const SizedBox(width: 12),
                    Expanded(child: staffDetails()),
                  ],
                ),
                const SizedBox(height: 12),
                netPayBadge(alignEnd: false),
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              avatar(),
              const SizedBox(width: 12),
              Expanded(child: staffDetails()),
              const SizedBox(width: 12),
              netPayBadge(alignEnd: true),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);
    final config = context.watch<PayrollConfigService>();
    final branchId = context.watch<BranchFilterService>().selectedBranchId;
    final cur = config.getConfigForBranch(branchId).currency;
    final totalNet = _previewData?.fold<double>(0, (p, c) => p + c.netPay) ?? 0;
    final numberFormat = NumberFormat('#,##0.00');
    final colors = context.appColors;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          color: colors.surface,
          child: Wrap(
            spacing: 16,
            runSpacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Period Selector
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    onPressed: () {
                      setState(() {
                        _selectedDate = DateTime(
                            _selectedDate.year, _selectedDate.month - 1);
                        _lastSavedRunId = null;
                      });
                      // Safe: call async after setState completes
                      WidgetsBinding.instance
                          .addPostFrameCallback((_) => _checkIfAlreadySaved());
                    },
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(12)),
                    child: Text(
                      DateFormat('MMMM yyyy').format(_selectedDate),
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: colors.primary),
                    ),
                  ),
                  // EC-12: disable navigation to future months
                  Builder(builder: (ctx) {
                    final now = DateTime.now();
                    final isFutureOrNow = _selectedDate.year > now.year ||
                        (_selectedDate.year == now.year &&
                            _selectedDate.month >= now.month);
                    return IconButton(
                      icon: Icon(Icons.chevron_right,
                          color: isFutureOrNow ? Colors.grey.shade300 : null),
                      onPressed: isFutureOrNow
                          ? null
                          : () {
                              setState(() {
                                _selectedDate = DateTime(_selectedDate.year,
                                    _selectedDate.month + 1);
                                _lastSavedRunId = null;
                              });
                              WidgetsBinding.instance.addPostFrameCallback(
                                  (_) => _checkIfAlreadySaved());
                            },
                    );
                  }),
                ],
              ),
              if (_lastSavedRunId != null)
                Chip(
                  avatar: const Icon(Icons.check_circle,
                      color: Colors.green, size: 18),
                  label: const Text('Approved'),
                  backgroundColor: colors.success.withValues(alpha: 0.12),
                  labelStyle: TextStyle(
                      color: colors.success, fontWeight: FontWeight.bold),
                ),

              ElevatedButton.icon(
                onPressed: _isLoading ? null : _runGeneration,
                icon: _isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.play_arrow),
                label:
                    Text(_previewData == null ? 'Run Payroll' : 'Re-compute'),
                style: ElevatedButton.styleFrom(
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary),
              ),

              if (_previewData != null && !_isStalePreview)
                ElevatedButton.icon(
                  onPressed: _isLoading || _lastSavedRunId != null
                      ? null
                      : _savePayroll,
                  icon: Icon(_lastSavedRunId == null
                      ? Icons.save
                      : Icons.lock_outline),
                  label: Text(_lastSavedRunId == null
                      ? 'Approve & Lock'
                      : 'Locked Snapshot'),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: colors.success,
                      foregroundColor: Colors.white),
                ),
            ],
          ),
        ),

        // Status Banners
        if (_isStalePreview)
          Container(
            padding: const EdgeInsets.all(12),
            color: colors.warning.withValues(alpha: 0.12),
            width: double.infinity,
            child: Row(
              children: [
                Icon(Icons.warning, color: colors.warning),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Preview is stale! You changed the month or branch. Please click Re-compute.',
                        style: TextStyle(
                            color: colors.warning,
                            fontWeight: FontWeight.bold))),
              ],
            ),
          ),
        if (_isPartialMonth && !_isStalePreview)
          Container(
            padding: const EdgeInsets.all(12),
            color: colors.info.withValues(alpha: 0.12),
            width: double.infinity,
            child: Row(
              children: [
                Icon(Icons.info, color: colors.info),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Payroll for the current month is in progress. Only days up to today are counted.',
                        style: TextStyle(color: colors.info))),
              ],
            ),
          ),
        if (_hasZeroSalary && !_isStalePreview)
          Container(
            padding: const EdgeInsets.all(12),
            color: colors.danger.withValues(alpha: 0.12),
            width: double.infinity,
            child: Row(
              children: [
                Icon(Icons.error, color: colors.danger),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Warning: Some staff have 0 salary set. Net pay will be 0.',
                        style: TextStyle(
                            color: colors.danger,
                            fontWeight: FontWeight.bold))),
              ],
            ),
          ),

        // Data Table
        Expanded(
          child: _previewData == null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.receipt_long,
                          size: 80,
                          color: colors.textMuted.withValues(alpha: 0.35)),
                      const SizedBox(height: 16),
                      Text('Select a period and click "Run Payroll"',
                          style:
                              TextStyle(fontSize: 18, color: colors.textMuted)),
                    ],
                  ),
                )
              : _previewData!.isEmpty
                  ? Center(
                      child: Text(
                          'No attendance records found for this period.',
                          style:
                              TextStyle(fontSize: 16, color: colors.textMuted)))
                  : isDesktop
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: Card(
                            color: colors.surface,
                            elevation: 2,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: DataTable(
                                headingRowColor: WidgetStateProperty.all(
                                    colors.surfaceSubtle),
                                dataRowMinHeight: 64,
                                dataRowMaxHeight: 72,
                                columns: const [
                                  DataColumn(
                                      label: Text('Staff',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold))),
                                  DataColumn(
                                      label: Text('Role',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold))),
                                  DataColumn(
                                      label: Text('Present',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Late / OT',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Gross',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Deductions',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Net Pay',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                ],
                                rows: _previewData!.map((s) {
                                  final lateStr = s.totalLateMinutes > 0
                                      ? '${s.totalLateMinutes}m late'
                                      : '—';
                                  final otStr = s.totalOvertimeMinutes > 0
                                      ? '+${s.totalOvertimeMinutes}m OT'
                                      : '';
                                  final lateOtLabel = [lateStr, otStr]
                                      .where((e) => e.isNotEmpty && e != '—')
                                      .join(' / ');
                                  return DataRow(cells: [
                                    DataCell(Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(s.staffName,
                                            style: TextStyle(
                                                color: colors.textPrimary,
                                                fontWeight: FontWeight.bold)),
                                        if (s.hasSalaryWarning)
                                          Text('No salary set',
                                              style: TextStyle(
                                                  fontSize: 11,
                                                  color: colors.danger)),
                                      ],
                                    )),
                                    DataCell(Text(s.staffRole.isEmpty
                                        ? 'Staff'
                                        : s.staffRole)),
                                    DataCell(Text('${s.presentDays}d')),
                                    DataCell(Text(
                                      lateOtLabel.isEmpty ? '—' : lateOtLabel,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: s.totalLateMinutes > 0
                                            ? colors.warning
                                            : colors.textMuted,
                                      ),
                                    )),
                                    DataCell(Text(
                                        '$cur ${numberFormat.format(s.totalGrossEarnings)}')),
                                    DataCell(s.totalDeductions > 0
                                        ? Text(
                                            '-$cur ${numberFormat.format(s.totalDeductions)}',
                                            style: TextStyle(
                                                color: colors.danger,
                                                fontWeight: FontWeight.w600),
                                          )
                                        : Text('—',
                                            style: TextStyle(
                                                color: colors.textMuted))),
                                    DataCell(AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 300),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: s.netPay > 0
                                            ? colors.success
                                                .withValues(alpha: 0.10)
                                            : colors.warning
                                                .withValues(alpha: 0.10),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        '$cur ${numberFormat.format(s.netPay)}',
                                        style: TextStyle(
                                          color: s.netPay > 0
                                              ? colors.success
                                              : colors.warning,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    )),
                                  ]);
                                }).toList(),
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
                          itemCount: _previewData!.length,
                          itemBuilder: (context, index) {
                            final s = _previewData![index];
                            // Initials (up to 2 chars)
                            final initials = s.staffName
                                .split(' ')
                                .where((p) => p.isNotEmpty)
                                .take(2)
                                .map((p) => p[0].toUpperCase())
                                .join();
                            return TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0.0, end: 1.0),
                              duration:
                                  Duration(milliseconds: 300 + index * 60),
                              curve: Curves.easeOutCubic,
                              builder: (ctx, val, child) => Opacity(
                                opacity: val,
                                child: Transform.translate(
                                  offset: Offset(0, 20 * (1 - val)),
                                  child: child,
                                ),
                              ),
                              child: Card(
                                color: colors.surface,
                                margin: const EdgeInsets.only(bottom: 10),
                                elevation: 1,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                                child: _buildMobilePayrollCard(
                                  summary: s,
                                  initials: initials,
                                  numberFormat: numberFormat,
                                  colors: colors,
                                ),
                              ),
                            );
                          },
                        ),
        ),

        // Bottom Summary Bar
        if (_previewData != null && !_isStalePreview)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: colors.surface,
              boxShadow: colors.panelShadow(blur: 14, y: -4),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 520;
                final totalBlock = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Total Net Payroll',
                        style: TextStyle(
                            color: colors.textMuted,
                            fontWeight: FontWeight.bold)),
                    Text('$cur ${numberFormat.format(totalNet)}',
                        style: TextStyle(
                            fontSize: compact ? 20 : 24,
                            fontWeight: FontWeight.bold,
                            color: colors.primary)),
                  ],
                );
                final staffBadge = Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12)),
                  child: Text('${_previewData!.length} Staff',
                      style: TextStyle(
                          color: colors.primary, fontWeight: FontWeight.bold)),
                );

                if (compact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      totalBlock,
                      const SizedBox(height: 12),
                      staffBadge,
                    ],
                  );
                }

                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [totalBlock, staffBadge],
                );
              },
            ),
          ),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  final String label;
  final double amount;
  final String cur;
  final bool isNegative;

  const _InfoChip(this.label, this.amount, this.cur, {this.isNegative = false});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accent = isNegative ? colors.danger : colors.info;
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Text(
        '$label: ${isNegative ? '-' : '+'}$cur ${NumberFormat('#,##0.00').format(amount.abs())}',
        style:
            TextStyle(fontSize: 10, color: accent, fontWeight: FontWeight.w500),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
