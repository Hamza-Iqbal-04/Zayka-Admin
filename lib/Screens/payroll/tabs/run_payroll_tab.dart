import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../main.dart';
import '../../../services/core/app_feature_service.dart';
import '../../../services/staff/payroll_service.dart';
import '../../../services/staff/payroll_action_guard.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../utils/currency_formatter.dart';
import '../../../utils/responsive_helper.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../Widgets/large_kpi_card.dart';
import '../widgets/payroll_chips.dart';

class _RunPayrollIntent extends Intent {
  const _RunPayrollIntent();
}

class _ApprovePayrollIntent extends Intent {
  const _ApprovePayrollIntent();
}

enum _PayrollSortColumn {
  name,
  attendance,
  earnings,
  deductions,
  leave,
  netPay,
}

class RunPayrollTab extends StatefulWidget {
  const RunPayrollTab({super.key});

  @override
  State<RunPayrollTab> createState() => _RunPayrollTabState();
}

class _RunPayrollTabState extends State<RunPayrollTab>
    with AutomaticKeepAliveClientMixin {
  final _payrollService = PayrollService();
  // CRIT-B: Use late fields initialized in initState from Qatar time to avoid
  // stale month-boundary issues when the widget is created before midnight.
  late DateTime _startDate;
  late DateTime _endDate;
  bool _isLoading = false;
  List<PayrollSummary>? _previewData;
  String? _lastSavedRunId;
  bool _isReopenedRun = false;
  PayrollRun? _existingRunDetails;
  DateTime? _dataComputedAt;
  List<String>? _lastComputedBranchIds;
  List<String>? _computingForBranchIds;
  PayrollPreviewFingerprint? _previewFingerprint;
  bool _isOverlapping = false;
  String? _overlappingRunMessage;
  // Number of staff skipped because they're already in another run for this period.
  int _alreadyProcessedCount = 0;

  // Review table sorting & filtering state
  String _previewSearchQuery = '';
  _PayrollSortColumn _sortColumn = _PayrollSortColumn.name;
  bool _sortAscending = true;
  final _searchController = TextEditingController();

  List<PayrollSummary> get _filteredAndSortedPreview {
    if (_previewData == null) return [];
    var list = _previewData!;
    if (_previewSearchQuery.trim().isNotEmpty) {
      final q = _previewSearchQuery.trim().toLowerCase();
      list = list.where((s) =>
        s.staffName.toLowerCase().contains(q) ||
        s.staffRole.toLowerCase().contains(q) ||
        s.staffEmail.toLowerCase().contains(q)
      ).toList();
    } else {
      list = List.from(list);
    }

    list.sort((a, b) {
      int cmp;
      switch (_sortColumn) {
        case _PayrollSortColumn.name:
          cmp = a.staffName.toLowerCase().compareTo(b.staffName.toLowerCase());
          break;
        case _PayrollSortColumn.attendance:
          cmp = a.presentDays.compareTo(b.presentDays);
          break;
        case _PayrollSortColumn.earnings:
          cmp = a.totalGrossEarnings.compareTo(b.totalGrossEarnings);
          break;
        case _PayrollSortColumn.deductions:
          cmp = a.totalDeductions.compareTo(b.totalDeductions);
          break;
        case _PayrollSortColumn.leave:
          cmp = a.approvedLeaveDays.compareTo(b.approvedLeaveDays);
          break;
        case _PayrollSortColumn.netPay:
          cmp = a.netPay.compareTo(b.netPay);
          break;
      }
      return _sortAscending ? cmp : -cmp;
    });

    return list;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  bool get wantKeepAlive => true;

  static bool _globalComputeInProgress = false;
  static DateTime? _lastComputeTime;
  String? _lastObservedBranchId;
  bool _hasInitializedBranch = false;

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
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter = Provider.of<BranchFilterService>(context, listen: true);
    final currentBranchId = branchFilter.selectedBranchId;
    if (!_hasInitializedBranch) {
      _lastObservedBranchId = currentBranchId;
      _hasInitializedBranch = true;
    } else if (_lastObservedBranchId != currentBranchId) {
      _lastObservedBranchId = currentBranchId;
      // MEDIUM-8: Reset preview & run status when branch selection changes
      setState(() {
        _previewData = null;
        _dataComputedAt = null;
        _previewFingerprint = null;
        _lastSavedRunId = null;
        _isReopenedRun = false;
        _existingRunDetails = null;
        _isOverlapping = false;
        _overlappingRunMessage = null;
        _alreadyProcessedCount = 0;
      });
      _checkIfAlreadySaved();
    }
  }

  @override
  void initState() {
    super.initState();
    // CRIT-B: Initialize from Qatar time so month boundary is always correct,
    // regardless of what timezone the device is in.
    final now = TimeUtils.nowQatar();
    _startDate = DateTime(now.year, now.month, 1);
    _endDate = DateTime(now.year, now.month + 1, 0);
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
      final results = await Future.wait([
        _payrollService.findExistingPayrollRunId(
          startDate: _startDate,
          endDate: _endDate,
          branchIds: branchIds,
        ),
        _payrollService.findOverlappingPayrollRun(
          startDate: _startDate,
          endDate: _endDate,
          branchIds: branchIds,
        ),
      ]);
      final runId = results[0] as String?;
      final overlappingRun = results[1] as PayrollRun?;
      PayrollRun? existingRunDetails;
      bool isReopened = false;
      if (runId != null) {
        try {
          existingRunDetails = await _payrollService.getPayrollRunById(runId);
          if (existingRunDetails != null && existingRunDetails.isReopened) {
            isReopened = true;
          }
        } catch (e) {
          debugPrint(
              '⚠️ [RunPayrollTab] error loading existing run details: $e');
        }
      }

      if (mounted) {
        setState(() {
          _lastSavedRunId = runId;
          _isReopenedRun = isReopened;
          _existingRunDetails = existingRunDetails;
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

  Future<void> _showUnlockPeriodDialog() async {
    if (_lastSavedRunId == null) return;
    final reasonCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final colors = context.appColors;
    final userScope = context.read<UserScopeService>();
    final currentUser = userScope.userEmail;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.lock_open_rounded, color: colors.warning),
            const SizedBox(width: 10),
            const Text('Unlock & Reopen Payroll',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Unlocking will reopen this payroll period and release locks on all attendance records, allowing time cards and leaves to be adjusted before re-locking.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: reasonCtrl,
                decoration: const InputDecoration(
                  labelText: 'Mandatory Reason *',
                  hintText: 'e.g. Regularize missed clock-outs, update leaves',
                  border: OutlineInputBorder(),
                ),
                validator: (val) => (val == null || val.trim().isEmpty)
                    ? 'Reason is required'
                    : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: colors.warning),
            onPressed: () {
              if (formKey.currentState?.validate() == true) {
                Navigator.pop(ctx, true);
              }
            },
            child: const Text('Unlock Period'),
          ),
        ],
      ),
    );

    final reasonText = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirmed == true && mounted) {
      setState(() => _isLoading = true);
      try {
        await _payrollService.unlockPayrollRun(
          runId: _lastSavedRunId!,
          unlockedBy: currentUser,
          reason: reasonText,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                  'Payroll period unlocked. Attendance records released for editing.'),
              backgroundColor: Colors.green,
            ),
          );
          await _checkIfAlreadySaved();
          await _runGeneration();
        }
      } catch (e) {
        if (mounted) showAppErrorDialog(context, e);
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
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
      lastDate: DateTime(TimeUtils.nowQatar().year + 10),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: colors.primary,
              onPrimary: Colors.white,
              surface: colors.surface,
              onSurface: colors.textPrimary,
            ),
            dialogTheme: DialogThemeData(backgroundColor: colors.surface),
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
        // MEDIUM-8: Reset run state when date range changes so UI doesn't carry
        // over stale approved/reopened status from the previous period.
        _lastSavedRunId = null;
        _isReopenedRun = false;
        _existingRunDetails = null;
        _isOverlapping = false;
        _overlappingRunMessage = null;
        _alreadyProcessedCount = 0;
      });
      await _checkIfAlreadySaved();
    }
  }

  Future<void> _runGeneration() async {
    if (_isLoading || _globalComputeInProgress) return;
    final now = TimeUtils.nowQatar();
    if (_lastComputeTime != null && now.difference(_lastComputeTime!) < const Duration(milliseconds: 1500)) {
      debugPrint('ℹ️ [Payroll] Computation rate-limited — please wait a moment.');
      return;
    }
    if (!_canUsePayrollForCurrentTier()) {
      _showPayrollDisabledNotice();
      return;
    }
    _globalComputeInProgress = true;
    _lastComputeTime = now;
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
      _computingForBranchIds = List.from(branchIds);

      final result = await _payrollService.computeForBranch(
        startDate: _startDate,
        endDate: _endDate,
        config: config,
        branchIds: branchIds,
      );

      if (!mounted) return;
      final currentBranchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );
      if (!listEquals(_computingForBranchIds, currentBranchIds)) {
        debugPrint('⚠️ [Payroll] Branch selection changed during compute. Discarding stale result.');
        // LOW-7: Inform the user their branch changed and the result was discarded.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Branch changed — payroll preview was discarded. Please re-run payroll.'),
              duration: Duration(seconds: 4),
            ),
          );
        }
        return;
      }

      await _checkIfAlreadySaved();

      if (mounted) {
        setState(() {
          _previewData = result.summaries;
          _alreadyProcessedCount = result.alreadyProcessedCount;
          _dataComputedAt = TimeUtils.nowQatar(); // LOW-4: use Qatar tz for consistency
          _lastComputedBranchIds = List.from(branchIds);
          _previewFingerprint = PayrollPreviewFingerprint.fromSummaries(
            month: _startDate.month,
            year: _startDate.year,
            startDate: _startDate,
            endDate: _endDate,
            branchIds: branchIds,
            summaries: result.summaries,
            configSnapshot: config.toConfigSnapshot(branchId),
            adjustments: _existingRunDetails?.adjustments ?? const {},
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
      _globalComputeInProgress = false;
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _savePayroll() async {
    if (_isLoading || _globalComputeInProgress) return;
    if (_previewData == null || _previewData!.isEmpty) return;
    if (!_canUsePayrollForCurrentTier()) {
      _showPayrollDisabledNotice();
      return;
    }
    if (_lastSavedRunId != null && !_isReopenedRun) {
      showAppErrorDialog(
        context,
        Exception(
          'This payroll period is already approved and locked. Use adjustments for corrections.',
        ),
      );
      return;
    }

    final config = context.read<PayrollConfigService>();
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final branchId = branchFilter.selectedBranchId;
    final user = userScope.userEmail;
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final totalNet = _previewData!.fold<double>(0, (p, c) => p + c.netPay);
    final cur = config.getConfigForBranch(branchId).currency;
    final numberFormat = NumberFormat('#,##0.00');
    final colors = context.appColors;

    final salaryWarnings = _previewData!.where((s) => s.hasSalaryWarning).length;
    final deductionWarnings = _previewData!.where((s) => s.hasDeductionWarning).length;
    final minWageWarnings = _previewData!.where((s) => s.hasMinWageWarning).length;
    final hasWarnings = salaryWarnings > 0 || deductionWarnings > 0 || minWageWarnings > 0;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: colors.success.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.verified_rounded, color: colors.success, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _isReopenedRun ? 'Approve & Re-Lock Payroll' : 'Approve & Lock Payroll',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 18,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Are you sure you want to approve and lock the payroll for ${_previewData!.length} staff member${_previewData!.length == 1 ? '' : 's'}?',
              style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Total Net Payout', style: TextStyle(fontSize: 12, color: colors.textMuted)),
                      Text(
                        '$cur ${numberFormat.format(totalNet)}',
                        style: TextStyle(fontWeight: FontWeight.w900, color: colors.primary, fontSize: 15),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Period', style: TextStyle(fontSize: 12, color: colors.textMuted)),
                      Text(
                        '${DateFormat('dd MMM yyyy').format(_startDate)} - ${DateFormat('dd MMM yyyy').format(_endDate)}',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: colors.textPrimary),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (hasWarnings) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.warning.withValues(alpha: 0.35)),
                ),
                child: Text(
                  [
                    if (salaryWarnings > 0) '$salaryWarnings staff with missing/zero salary',
                    if (deductionWarnings > 0) '$deductionWarnings staff with deductions > 50%',
                    if (minWageWarnings > 0) '$minWageWarnings staff below min wage floor',
                  ].join(' • '),
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: colors.warning),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Text(
              '⚠️ This will lock attendance records and create an official payable expense record for finance.',
              style: TextStyle(fontSize: 12, color: colors.textMuted, height: 1.35),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.success,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('Confirm & Lock'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    _globalComputeInProgress = true;
    setState(() => _isLoading = true);
    try {
      PayrollActionGuard.checkManagePermission(
        permissions: userScope.permissions,
        role: userScope.role,
      ).throwIfBlocked();
      PayrollActionGuard.checkBranchScope(
        requestedBranchIds: branchIds,
        allowedBranchIds: userScope.branchIds,
        isSuperAdmin: userScope.isSuperAdmin,
      ).throwIfBlocked();
      PayrollActionGuard.checkConfigReady(config, branchId: branchId)
          .throwIfBlocked();
      final latestRunId = await _payrollService.findExistingPayrollRunId(
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
      );
      // CRIT-5: Differentiate between an approved run (blocked) and a reopened
      // run (allowed). The _isReopenedRun flag may be stale from initState,
      // so we re-query the latest status at save time.
      if (latestRunId != null) {
        final latestRun = await _payrollService.getPayrollRunById(latestRunId);
        final isCurrentlyReopened = latestRun?.isReopened ?? false;
        if (!isCurrentlyReopened) {
          throw Exception(
            'This payroll period is already approved and locked. Use adjustments for corrections.',
          );
        }
        // Run is reopened — update local state and continue
        if (mounted) {
          setState(() {
            _isReopenedRun = true;
            _existingRunDetails = latestRun;
          });
        }
      }
      final overlappingRun = await _payrollService.findOverlappingPayrollRun(
        startDate: _startDate,
        endDate: _endDate,
        branchIds: branchIds,
      );
      if (overlappingRun != null && overlappingRun.id != latestRunId) {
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
      final latestPreviewResult = await _payrollService.computeForBranch(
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
        adjustments: _existingRunDetails?.adjustments ?? const {},
      );
      if (_previewFingerprint == null ||
          latestFingerprint != _previewFingerprint) {
        setState(() {
          _previewData = latestPreviewResult.summaries;
          _alreadyProcessedCount = latestPreviewResult.alreadyProcessedCount;
          _dataComputedAt = TimeUtils.nowQatar(); // LOW-3: use Qatar time
          _lastComputedBranchIds = List.from(branchIds);
          _previewFingerprint = latestFingerprint;
        });
        throw Exception('Payroll preview is stale. Re-compute required.');
      }

      final newRunId = await _payrollService.savePayrollRun(
        startDate: _startDate,
        endDate: _endDate,
        runBy: user,
        // CRIT-C: Always use freshly computed summaries, not potentially stale
        // _previewData, to prevent saving data that may have been mutated in-place
        // by sort/filter setState calls.
        summaries: latestPreviewResult.summaries,
        branchIds: branchIds,
        config: config,
        forceRegenerate: _isReopenedRun,
      );
      // Keep UI preview in sync with what was actually saved
      if (mounted) {
        setState(() {
          _previewData = latestPreviewResult.summaries;
          _dataComputedAt = TimeUtils.nowQatar(); // LOW-4
        });
      }

      if (mounted) {
        setState(() {
          _lastSavedRunId = newRunId;
          _isReopenedRun = false;
        });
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
      _globalComputeInProgress = false;
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // HIGH-4: Accept branchIds as a parameter instead of calling context.read
  // inside the getter. This ensures the check always uses the same branch scope
  // that is already resolved in the build method (via context.watch).
  bool _isStalePreview(List<String> branchIds) {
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

    if (_lastComputedBranchIds != null) {
      if (_lastComputedBranchIds!.length != branchIds.length ||
          !_lastComputedBranchIds!.every(branchIds.contains)) {
        return true;
      }
    }

    return false;
  }

  bool get _isPartialMonth {
    // CRIT-7: Use Qatar time (AST, UTC+3) not device local time so the
    // partial-month warning is accurate regardless of the admin's timezone.
    return _endDate.isAfter(TimeUtils.nowQatar());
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
              PayrollInfoChip('Base', summary.grossBasePay, summary.currency),
              if (summary.housingAllowance > 0)
                PayrollInfoChip(
                    'Housing', summary.housingAllowance, summary.currency),
              if (summary.transportAllowance > 0)
                PayrollInfoChip(
                    'Transport', summary.transportAllowance, summary.currency),
              if (summary.overtimePay > 0)
                PayrollInfoChip('OT', summary.overtimePay, summary.currency),
              if (summary.totalDeductions > 0)
                PayrollInfoChip(
                  'Deds',
                  -summary.totalDeductions,
                  summary.currency,
                  isNegative: true,
                ),
              if (summary.totalLateMinutes > 0)
                PayrollTextInfoChip(
                  'Late',
                  '${summary.totalLateMinutes}m',
                  color: colors.warning,
                ),
              if (summary.absentDays > 0)
                PayrollTextInfoChip(
                  'Absent',
                  '${summary.absentDays}d',
                  color: colors.danger,
                ),
              if (summary.approvedLeaveDays > 0)
                PayrollTextInfoChip(
                  'Paid leave',
                  '${summary.approvedLeaveDays}d',
                  color: colors.info,
                ),
              if (summary.unpaidLeaveDays > 0)
                PayrollTextInfoChip(
                  'Unpaid leave',
                  '${summary.unpaidLeaveDays}d',
                  color: colors.warning,
                ),
              if (summary.hasDeductionWarning)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: colors.warning.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                        color: colors.warning.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.warning_amber_rounded,
                          size: 12, color: colors.warning),
                      const SizedBox(width: 4),
                      Text(
                        'Deductions > 50% (Law Art. 70)',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: colors.warning),
                      ),
                    ],
                  ),
                ),
              if (summary.hasMinWageWarning)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: colors.danger.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                        color: colors.danger.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.gavel_rounded,
                          size: 12, color: colors.danger),
                      const SizedBox(width: 4),
                      Text(
                        'Below ${CurrencyFormatter.format(1000, null, 0)} Min Wage',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: colors.danger),
                      ),
                    ],
                  ),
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

    final currencies = _previewData
            ?.map((s) => s.currency.trim())
            .where((c) => c.isNotEmpty)
            .toSet() ??
        {};
    final hasMixedCurrencies = currencies.length > 1;

    final isStalePreview = _isStalePreview(branchIds);

    final content = Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.only(
              bottom: _previewData != null && !isStalePreview ? 16 : 32,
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
                  isStalePreview: isStalePreview,
                ),
                if (_isReopenedRun && !isStalePreview)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.lock_open_rounded,
                    color: colors.warning,
                    message:
                        'Period Reopened: This payroll run was unlocked by ${_existingRunDetails?.reopenedBy ?? "Administrator"}'
                        '${_existingRunDetails?.reopenReason != null && _existingRunDetails!.reopenReason!.isNotEmpty ? " (${_existingRunDetails!.reopenReason})" : ""}. '
                        'Attendance records are unlocked for adjustments. Click "Approve & Re-Lock" when adjustments are complete.',
                  ),
                if (isStalePreview)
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
                if (hasMixedCurrencies && !isStalePreview)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.currency_exchange_rounded,
                    color: colors.warning,
                    message:
                        'Multiple currencies detected (${currencies.join(', ')}). Individual currencies are displayed on employee rows.',
                  ),
                if (_isPartialMonth && !isStalePreview)
                  _buildStatusNotice(
                    colors: colors,
                    icon: Icons.info_rounded,
                    color: colors.info,
                    message:
                        'Current month payroll is in progress. Only days up to today are counted.',
                  ),
                if (_hasZeroSalary && !isStalePreview)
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
                    isStalePreview: isStalePreview,
                  ),
                ),
                previewContent,
              ],
            ),
          ),
        ),
        if (_previewData != null && !isStalePreview)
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

    return Shortcuts(
      shortcuts: {
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.enter):
            const _RunPayrollIntent(),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.enter):
            const _RunPayrollIntent(),
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.shift, LogicalKeyboardKey.enter):
            const _ApprovePayrollIntent(),
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.shift, LogicalKeyboardKey.enter):
            const _ApprovePayrollIntent(),
      },
      child: Actions(
        actions: {
          _RunPayrollIntent: CallbackAction<_RunPayrollIntent>(
            onInvoke: (_) {
              if (!_isLoading) _runGeneration();
              return null;
            },
          ),
          _ApprovePayrollIntent: CallbackAction<_ApprovePayrollIntent>(
            onInvoke: (_) {
              if (!_isLoading &&
                  _lastSavedRunId == null &&
                  !_isOverlapping &&
                  _previewData != null &&
                  !isStalePreview) {
                _savePayroll();
              }
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: content,
        ),
      ),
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

  // MED-2: Use ListView.builder for virtualized rendering instead of a Column
  // with a for loop. This prevents building all cards at once for large staff
  // counts, dramatically improving scroll performance and memory usage.
  Widget _buildMobilePayrollReviewList({
    required AppThemeColors colors,
    required NumberFormat numberFormat,
  }) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _previewData!.length,
      itemBuilder: (context, index) {
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: 0.0, end: 1.0),
          // Cap animation delay at 10 items to avoid excessive stagger
          duration: Duration(milliseconds: 300 + (index.clamp(0, 10)) * 60),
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
        );
      },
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
    required bool isStalePreview,
  }) {
    final preview = _previewData;
    final staffCount = preview?.length ?? 0;
    final hasPreview = preview != null;
    final avgNet = staffCount == 0 ? 0.0 : totalNet / staffCount;
    final approvalLabel = _lastSavedRunId != null
        ? 'Approved'
        : isStalePreview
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
              progress: (totalGross <= 0 ? 0.0 : totalNet / totalGross).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Gross Earnings',
              value: '$cur ${numberFormat.format(totalGross)}',
              trend: 'Before deductions',
              icon: Icons.account_balance_wallet_rounded,
              color: colors.info,
              progress: totalGross <= 0 ? 0.0 : 1.0,
            ),
            LargeKpiMetric(
              label: 'Staff Included',
              value: '$staffCount',
              trend: branchLabel,
              icon: Icons.groups_rounded,
              color: colors.info,
              progress: staffCount == 0 ? 0.0 : 1.0,
            ),
            LargeKpiMetric(
              label: 'Average Net',
              value: '$cur ${numberFormat.format(avgNet)}',
              trend: 'Per employee',
              icon: Icons.trending_up_rounded,
              color: colors.primary,
              progress: (totalGross <= 0 ? 0.0 : avgNet / totalGross).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Allowances',
              value: '$cur ${numberFormat.format(totalAllowances)}',
              trend: 'Housing + transport',
              icon: Icons.add_card_rounded,
              color: colors.success,
              progress: (totalGross <= 0 ? 0.0 : totalAllowances / totalGross).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Deductions',
              value: '$cur ${numberFormat.format(totalDeductions)}',
              trend: totalDeductions > 0 ? 'Review' : 'Clear',
              icon: Icons.remove_circle_outline_rounded,
              color: totalDeductions > 0 ? colors.warning : colors.success,
              progress: (totalGross <= 0 ? 0.0 : totalDeductions / totalGross).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Overtime Impact',
              value: '$cur ${numberFormat.format(overtimePay)}',
              trend: '$overtimeMinutes min',
              icon: Icons.more_time_rounded,
              color: colors.success,
              progress: (totalGross <= 0 ? 0.0 : overtimePay / totalGross).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Late / Absence',
              value: '$cur ${numberFormat.format(absenceLateImpact)}',
              trend: '$lateMinutes late min',
              icon: Icons.event_busy_rounded,
              color: absenceLateImpact > 0 ? colors.warning : colors.success,
              progress: (totalGross <= 0 ? 0.0 : absenceLateImpact / totalGross).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Leave Impact',
              value: '$paidLeaveDays / $unpaidLeaveDays',
              trend: 'Paid / unpaid days',
              icon: Icons.beach_access_rounded,
              color: unpaidLeaveDays > 0 ? colors.warning : colors.info,
              progress: ((paidLeaveDays + unpaidLeaveDays) == 0
                  ? 0.0
                  : paidLeaveDays / (paidLeaveDays + unpaidLeaveDays)).clamp(0.0, 1.0),
            ),
            LargeKpiMetric(
              label: 'Warnings',
              value: '$warningCount',
              trend: warningCount == 0 ? 'Clean' : 'Needs setup',
              icon: Icons.warning_amber_rounded,
              color: warningCount == 0 ? colors.success : colors.danger,
              progress: (staffCount == 0 ? 0.0 : 1.0 - (warningCount / staffCount)).clamp(0.0, 1.0),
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
    required bool isStalePreview,
  }) {
    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);
    final horizontalPad = isDesktop ? 24.0 : 16.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPad, 8, horizontalPad, 0),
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

            final statusBadges = Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                PayrollRunStatusBadge(
                  label: branchLabel,
                  color: colors.primary,
                ),
                PayrollRunStatusBadge(
                  label: configReady ? 'Rules ready' : 'Rules loading',
                  color: configReady ? colors.success : colors.warning,
                ),
                PayrollRunStatusBadge(
                  label: _lastSavedRunId != null
                      ? 'Approved'
                      : isStalePreview
                          ? 'Stale'
                          : 'Draft',
                  color: _lastSavedRunId != null
                      ? colors.success
                      : isStalePreview
                          ? colors.warning
                          : colors.info,
                ),
                if (_isPartialMonth)
                  PayrollRunStatusBadge(
                    label: 'Partial month',
                    color: colors.info,
                  ),
                if (warningCount > 0)
                  PayrollRunStatusBadge(
                    label: '$warningCount warnings',
                    color: colors.danger,
                  ),
                if (_dataComputedAt != null)
                  PayrollRunStatusBadge(
                    label:
                        'Computed ${DateFormat('HH:mm').format(_dataComputedAt!)}',
                    color: colors.textMuted,
                  ),
              ],
            );

            final actionButtons = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ElevatedButton(
                  onPressed: _isLoading ? null : _runGeneration,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    elevation: 0,
                  ),
                  child: _isLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          _previewData == null ? 'Run Payroll' : 'Re-compute',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                ),
                if (_previewData != null && !isStalePreview) ...[
                  if (_lastSavedRunId != null && !_isReopenedRun && !_isOverlapping) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _isLoading ? null : _showUnlockPeriodDialog,
                      icon: const Icon(Icons.lock_open_rounded, size: 18),
                      label: const Text('Unlock Period'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.warning,
                        side: BorderSide(color: colors.warning),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 10),
                  ElevatedButton(
                    onPressed: _isLoading ||
                            (_lastSavedRunId != null && !_isReopenedRun) ||
                            _isOverlapping
                        ? null
                        : _savePayroll,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.success,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 16,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      _lastSavedRunId == null
                          ? (_isOverlapping ? 'Blocked (Overlap)' : 'Approve & Lock')
                          : (_isReopenedRun ? 'Approve & Re-Lock' : 'Locked Snapshot'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ],
            );

            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  periodSelector,
                  const SizedBox(height: 14),
                  statusBadges,
                  const SizedBox(height: 12),
                  actionButtons,
                  const SizedBox(height: 12),
                  PayrollReadinessStrip(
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
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    periodSelector,
                    const SizedBox(width: 16),
                    Expanded(child: statusBadges),
                    const SizedBox(width: 16),
                    actionButtons,
                  ],
                ),
                const SizedBox(height: 14),
                PayrollReadinessStrip(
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
    IconData? icon,
    required String title,
    required String message,
  }) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 36),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 16, y: 6),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: colors.textSecondary,
                height: 1.45,
                fontWeight: FontWeight.w500,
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
        (MediaQuery.sizeOf(context).height * 0.65).clamp(480.0, 1600.0);
    final displayedList = _filteredAndSortedPreview;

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
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Text(
                            'Payroll Review',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              _previewSearchQuery.isEmpty
                                  ? '${displayedList.length} staff'
                                  : '${displayedList.length} / ${_previewData!.length} staff',
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 260,
                      height: 38,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (val) {
                          setState(() {
                            _previewSearchQuery = val;
                          });
                        },
                        style: TextStyle(fontSize: 13, color: colors.textPrimary),
                        decoration: InputDecoration(
                          hintText: 'Search staff by name or role...',
                          hintStyle: TextStyle(
                            fontSize: 12,
                            color: colors.textMuted,
                          ),
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: colors.textMuted,
                          ),
                          suffixIcon: _previewSearchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 16),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() {
                                      _previewSearchQuery = '';
                                    });
                                  },
                                )
                              : null,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          filled: true,
                          fillColor: colors.surfaceSubtle,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: colors.border),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: colors.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: colors.primary),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, tableConstraints) {
                    // [BUG-UI-2 FIX] Match the control-panel breakpoint (760 px)
                    // so the table never shows a horizontal scrollbar when the
                    // panel above is already in wide-row mode.
                    final isWide = tableConstraints.maxWidth >= 760;
                    Widget buildTableContent() {
                      return Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 18, vertical: 10),
                            decoration: BoxDecoration(
                              color: colors.surfaceSubtle,
                              border: Border(
                                top: BorderSide(color: colors.border),
                                bottom: BorderSide(color: colors.border),
                              ),
                            ),
                            child: _PayrollReviewHeader(
                              colors: colors,
                              sortColumn: _sortColumn,
                              sortAscending: _sortAscending,
                              onSort: (col) {
                                setState(() {
                                  if (_sortColumn == col) {
                                    _sortAscending = !_sortAscending;
                                  } else {
                                    _sortColumn = col;
                                    _sortAscending = true;
                                  }
                                });
                              },
                            ),
                          ),
                          Expanded(
                            child: displayedList.isEmpty
                                ? Center(
                                    child: Padding(
                                      padding: const EdgeInsets.all(32),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.person_search_rounded,
                                            size: 40,
                                            color: colors.textMuted,
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            'No employees match "$_previewSearchQuery"',
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: colors.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    padding: EdgeInsets.zero,
                                    itemCount: displayedList.length,
                                    separatorBuilder: (_, __) => Divider(
                                      height: 1,
                                      color: colors.border,
                                    ),
                                    itemBuilder: (context, index) {
                                      final summary = displayedList[index];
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
                      );
                    }

                    if (isWide) {
                      return buildTableContent();
                    }

                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: 1000,
                        child: buildTableContent(),
                      ),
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
              PayrollRunStatusBadge(
                icon: Icons.groups_rounded,
                label: '$staffCount Staff',
                color: colors.primary,
              ),
              PayrollRunStatusBadge(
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
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    final meaningful = parts.where((p) => !RegExp(r'^(dr|mr|ms|mrs|engr|prof)\.?$', caseSensitive: false).hasMatch(p)).toList();
    final source = meaningful.isNotEmpty ? meaningful : parts;
    final inits = source.take(2).map((p) => p[0].toUpperCase()).join();
    return inits.isEmpty ? '?' : inits;
  }
}

