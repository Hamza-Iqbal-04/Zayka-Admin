import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../main.dart';
import '../../../services/core/app_feature_service.dart';
import '../../../services/staff/payroll_service.dart';
import '../../../services/staff/payroll_action_guard.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../utils/responsive_helper.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../Widgets/large_kpi_card.dart';

class RunPayrollTab extends StatefulWidget {
  const RunPayrollTab({super.key});

  @override
  State<RunPayrollTab> createState() => _RunPayrollTabState();
}

class _RunPayrollTabState extends State<RunPayrollTab>
    with AutomaticKeepAliveClientMixin {
  DateTime _startDate = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _endDate = DateTime(DateTime.now().year, DateTime.now().month + 1, 0);
  bool _isLoading = false;
  List<PayrollSummary>? _previewData;
  String? _lastSavedRunId;
  DateTime? _dataComputedAt;
  List<String>? _lastComputedBranchIds;
  PayrollPreviewFingerprint? _previewFingerprint;
  bool _isOverlapping = false;
  String? _overlappingRunMessage;
  // Number of staff skipped because they're already in another run for this period.
  int _alreadyProcessedCount = 0;

  @override
  bool get wantKeepAlive => true;

  bool _canUsePayrollForCurrentTier() {
    final features = context.read<AppFeatureService>();
    return PayrollActionGuard.payrollOperational(features);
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
    if (!mounted) return;
    try {
      final branchFilter = context.read<BranchFilterService>();
      final branchIds = branchFilter.getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );
      final runId = await PayrollService().findExistingPayrollRunId(
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
      );
      
      final overlappingRun = await PayrollService().findOverlappingPayrollRun(
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
      );

      if (mounted) {
        setState(() {
          _lastSavedRunId = runId;
          if (overlappingRun != null && overlappingRun.id != runId) {
            _isOverlapping = true;
            final isAll = branchFilter.selectedBranchId == null;
            if (isAll) {
              _overlappingRunMessage = 'Overlap detected: Payroll is already approved and locked for Branch: ${overlappingRun.branchIds.join(", ")} (Locked by ${overlappingRun.runBy}). Please cancel or adjust that run first.';
            } else {
              _overlappingRunMessage = 'Overlap detected: Payroll for this period has already been approved and locked at the company-wide level (All Branches / ${overlappingRun.branchIds.join(", ")}) by ${overlappingRun.runBy}. Specific branch actions are restricted.';
            }
          } else {
            _isOverlapping = false;
            _overlappingRunMessage = null;
          }
        });
      }
    } catch (e) {
      debugPrint('⚠️ [RunPayrollTab] _checkIfAlreadySaved error: $e');
    }
  }

  Future<void> _selectDateRange() async {
    if (!_canUsePayrollForCurrentTier()) {
      _showPayrollDisabledNotice();
      return;
    }
    final colors = context.appColors;
    final initialRange = DateTimeRange(start: _startDate, end: _endDate);
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: initialRange,
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: colors.primary,
              onPrimary: Colors.white,
              surface: colors.surface,
              onSurface: colors.textPrimary,
            ),
            dialogBackgroundColor: colors.surface,
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      setState(() {
        _startDate = picked.start;
        _endDate = picked.end;
        _previewData = null;
        _dataComputedAt = null;
        _previewFingerprint = null;
      });
      await _checkIfAlreadySaved();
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
      final branchFilter = context.read<BranchFilterService>();
      final branchId = branchFilter.selectedBranchId;
      final configGuard =
          PayrollActionGuard.checkConfigReady(config, branchId: branchId);
      configGuard.throwIfBlocked();
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );

      final result = await PayrollService().computeForBranch(
        startDate: _startDate,
        endDate: _endDate,
        config: config,
        branchIds: branchIds,
      );

      await _checkIfAlreadySaved();

      if (mounted) {
        setState(() {
          _previewData = result.summaries;
          _alreadyProcessedCount = result.alreadyProcessedCount;
          _dataComputedAt = DateTime.now();
          _lastComputedBranchIds = List.from(branchIds);
          _previewFingerprint = PayrollPreviewFingerprint.fromSummaries(
            month: _startDate.month,
            year: _startDate.year,
            startDate: _startDate,
            endDate: _endDate,
            branchIds: branchIds,
            summaries: result.summaries,
            configSnapshot: config.toConfigSnapshot(branchId),
          );
        });
      }
    } catch (e) {
      debugPrint('🔥 Firestore Index Error (Run Payroll): $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(PayrollActionGuard.friendlyError(e)),
        );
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
      final branchFilter = context.read<BranchFilterService>();
      final branchId = branchFilter.selectedBranchId;
      PayrollActionGuard.checkConfigReady(config, branchId: branchId)
          .throwIfBlocked();
      final user = context.read<UserScopeService>().userEmail;
      final branchIds = branchFilter.getFilterBranchIds(
        context.read<UserScopeService>().branchIds,
      );
      final latestRunId = await PayrollService().findExistingPayrollRunId(
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
      );
      if (latestRunId != null) {
        throw Exception(
          'This payroll period is already approved and locked. Use adjustments for corrections.',
        );
      }
      final overlappingRun = await PayrollService().findOverlappingPayrollRun(
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
      );
      if (overlappingRun != null) {
        final isAll = branchFilter.selectedBranchId == null;
        if (isAll) {
          throw Exception(
            'Overlap detected: Payroll is already approved and locked for Branch: ${overlappingRun.branchIds.join(", ")} (Locked by ${overlappingRun.runBy}). Please cancel or adjust that run first.',
          );
        } else {
          throw Exception(
            'Overlap detected: Payroll for this period has already been approved and locked at the company-wide level (All Branches / ${overlappingRun.branchIds.join(", ")}) by ${overlappingRun.runBy}. Specific branch actions are restricted.',
          );
        }
      }
      final latestPreviewResult = await PayrollService().computeForBranch(
        startDate: _startDate,
        endDate: _endDate,
        config: config,
        branchIds: branchIds,
      );
      final latestFingerprint = PayrollPreviewFingerprint.fromSummaries(
        month: _startDate.month,
        year: _startDate.year,
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
        summaries: latestPreviewResult.summaries,
        configSnapshot: config.toConfigSnapshot(branchId),
      );
      if (_previewFingerprint == null ||
          latestFingerprint != _previewFingerprint) {
        setState(() {
          _previewData = latestPreviewResult.summaries;
          _alreadyProcessedCount = latestPreviewResult.alreadyProcessedCount;
          _dataComputedAt = DateTime.now();
          _lastComputedBranchIds = List.from(branchIds);
          _previewFingerprint = latestFingerprint;
        });
        throw Exception('Payroll preview is stale. Re-compute required.');
      }

      final newRunId = await PayrollService().savePayrollRun(
        startDate: _startDate,
        endDate: _endDate,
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
        showAppErrorDialog(
          context,
          Exception(PayrollActionGuard.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool get _isStalePreview {
    if (_previewData == null ||
        _previewData!.isEmpty ||
        _dataComputedAt == null) {
      return false;
    }
    final pd = _previewData!.first;
    if (pd.startDate == null || pd.endDate == null) {
      if (pd.month != _startDate.month || pd.year != _startDate.year) {
        return true;
      }
    } else {
      if (pd.startDate!.year != _startDate.year ||
          pd.startDate!.month != _startDate.month ||
          pd.startDate!.day != _startDate.day ||
          pd.endDate!.year != _endDate.year ||
          pd.endDate!.month != _endDate.month ||
          pd.endDate!.day != _endDate.day) {
        return true;
      }
    }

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
    return _endDate.isAfter(DateTime.now());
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
              if (summary.totalLateMinutes > 0)
                _TextInfoChip(
                  'Late',
                  '${summary.totalLateMinutes}m',
                  color: colors.warning,
                ),
              if (summary.absentDays > 0)
                _TextInfoChip(
                  'Absent',
                  '${summary.absentDays}d',
                  color: colors.danger,
                ),
              if (summary.approvedLeaveDays > 0)
                _TextInfoChip(
                  'Paid leave',
                  '${summary.approvedLeaveDays}d',
                  color: colors.info,
                ),
              if (summary.unpaidLeaveDays > 0)
                _TextInfoChip(
                  'Unpaid leave',
                  '${summary.unpaidLeaveDays}d',
                  color: colors.warning,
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
    final branchFilter = context.watch<BranchFilterService>();
    final branchId = branchFilter.selectedBranchId;
    final branchLabel = branchId == null
        ? 'All Branches'
        : branchFilter.getBranchName(branchId);
    final cur = config.getConfigForBranch(branchId).currency;
    final branchIds = branchFilter.getFilterBranchIds(
      context.watch<UserScopeService>().branchIds,
    );
    final totalNet = _previewData?.fold<double>(0, (p, c) => p + c.netPay) ?? 0;
    final totalGross = _previewData?.fold<double>(
          0,
          (p, c) => p + c.totalGrossEarnings,
        ) ??
        0;
    final totalAllowances = _previewData?.fold<double>(
          0,
          (p, c) => p + c.housingAllowance + c.transportAllowance,
        ) ??
        0;
    final totalDeductions = _previewData?.fold<double>(
          0,
          (p, c) => p + c.totalDeductions,
        ) ??
        0;
    final overtimePay = _previewData?.fold<double>(
          0,
          (p, c) => p + c.overtimePay,
        ) ??
        0;
    final absenceLateImpact = _previewData?.fold<double>(
          0,
          (p, c) =>
              p +
              c.absentDeduction +
              c.partialDeduction +
              c.lateDeduction +
              c.earlyLeaveDeduction,
        ) ??
        0;
    final overtimeMinutes = _previewData?.fold<int>(
          0,
          (p, c) => p + c.totalOvertimeMinutes,
        ) ??
        0;
    final lateMinutes = _previewData?.fold<int>(
          0,
          (p, c) => p + c.totalLateMinutes,
        ) ??
        0;
    final warningCount =
        _previewData?.where((s) => s.hasSalaryWarning).length ?? 0;
    final paidLeaveDays = _previewData?.fold<int>(
          0,
          (p, c) => p + c.approvedLeaveDays,
        ) ??
        0;
    final unpaidLeaveDays = _previewData?.fold<int>(
          0,
          (p, c) => p + c.unpaidLeaveDays,
        ) ??
        0;
    final numberFormat = NumberFormat('#,##0.00');
    final colors = context.appColors;
    final previewContent = _previewData == null
        ? _buildScrollableEmptyPrompt(
            colors: colors,
            icon: Icons.receipt_long_rounded,
            title: 'Prepare a payroll preview',
            message:
                'Select a month, confirm the branch scope, then run payroll to review staff payouts.',
          )
        : _previewData!.isEmpty
            ? _alreadyProcessedCount > 0
                ? _buildScrollableEmptyPrompt(
                    colors: colors,
                    icon: Icons.check_circle_outline_rounded,
                    title: 'Already covered by another payroll run',
                    message:
                        '$_alreadyProcessedCount employee${_alreadyProcessedCount == 1 ? '' : 's'} in this scope '
                        '${_alreadyProcessedCount == 1 ? 'was' : 'were'} already processed in a separate payroll run for this period. '
                        'No new processing is needed. If you want to revise, cancel the existing run first.',
                  )
                : _buildScrollableEmptyPrompt(
                    colors: colors,
                    icon: Icons.event_busy_rounded,
                    title: 'No employees to process',
                    message:
                        'No active employees with attendance records were found for this period and branch scope. '
                        'Make sure staff have attendance logged, or widen the date range.',
                  )
            : isDesktop
                ? _buildDesktopPayrollReview(
                    colors: colors,
                    numberFormat: numberFormat,
                    cur: cur,
                  )
                : _buildMobilePayrollReviewList(
                    colors: colors,
                    numberFormat: numberFormat,
                  );

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.only(
              bottom: _previewData != null && !_isStalePreview ? 16 : 32,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildRunControlPanel(
                  colors: colors,
                  branchLabel: branchLabel,
                  branchCount: branchIds.length,
                  configReady: config.isLoaded,
                  warningCount: warningCount,
                  currency: cur,
                ),
                if (_isStalePreview)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.warning_rounded,
                    color: colors.warning,
                    message:
                        'Preview is stale. Re-compute before approving this payroll run.',
                  ),
                if (_isOverlapping)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.warning_amber_rounded,
                    color: colors.danger,
                    message: _overlappingRunMessage ?? 'Overlapping payroll run detected.',
                  ),
                if (_isPartialMonth && !_isStalePreview)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.info_rounded,
                    color: colors.info,
                    message:
                        'Current month payroll is in progress. Only days up to today are counted.',
                  ),
                if (_hasZeroSalary && !_isStalePreview)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.error_outline_rounded,
                    color: colors.danger,
                    message:
                        'Some staff have no salary set. Review highlighted rows before approval.',
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    isDesktop ? 24 : 16,
                    16,
                    isDesktop ? 24 : 16,
                    0,
                  ),
                  child: _buildPayrollKpiGrid(
                    colors: colors,
                    numberFormat: numberFormat,
                    cur: cur,
                    branchLabel: branchLabel,
                    branchCount: branchIds.length,
                    configReady: config.isLoaded,
                    totalNet: totalNet,
                    totalGross: totalGross,
                    totalAllowances: totalAllowances,
                    totalDeductions: totalDeductions,
                    overtimePay: overtimePay,
                    absenceLateImpact: absenceLateImpact,
                    lateMinutes: lateMinutes,
                    overtimeMinutes: overtimeMinutes,
                    warningCount: warningCount,
                    paidLeaveDays: paidLeaveDays,
                    unpaidLeaveDays: unpaidLeaveDays,
                  ),
                ),
                previewContent,
              ],
            ),
          ),
        ),
        if (_previewData != null && !_isStalePreview)
          _buildPayrollSummaryBar(
            colors: colors,
            cur: cur,
            totalNet: totalNet,
            totalGross: totalGross,
            staffCount: _previewData!.length,
            numberFormat: numberFormat,
          ),
      ],
    );
  }

  Widget _buildScrollableEmptyPrompt({
    required AppThemeColors colors,
    required IconData icon,
    required String title,
    required String message,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 64),
      child: SizedBox(
        height: 320,
        child: _buildEmptyPrompt(
          colors: colors,
          icon: icon,
          title: title,
          message: message,
        ),
      ),
    );
  }

  Widget _buildMobilePayrollReviewList({
    required AppThemeColors colors,
    required NumberFormat numberFormat,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        children: [
          for (var index = 0; index < _previewData!.length; index++)
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: Duration(milliseconds: 300 + index * 60),
              curve: Curves.easeOutCubic,
              builder: (ctx, val, child) => Opacity(
                opacity: val,
                child: Transform.translate(
                  offset: Offset(0, 20 * (1 - val)),
                  child: child,
                ),
              ),
              child: Container(
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: colors.border),
                  boxShadow: colors.panelShadow(blur: 14, y: 6),
                ),
                child: _buildMobilePayrollCard(
                  summary: _previewData![index],
                  initials: _initials(_previewData![index].staffName),
                  numberFormat: numberFormat,
                  colors: colors,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPayrollKpiGrid({
    required AppThemeColors colors,
    required NumberFormat numberFormat,
    required String cur,
    required String branchLabel,
    required int branchCount,
    required bool configReady,
    required double totalNet,
    required double totalGross,
    required double totalAllowances,
    required double totalDeductions,
    required double overtimePay,
    required double absenceLateImpact,
    required int lateMinutes,
    required int overtimeMinutes,
    required int warningCount,
    required int paidLeaveDays,
    required int unpaidLeaveDays,
  }) {
    final preview = _previewData;
    final staffCount = preview?.length ?? 0;
    final hasPreview = preview != null;
    final avgNet = staffCount == 0 ? 0.0 : totalNet / staffCount;
    final approvalLabel = _lastSavedRunId != null
        ? 'Approved'
        : _isStalePreview
            ? 'Stale'
            : hasPreview
                ? 'Draft'
                : 'Not computed';

    final metrics = hasPreview
        ? <LargeKpiMetric>[
            LargeKpiMetric(
              label: 'Net Payroll',
              value: '$cur ${numberFormat.format(totalNet)}',
              trend: approvalLabel,
              icon: Icons.payments_rounded,
              color: colors.primary,
              progress: totalGross <= 0 ? 0 : totalNet / totalGross,
            ),
            LargeKpiMetric(
              label: 'Gross Earnings',
              value: '$cur ${numberFormat.format(totalGross)}',
              trend: 'Before deductions',
              icon: Icons.account_balance_wallet_rounded,
              color: colors.info,
              progress: totalGross <= 0 ? 0 : 1,
            ),
            LargeKpiMetric(
              label: 'Staff Included',
              value: '$staffCount',
              trend: branchLabel,
              icon: Icons.groups_rounded,
              color: colors.info,
              progress: staffCount == 0 ? 0 : 1,
            ),
            LargeKpiMetric(
              label: 'Average Net',
              value: '$cur ${numberFormat.format(avgNet)}',
              trend: 'Per employee',
              icon: Icons.trending_up_rounded,
              color: colors.primary,
              progress: totalGross <= 0 ? 0 : avgNet / totalGross,
            ),
            LargeKpiMetric(
              label: 'Allowances',
              value: '$cur ${numberFormat.format(totalAllowances)}',
              trend: 'Housing + transport',
              icon: Icons.add_card_rounded,
              color: colors.success,
              progress: totalGross <= 0 ? 0 : totalAllowances / totalGross,
            ),
            LargeKpiMetric(
              label: 'Deductions',
              value: '$cur ${numberFormat.format(totalDeductions)}',
              trend: totalDeductions > 0 ? 'Review' : 'Clear',
              icon: Icons.remove_circle_outline_rounded,
              color: totalDeductions > 0 ? colors.warning : colors.success,
              progress: totalGross <= 0 ? 0 : totalDeductions / totalGross,
            ),
            LargeKpiMetric(
              label: 'Overtime Impact',
              value: '$cur ${numberFormat.format(overtimePay)}',
              trend: '$overtimeMinutes min',
              icon: Icons.more_time_rounded,
              color: colors.success,
              progress: totalGross <= 0 ? 0 : overtimePay / totalGross,
            ),
            LargeKpiMetric(
              label: 'Late / Absence',
              value: '$cur ${numberFormat.format(absenceLateImpact)}',
              trend: '$lateMinutes late min',
              icon: Icons.event_busy_rounded,
              color: absenceLateImpact > 0 ? colors.warning : colors.success,
              progress: totalGross <= 0 ? 0 : absenceLateImpact / totalGross,
            ),
            LargeKpiMetric(
              label: 'Leave Impact',
              value: '$paidLeaveDays / $unpaidLeaveDays',
              trend: 'Paid / unpaid days',
              icon: Icons.beach_access_rounded,
              color: unpaidLeaveDays > 0 ? colors.warning : colors.info,
              progress: (paidLeaveDays + unpaidLeaveDays) == 0
                  ? 0
                  : paidLeaveDays / (paidLeaveDays + unpaidLeaveDays),
            ),
            LargeKpiMetric(
              label: 'Warnings',
              value: '$warningCount',
              trend: warningCount == 0 ? 'Clean' : 'Needs setup',
              icon: Icons.warning_amber_rounded,
              color: warningCount == 0 ? colors.success : colors.danger,
              progress: staffCount == 0 ? 0 : 1 - (warningCount / staffCount),
            ),
          ]
        : <LargeKpiMetric>[
            LargeKpiMetric(
              label: 'Payroll Period',
              value: '${DateFormat('dd MMM').format(_startDate)} - ${DateFormat('dd MMM').format(_endDate)}',
              trend: 'Ready to preview',
              icon: Icons.calendar_month_rounded,
              color: colors.primary,
              progress: 0.45,
            ),
            LargeKpiMetric(
              label: 'Branch Scope',
              value: branchCount == 0 ? 'All' : '$branchCount',
              trend: branchLabel,
              icon: Icons.storefront_rounded,
              color: colors.info,
              progress: branchCount == 0 ? 0.7 : 1,
            ),
            LargeKpiMetric(
              label: 'Rules Status',
              value: configReady ? 'Ready' : 'Loading',
              trend: cur,
              icon: Icons.rule_rounded,
              color: configReady ? colors.success : colors.warning,
              progress: configReady ? 1 : 0.35,
            ),
            LargeKpiMetric(
              label: 'Approval State',
              value: approvalLabel,
              trend: _lastSavedRunId == null ? 'Open period' : 'Locked',
              icon: _lastSavedRunId == null
                  ? Icons.edit_note_rounded
                  : Icons.lock_rounded,
              color: _lastSavedRunId == null ? colors.primary : colors.success,
              progress: _lastSavedRunId == null ? 0.4 : 1,
            ),
            LargeKpiMetric(
              label: 'Attendance Source',
              value: 'Live',
              trend: 'Used at compute',
              icon: Icons.fact_check_rounded,
              color: colors.info,
              progress: 0.55,
            ),
          ];

    return LargeKpiGrid(
      metrics: metrics,
      cardBg: colors.surface,
      glassBorder: colors.border,
      premiumShadow: colors.panelShadow(blur: 18, y: 8),
      appTextVariant: colors.textMuted,
      appText: colors.textPrimary,
    );
  }

  Widget _buildRunControlPanel({
    required AppThemeColors colors,
    required String branchLabel,
    required int branchCount,
    required bool configReady,
    required int warningCount,
    required String currency,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 18, y: 8),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 760;
            final periodSelector = InkWell(
              onTap: _isLoading ? null : _selectDateRange,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: colors.surfaceSubtle,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: colors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.calendar_today_rounded,
                      size: 18,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${DateFormat('dd MMM yyyy').format(_startDate)} - ${DateFormat('dd MMM yyyy').format(_endDate)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 14,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.arrow_drop_down_rounded,
                      color: colors.textSecondary,
                    ),
                  ],
                ),
              ),
            );

            final actions = Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _RunStatusBadge(
                  icon: Icons.storefront_rounded,
                  label: branchLabel,
                  color: colors.primary,
                ),
                _RunStatusBadge(
                  icon: configReady
                      ? Icons.verified_rounded
                      : Icons.sync_problem_rounded,
                  label: configReady ? 'Rules ready' : 'Rules loading',
                  color: configReady ? colors.success : colors.warning,
                ),
                _RunStatusBadge(
                  icon: _lastSavedRunId != null
                      ? Icons.lock_rounded
                      : _isStalePreview
                          ? Icons.warning_rounded
                          : Icons.edit_note_rounded,
                  label: _lastSavedRunId != null
                      ? 'Approved'
                      : _isStalePreview
                          ? 'Stale'
                          : 'Draft',
                  color: _lastSavedRunId != null
                      ? colors.success
                      : _isStalePreview
                          ? colors.warning
                          : colors.info,
                ),
                if (_isPartialMonth)
                  _RunStatusBadge(
                    icon: Icons.timelapse_rounded,
                    label: 'Partial month',
                    color: colors.info,
                  ),
                if (warningCount > 0)
                  _RunStatusBadge(
                    icon: Icons.warning_amber_rounded,
                    label: '$warningCount warnings',
                    color: colors.danger,
                  ),
                if (_dataComputedAt != null)
                  _RunStatusBadge(
                    icon: Icons.update_rounded,
                    label:
                        'Computed ${DateFormat('HH:mm').format(_dataComputedAt!)}',
                    color: colors.textMuted,
                  ),
                ElevatedButton.icon(
                  onPressed: _isLoading ? null : _runGeneration,
                  icon: _isLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.play_arrow_rounded),
                  label: Text(
                    _previewData == null ? 'Run Payroll' : 'Re-compute',
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 16,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    elevation: 0,
                  ),
                ),
                if (_previewData != null && !_isStalePreview)
                  ElevatedButton.icon(
                    onPressed: _isLoading || _lastSavedRunId != null || _isOverlapping
                        ? null
                        : _savePayroll,
                    icon: Icon(_lastSavedRunId == null
                        ? (_isOverlapping ? Icons.block_outlined : Icons.verified_rounded)
                        : Icons.lock_outline_rounded),
                    label: Text(_lastSavedRunId == null
                        ? (_isOverlapping ? 'Blocked (Overlap)' : 'Approve & Lock')
                        : 'Locked Snapshot'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.success,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 16,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                  ),
              ],
            );

            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  periodSelector,
                  const SizedBox(height: 14),
                  actions,
                  const SizedBox(height: 12),
                  _PayrollReadinessStrip(
                    colors: colors,
                    branchLabel: branchLabel,
                    branchCount: branchCount,
                    currency: currency,
                    configReady: configReady,
                    computedAt: _dataComputedAt,
                  ),
                ],
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    periodSelector,
                    const SizedBox(width: 16),
                    Expanded(child: actions),
                  ],
                ),
                const SizedBox(height: 14),
                _PayrollReadinessStrip(
                  colors: colors,
                  branchLabel: branchLabel,
                  branchCount: branchCount,
                  currency: currency,
                  configReady: configReady,
                  computedAt: _dataComputedAt,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStatusNotice({
    required AppThemeColors colors,
    required IconData icon,
    required Color color,
    required String message,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.24)),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyPrompt({
    required AppThemeColors colors,
    required IconData icon,
    required String title,
    required String message,
  }) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 18, y: 8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(icon, size: 32, color: colors.primary),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                color: colors.textPrimary,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textSecondary,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopPayrollReview({
    required AppThemeColors colors,
    required NumberFormat numberFormat,
    required String cur,
  }) {
    final reviewHeight =
        (MediaQuery.sizeOf(context).height * 0.58).clamp(420.0, 660.0);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: SizedBox(
        height: reviewHeight,
        child: Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: colors.border),
            boxShadow: colors.panelShadow(blur: 18, y: 8),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Payroll Review',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    Text(
                      '${_previewData!.length} staff',
                      style: TextStyle(
                        color: colors.textMuted,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(
                  color: colors.surfaceSubtle,
                  border: Border(
                    top: BorderSide(color: colors.border),
                    bottom: BorderSide(color: colors.border),
                  ),
                ),
                child: _PayrollReviewHeader(colors: colors),
              ),
              Expanded(
                child: ListView.separated(
                  padding: EdgeInsets.zero,
                  itemCount: _previewData!.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    color: colors.border,
                  ),
                  itemBuilder: (context, index) {
                    final summary = _previewData![index];
                    return _PayrollReviewRow(
                      summary: summary,
                      initials: _initials(summary.staffName),
                      numberFormat: numberFormat,
                      cur: cur,
                      colors: colors,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPayrollSummaryBar({
    required AppThemeColors colors,
    required String cur,
    required double totalNet,
    required double totalGross,
    required int staffCount,
    required NumberFormat numberFormat,
  }) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
        boxShadow: colors.panelShadow(blur: 14, y: -4),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 620;
          final totalBlock = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'TOTAL NET PAYROLL',
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$cur ${numberFormat.format(totalNet)}',
                style: TextStyle(
                  fontSize: compact ? 22 : 28,
                  fontWeight: FontWeight.w900,
                  color: colors.primary,
                ),
              ),
            ],
          );
          final chips = Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _RunStatusBadge(
                icon: Icons.groups_rounded,
                label: '$staffCount Staff',
                color: colors.primary,
              ),
              _RunStatusBadge(
                icon: Icons.account_balance_wallet_rounded,
                label: 'Gross $cur ${numberFormat.format(totalGross)}',
                color: colors.info,
              ),
            ],
          );

          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                totalBlock,
                const SizedBox(height: 12),
                chips,
              ],
            );
          }

          return Row(
            children: [
              Expanded(child: totalBlock),
              chips,
            ],
          );
        },
      ),
    );
  }

  String _initials(String name) {
    final initials = name
        .split(' ')
        .where((part) => part.trim().isNotEmpty)
        .take(2)
        .map((part) => part.trim()[0].toUpperCase())
        .join();
    return initials.isEmpty ? '?' : initials;
  }
}