class _PayrollReviewHeader extends StatelessWidget {
  const _PayrollReviewHeader({
    required this.colors,
    required this.sortColumn,
    required this.sortAscending,
    required this.onSort,
  });

  final AppThemeColors colors;
  final _PayrollSortColumn sortColumn;
  final bool sortAscending;
  final ValueChanged<_PayrollSortColumn> onSort;

  Widget _headerCell({
    required String label,
    required _PayrollSortColumn column,
    required int flex,
  }) {
    final isSorted = sortColumn == column;
    return Expanded(
      flex: flex,
      child: InkWell(
        onTap: () => onSort(column),
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSorted ? colors.primary : colors.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                isSorted
                    ? (sortAscending
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded)
                    : Icons.unfold_more_rounded,
                size: 13,
                color: isSorted
                    ? colors.primary
                    : colors.textMuted.withValues(alpha: 0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _headerCell(label: 'Staff', column: _PayrollSortColumn.name, flex: 4),
        _headerCell(label: 'Attendance', column: _PayrollSortColumn.attendance, flex: 3),
        _headerCell(label: 'Earnings', column: _PayrollSortColumn.earnings, flex: 3),
        _headerCell(label: 'Deductions', column: _PayrollSortColumn.deductions, flex: 3),
        _headerCell(label: 'Leave', column: _PayrollSortColumn.leave, flex: 2),
        _headerCell(label: 'Net Pay', column: _PayrollSortColumn.netPay, flex: 2),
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
    final staffCur = summary.currency.isNotEmpty ? summary.currency : cur;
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
                      if (summary.hasDeductionWarning)
                        Text(
                          '⚠ Deductions > 50%',
                          style: TextStyle(
                            color: colors.warning,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      if (summary.hasMinWageWarning)
                        Text(
                          '⚠ Below ${CurrencyFormatter.format(1000, null, 0)} min',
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
              title: '$staffCur ${numberFormat.format(summary.totalGrossEarnings)}',
              subtitle: earningsDetail.isEmpty ? 'No earnings' : earningsDetail,
              titleColor: colors.success,
            ),
          ),
          Expanded(
            flex: 3,
            child: detailBlock(
              title: summary.totalDeductions > 0
                  ? '-$staffCur ${numberFormat.format(summary.totalDeductions)}'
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
                  '$staffCur ${numberFormat.format(summary.netPay)}',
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