class _RunStatusBadge extends StatelessWidget {
  const _RunStatusBadge({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PayrollReadinessStrip extends StatelessWidget {
  const _PayrollReadinessStrip({
    required this.colors,
    required this.branchLabel,
    required this.branchCount,
    required this.currency,
    required this.configReady,
    required this.computedAt,
  });

  final AppThemeColors colors;
  final String branchLabel;
  final int branchCount;
  final String currency;
  final bool configReady;
  final DateTime? computedAt;

  @override
  Widget build(BuildContext context) {
    final items = [
      _ReadinessItem(
        icon: Icons.account_tree_rounded,
        label: 'Scope',
        value: branchCount == 0 ? branchLabel : '$branchCount branch scope',
      ),
      _ReadinessItem(
        icon: Icons.rule_folder_rounded,
        label: 'Rules',
        value: configReady ? '$currency configured' : 'Checking setup',
      ),
      const _ReadinessItem(
        icon: Icons.fact_check_rounded,
        label: 'Attendance',
        value: 'Live records used on compute',
      ),
      _ReadinessItem(
        icon: Icons.schedule_rounded,
        label: 'Preview',
        value: computedAt == null
            ? 'Not computed yet'
            : 'Computed ${DateFormat('MMM dd, HH:mm').format(computedAt!)}',
      ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          for (final item in items)
            _ReadinessChip(
              item: item,
              colors: colors,
            ),
        ],
      ),
    );
  }
}

class _ReadinessItem {
  const _ReadinessItem({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;
}

class _ReadinessChip extends StatelessWidget {
  const _ReadinessChip({
    required this.item,
    required this.colors,
  });

  final _ReadinessItem item;
  final AppThemeColors colors;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(item.icon, size: 16, color: colors.primary),
          const SizedBox(width: 7),
          Flexible(
            child: RichText(
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              text: TextSpan(
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
                children: [
                  TextSpan(text: '${item.label}: '),
                  TextSpan(
                    text: item.value,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PayrollReviewHeader extends StatelessWidget {
  const _PayrollReviewHeader({required this.colors});

  final AppThemeColors colors;

  @override
  Widget build(BuildContext context) {
    Text label(String value) => Text(
          value.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textMuted,
            fontSize: 10,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.8,
          ),
        );

    return Row(
      children: [
        Expanded(flex: 4, child: label('Staff')),
        Expanded(flex: 3, child: label('Attendance')),
        Expanded(flex: 3, child: label('Earnings')),
        Expanded(flex: 3, child: label('Deductions')),
        Expanded(flex: 2, child: label('Leave')),
        Expanded(flex: 2, child: label('Net Pay')),
      ],
    );
  }
}

class _PayrollReviewRow extends StatelessWidget {
  const _PayrollReviewRow({
    required this.summary,
    required this.initials,
    required this.numberFormat,
    required this.cur,
    required this.colors,
  });

  final PayrollSummary summary;
  final String initials;
  final NumberFormat numberFormat;
  final String cur;
  final AppThemeColors colors;

  @override
  Widget build(BuildContext context) {
    final lateOtLabel = [
      if (summary.totalLateMinutes > 0) '${summary.totalLateMinutes}m late',
      if (summary.totalOvertimeMinutes > 0)
        '+${summary.totalOvertimeMinutes}m OT',
    ].join(' / ');
    final earningsDetail = [
      if (summary.grossBasePay > 0)
        'Base ${numberFormat.format(summary.grossBasePay)}',
      if (summary.totalAllowancePay > 0)
        'Allow ${numberFormat.format(summary.totalAllowancePay)}',
      if (summary.overtimePay > 0)
        'OT ${numberFormat.format(summary.overtimePay)}',
    ].join(' • ');
    final deductionDetail = [
      if (summary.absentDeduction > 0)
        'Absent ${numberFormat.format(summary.absentDeduction)}',
      if (summary.partialDeduction > 0)
        'Partial ${numberFormat.format(summary.partialDeduction)}',
      if (summary.lateDeduction > 0)
        'Late ${numberFormat.format(summary.lateDeduction)}',
      if (summary.earlyLeaveDeduction > 0)
        'Early ${numberFormat.format(summary.earlyLeaveDeduction)}',
    ].join(' • ');
    final attendanceDetail = [
      '${summary.presentDays} present',
      if (summary.absentDays > 0) '${summary.absentDays} absent',
      if (summary.partialDays > 0) '${summary.partialDays} partial',
      if (lateOtLabel.isNotEmpty) lateOtLabel,
    ].join(' • ');
    final leaveDetail = [
      if (summary.approvedLeaveDays > 0) '${summary.approvedLeaveDays} paid',
      if (summary.unpaidLeaveDays > 0) '${summary.unpaidLeaveDays} unpaid',
    ].join(' • ');

    Widget amount(String value, {Color? color, bool muted = false}) {
      return Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: muted ? colors.textMuted : color ?? colors.textPrimary,
          fontWeight: FontWeight.w800,
          fontSize: 12,
        ),
      );
    }

    Widget detailBlock({
      required String title,
      required String subtitle,
      Color? titleColor,
      bool muted = false,
    }) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          amount(title, color: titleColor, muted: muted),
          const SizedBox(height: 3),
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Center(
                    child: Text(
                      initials,
                      style: TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        summary.staffName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        summary.staffRole.isEmpty ? 'Staff' : summary.staffRole,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (summary.hasSalaryWarning)
                        Text(
                          'No salary set',
                          style: TextStyle(
                            color: colors.danger,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: detailBlock(
              title: '${summary.presentDays} days',
              subtitle: attendanceDetail,
              titleColor: colors.info,
            ),
          ),
          Expanded(
            flex: 3,
            child: detailBlock(
              title: '$cur ${numberFormat.format(summary.totalGrossEarnings)}',
              subtitle: earningsDetail.isEmpty ? 'No earnings' : earningsDetail,
              titleColor: colors.success,
            ),
          ),
          Expanded(
            flex: 3,
            child: detailBlock(
              title: summary.totalDeductions > 0
                  ? '-$cur ${numberFormat.format(summary.totalDeductions)}'
                  : 'None',
              subtitle:
                  deductionDetail.isEmpty ? 'No deductions' : deductionDetail,
              titleColor:
                  summary.totalDeductions > 0 ? colors.danger : colors.success,
              muted: summary.totalDeductions <= 0,
            ),
          ),
          Expanded(
            flex: 2,
            child: detailBlock(
              title: leaveDetail.isEmpty ? 'None' : leaveDetail,
              subtitle: 'Paid / unpaid',
              titleColor: summary.unpaidLeaveDays > 0
                  ? colors.warning
                  : colors.textMuted,
              muted: leaveDetail.isEmpty,
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: summary.netPay > 0
                      ? colors.success.withValues(alpha: 0.10)
                      : colors.warning.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$cur ${numberFormat.format(summary.netPay)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: summary.netPay > 0 ? colors.success : colors.warning,
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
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

class _TextInfoChip extends StatelessWidget {
  const _TextInfoChip(
    this.label,
    this.value, {
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 180),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          fontSize: 10,
          color: color,
          fontWeight: FontWeight.w600,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
