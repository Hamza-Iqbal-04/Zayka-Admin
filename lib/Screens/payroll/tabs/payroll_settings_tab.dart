import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/SafeDropdown.dart';
import '../../../theme/app_theme_tokens.dart';
import '../widgets/payroll_chips.dart';

class PayrollSettingsTab extends StatefulWidget {
  const PayrollSettingsTab({super.key});

  @override
  State<PayrollSettingsTab> createState() => _PayrollSettingsTabState();
}

class _PayrollSettingsTabState extends State<PayrollSettingsTab>
    with AutomaticKeepAliveClientMixin {
  final _formKey = GlobalKey<FormState>();

  // Form values
  late int _workingDays;
  late double _otMultiplier;
  late bool _absentDeduction;
  late String _partialShiftType;
  late bool _lateDeduction;
  late double _latePerMinute;
  late bool _lateFractionBased;
  late double _lateMaxFraction;
  late int _maxHours;
  late bool _earlyLeaveDeduction;
  late String _currency;
  late double _minWage;
  late bool _enableMinWage;
  late int _gracePeriod;
  late String _approvalMode;
  late bool _enableOvertime;
  late double _housingAllowance;
  late double _transportAllowance;

  // LMS values
  late int _annualLeaveQuota;
  late int _sickLeaveQuota;
  late List<int> _weekendDays;

  // Form Controllers to avoid stale initialValues on branch switch
  late final TextEditingController _currencyController;
  late final TextEditingController _otMultiplierController;
  late final TextEditingController _housingAllowanceController;
  late final TextEditingController _transportAllowanceController;
  late final TextEditingController _latePerMinuteController;
  late final TextEditingController _minWageController;

  bool _isInit = false;
  bool _isSaving = false;
  bool _isDeleting = false;
  bool _isDirty = false;

  String? _lastLoadedBranchId;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _currencyController = TextEditingController();
    _otMultiplierController = TextEditingController();
    _housingAllowanceController = TextEditingController();
    _transportAllowanceController = TextEditingController();
    _latePerMinuteController = TextEditingController();
    _minWageController = TextEditingController();
  }

  @override
  void dispose() {
    _currencyController.dispose();
    _otMultiplierController.dispose();
    _housingAllowanceController.dispose();
    _transportAllowanceController.dispose();
    _latePerMinuteController.dispose();
    _minWageController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final branchFilter = Provider.of<BranchFilterService>(context, listen: true);
    final currentBranchId = branchFilter.selectedBranchId;

    final configService = Provider.of<PayrollConfigService>(context, listen: true);

    if (configService.isLoaded) {
      if (!_isInit || _lastLoadedBranchId != currentBranchId) {
        _initFromConfig(configService, currentBranchId);
      }
    }
  }

  void _initFromConfig(PayrollConfigService configService, String? branchId) {
    final data = configService.getConfigForBranch(branchId);
    _workingDays = data.workingDaysPerMonth;
    _otMultiplier = data.overtimeMultiplier;
    _absentDeduction = data.absentDeductionEnabled;
    _partialShiftType = data.partialShiftDeductionType;
    _lateDeduction = data.lateDeductionEnabled;
    _latePerMinute = data.lateDeductionPerMinute;
    _lateFractionBased = data.lateDeductionFractionBased;
    _lateMaxFraction = data.lateDeductionMaxFraction;
    _maxHours = data.maxHoursPerDay;
    _earlyLeaveDeduction = data.earlyLeaveDeductionEnabled;
    _currency = data.currency;
    _minWage = data.minimumWageFloor;
    _enableMinWage = data.enableMinimumWage;
    _gracePeriod = data.payrollGracePeriodMinutes;
    _approvalMode = data.payrollApprovalMode;

    _enableOvertime = data.enableOvertime;
    _housingAllowance = data.housingAllowance;
    _transportAllowance = data.transportAllowance;

    _annualLeaveQuota = data.annualLeaveQuota;
    _sickLeaveQuota = data.sickLeaveQuota;
    _weekendDays = List<int>.from(data.weekendDays);

    _currencyController.text = _currency;
    _otMultiplierController.text = _otMultiplier.toString();
    _housingAllowanceController.text = _housingAllowance.toString();
    _transportAllowanceController.text = _transportAllowance.toString();
    _latePerMinuteController.text = _latePerMinute.toString();
    _minWageController.text = _minWage.toString();

    _lastLoadedBranchId = branchId;
    _isInit = true;
    _isDirty = false;
  }

  void _discardChanges() {
    final branchFilter = context.read<BranchFilterService>();
    final configService = context.read<PayrollConfigService>();
    setState(() {
      _initFromConfig(configService, branchFilter.selectedBranchId);
      _isDirty = false;
    });
  }

  Future<void> _save() async {
    if (!_isInit) return;
    if (!_formKey.currentState!.validate()) return;
    _formKey.currentState!.save();
    final branchId = context.read<BranchFilterService>().selectedBranchId;
    final configService = context.read<PayrollConfigService>();
    if (_weekendDays.isEmpty || _weekendDays.length >= 7) {
      showAppErrorDialog(
        context,
        Exception('Select between 1 and 6 weekend days.'),
      );
      return;
    }
    setState(() => _isSaving = true);
    try {
      await HrSafety.requirePayrollEnabled(
        FirebaseFirestore.instance,
        action: 'save payroll settings',
      );

      final now = TimeUtils.nowQatar();
      Query<Map<String, dynamic>> activeRunsRef = FirebaseFirestore.instance
          .collection('payroll_runs')
          .where('year', isEqualTo: now.year)
          .where('month', isEqualTo: now.month);
      if (branchId != null && branchId.isNotEmpty) {
        activeRunsRef = activeRunsRef.where('branchIds', arrayContains: branchId);
      }
      final activeRunsQuery = await activeRunsRef.limit(10).get();
      final hasActiveRun = activeRunsQuery.docs.any((doc) {
        final st = (doc.data()['status'] ?? '').toString().trim().toLowerCase();
        return !const {'cancelled', 'voided', 'deleted'}.contains(st);
      });
      if (hasActiveRun && mounted) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.orange),
                SizedBox(width: 8),
                Text('Active Payroll Run Exists'),
              ],
            ),
            content: const Text(
              'A payroll run already exists for the current month. Changing payroll settings now will not automatically alter already approved runs, but may cause fingerprint discrepancies if you regenerate. Do you want to proceed?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Proceed')),
            ],
          ),
        );
        if (proceed != true) {
          setState(() => _isSaving = false);
          return;
        }
      }
      await configService.updateConfig(
        branchId: branchId,
        workingDaysPerMonth: _workingDays,
        overtimeMultiplier: _otMultiplier,
        absentDeductionEnabled: _absentDeduction,
        partialShiftDeductionType: _partialShiftType,
        lateDeductionEnabled: _lateDeduction,
        lateDeductionPerMinute: _latePerMinute,
        lateDeductionFractionBased: _lateFractionBased,
        lateDeductionMaxFraction: _lateMaxFraction,
        maxHoursPerDay: _maxHours,
        earlyLeaveDeductionEnabled: _earlyLeaveDeduction,
        currency: _currency,
        minimumWageFloor: _minWage,
        enableMinimumWage: _enableMinWage,
        payrollGracePeriodMinutes: _gracePeriod,
        payrollApprovalMode: _approvalMode,
        enableOvertime: _enableOvertime,
        housingAllowance: _housingAllowance,
        transportAllowance: _transportAllowance,
        annualLeaveQuota: _annualLeaveQuota,
        sickLeaveQuota: _sickLeaveQuota,
        weekendDays: _weekendDays,
      );
      if (mounted) {
        setState(() => _isDirty = false);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Payroll settings saved',
                style: TextStyle(fontWeight: FontWeight.bold)),
            backgroundColor: Color(0xFF22C55E)));
      }
    } catch (e) {
      debugPrint('Payroll settings save failed: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(_friendlyPayrollSettingsError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _removeOverride() async {
    final branchId = context.read<BranchFilterService>().selectedBranchId;
    if (branchId == null) return;
    final configService = context.read<PayrollConfigService>();
    setState(() => _isDeleting = true);
    try {
      await HrSafety.requirePayrollEnabled(
        FirebaseFirestore.instance,
        action: 'remove payroll settings overrides',
      );
      await configService.removeBranchOverride(branchId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Branch override removed. Reverted to default.'),
            backgroundColor: Colors.blue));
      }
    } catch (e) {
      debugPrint('Payroll settings override removal failed: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(_friendlyPayrollSettingsError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  String _friendlyPayrollSettingsError(Object error) {
    final raw = error.toString().replaceAll('Exception: ', '').trim();
    final normalized = raw.toLowerCase();
    if (normalized.contains('payroll') &&
        normalized.contains('attendance') &&
        normalized.contains('enabled')) {
      return 'Payroll settings require Payroll and Attendance to be enabled for this tier.';
    }
    if (normalized.contains('feature configuration')) {
      return 'Feature configuration could not be verified. Please refresh and try again.';
    }
    if (normalized.contains('permission-denied')) {
      return 'Permission denied. Please contact an administrator.';
    }
    if (normalized.contains('network') ||
        normalized.contains('timeout') ||
        normalized.contains('unavailable')) {
      return 'Network issue while saving payroll settings. Please retry.';
    }
    return 'Payroll settings could not be saved. Please check the values and try again.';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final colors = context.appColors;
    final primaryColor = colors.primary;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    final horizontalPadding = isCompact ? 16.0 : 32.0;

    if (!_isInit) return const Center(child: CircularProgressIndicator());

    final branchFilter = context.watch<BranchFilterService>();
    final isGlobal = branchFilter.selectedBranchId == null;
    final branchLabel = isGlobal
        ? 'All Branches (Global Default)'
        : branchFilter.getBranchName(branchFilter.selectedBranchId!);

    final configService = context.watch<PayrollConfigService>();
    final hasOverride = !isGlobal &&
        configService.hasBranchOverride(branchFilter.selectedBranchId!);
    final currentData =
        configService.getConfigForBranch(branchFilter.selectedBranchId);
    final updatedAt = currentData.updatedAt;

    return Form(
      key: _formKey,
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                  horizontalPadding, 0, horizontalPadding, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Info card & Branch Context
                  Container(
                    padding: const EdgeInsets.all(20),
                    margin: const EdgeInsets.only(bottom: 28, top: 16),
                    decoration: BoxDecoration(
                      color: primaryColor.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: primaryColor.withValues(alpha: 0.2)),
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final compactCard = constraints.maxWidth < 620;
                        final branchInfo = Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                                isGlobal
                                    ? Icons.public
                                    : Icons.store_mall_directory,
                                color: primaryColor,
                                size: 28),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Editing rules for: $branchLabel',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 16,
                                          color: theme
                                              .textTheme.bodyLarge?.color)),
                                  const SizedBox(height: 4),
                                  Text(
                                      isGlobal
                                          ? 'These settings will be applied to all branches that do not have their own specific overrides.'
                                          : hasOverride
                                              ? 'This branch currently has a custom configuration. These rules override the global defaults.'
                                              : 'This branch is currently using the global default rules. Saving will create a specific override.',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: theme.hintColor,
                                          fontWeight: hasOverride
                                              ? FontWeight.bold
                                              : FontWeight.normal)),
                                ],
                              ),
                            ),
                          ],
                        );
                        final savedAt = updatedAt == null
                            ? const SizedBox.shrink()
                            : Column(
                                crossAxisAlignment: compactCard
                                    ? CrossAxisAlignment.start
                                    : CrossAxisAlignment.end,
                                children: [
                                  Text('LAST SAVED',
                                      style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: theme.hintColor)),
                                  Text(
                                      DateFormat('MMM dd, HH:mm')
                                          .format(updatedAt),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: theme
                                              .textTheme.bodyMedium?.color)),
                                ],
                              );

                        if (compactCard) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              branchInfo,
                              if (updatedAt != null) ...[
                                const SizedBox(height: 14),
                                savedAt,
                              ],
                            ],
                          );
                        }

                        return Row(
                          children: [
                            Expanded(child: branchInfo),
                            if (updatedAt != null) ...[
                              const SizedBox(width: 16),
                              savedAt,
                            ],
                          ],
                        );
                      },
                    ),
                  ),

                  _buildRulesHealthCard(
                    currentData: currentData,
                    isGlobal: isGlobal,
                    hasOverride: hasOverride,
                    primaryColor: primaryColor,
                  ),
                  if (configService.loadError != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.danger.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.danger.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        'Unable to sync live payroll rules (showing defaults/last cached values). Check permissions or connection.',
                        style: TextStyle(fontSize: 12, color: colors.danger, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  _buildSettingsGrid(
                    theme: theme,
                    primaryColor: primaryColor,
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
          _PayrollSettingsActionBar(
            isGlobal: isGlobal,
            hasOverride: hasOverride,
            isSaving: _isSaving,
            isDeleting: _isDeleting,
            isDirty: _isDirty,
            primaryColor: primaryColor,
            onSave: _save,
            onDiscard: _discardChanges,
            onRemoveOverride: _removeOverride,
          ),
        ],
      ),
    );
  }

  Widget _buildRulesHealthCard({
    required PayrollConfigData currentData,
    required bool isGlobal,
    required bool hasOverride,
    required Color primaryColor,
  }) {
    final colors = context.appColors;
    final validation = PayrollConfigValidationResult.validate(currentData);
    final statusColor = validation.isValid ? colors.success : colors.danger;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 14, y: 6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  validation.isValid
                      ? Icons.verified_rounded
                      : Icons.warning_amber_rounded,
                  color: statusColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      validation.isValid
                          ? 'Rules health looks ready'
                          : 'Rules need attention',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      validation.isValid
                          ? 'These settings can be used for payroll computation.'
                          : validation.message,
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PayrollRulesHealthPill(
                icon: Icons.payments_rounded,
                label: 'Currency',
                value: currentData.currency,
                color: primaryColor,
              ),
              PayrollRulesHealthPill(
                icon: Icons.calendar_month_rounded,
                label: 'Working days',
                value: '${currentData.workingDaysPerMonth}',
                color: colors.info,
              ),
              PayrollRulesHealthPill(
                icon: Icons.more_time_rounded,
                label: 'Overtime',
                value: currentData.enableOvertime
                    ? '${currentData.overtimeMultiplier}x'
                    : 'Off',
                color: currentData.enableOvertime
                    ? colors.success
                    : colors.textMuted,
              ),
              PayrollRulesHealthPill(
                icon: Icons.timer_off_rounded,
                label: 'Late deductions',
                value: currentData.lateDeductionEnabled ? 'On' : 'Off',
                color: currentData.lateDeductionEnabled
                    ? colors.warning
                    : colors.textMuted,
              ),
              PayrollRulesHealthPill(
                icon: Icons.beach_access_rounded,
                label: 'Leave quota',
                value:
                    '${currentData.annualLeaveQuota}/${currentData.sickLeaveQuota}',
                color: colors.info,
              ),
              PayrollRulesHealthPill(
                icon: isGlobal
                    ? Icons.public_rounded
                    : Icons.store_mall_directory_rounded,
                label: 'Scope',
                value: isGlobal
                    ? 'Default'
                    : (hasOverride ? 'Branch override' : 'Uses default'),
                color: isGlobal || hasOverride ? primaryColor : colors.warning,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsGrid({
    required ThemeData theme,
    required Color primaryColor,
  }) {
    final branchFilter = context.watch<BranchFilterService>();
    final configService = context.watch<PayrollConfigService>();
    final cards = <Widget>[
      _buildGeneralSettingsCard(primaryColor),
      _buildComputationRulesCard(primaryColor),
      _buildAllowancesTaxesCard(primaryColor),
      _buildDeductionsCard(primaryColor),
      _buildPayProtectionCard(primaryColor),
      _buildLeaveRulesCard(theme, primaryColor),
      _buildConfigHistoryCard(branchFilter.selectedBranchId, configService),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth =
            constraints.maxWidth.isFinite && constraints.maxWidth > 0
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
        final int columns;
        if (maxWidth >= 1400) {
          columns = 3;
        } else if (maxWidth >= 980) {
          columns = 2;
        } else {
          columns = 1;
        }
        final spacing = columns > 1 ? 18.0 : 16.0;
        final cardWidth = (maxWidth - (spacing * (columns - 1))) / columns;

        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final card in cards)
              SizedBox(
                width: cardWidth,
                child: card,
              ),
          ],
        );
      },
    );
  }

  Widget _buildGeneralSettingsCard(Color primaryColor) {
    return _SettingsCard(
      title: 'General Settings',
      icon: Icons.settings,
      primaryColor: primaryColor,
      children: [
        TextFormField(
          controller: _currencyController,
          decoration: const InputDecoration(
            labelText: 'Currency Symbol (e.g., QAR, USD)',
            border: OutlineInputBorder(),
          ),
          validator: (v) =>
              (v == null || v.trim().isEmpty) ? 'Required' : null,
          onChanged: (v) {
            _currency = v.trim();
            if (!_isDirty) setState(() => _isDirty = true);
          },
          onSaved: (v) => _currency = (v ?? '').trim(),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          value: SafeDropdown.value(
            _approvalMode,
            SafeDropdown.uniqueItems(
              const <DropdownMenuItem<String>>[
                DropdownMenuItem(
                  value: 'auto',
                  child: Text('Auto (Save immediately)'),
                ),
                DropdownMenuItem(
                  value: 'manual',
                  child: Text('Manual (Requires Review)'),
                ),
              ],
            ),
            fallback: 'auto',
          ),
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Approval Mode',
            border: OutlineInputBorder(),
          ),
          items: SafeDropdown.uniqueItems(
            const <DropdownMenuItem<String>>[
              DropdownMenuItem(
                value: 'auto',
                child: Text('Auto (Save immediately)'),
              ),
              DropdownMenuItem(
                value: 'manual',
                child: Text('Manual (Requires Review)'),
              ),
            ],
          ),
          onChanged: (v) {
            setState(() {
              _approvalMode = v!;
              _isDirty = true;
            });
          },
        ),
      ],
    );
  }

  Widget _buildComputationRulesCard(Color primaryColor) {
    return _SettingsCard(
      title: 'Computation Rules',
      icon: Icons.calculate,
      primaryColor: primaryColor,
      children: [
        _SliderRow(
          label: 'Working Days / Month',
          value: _workingDays,
          min: 1,
          max: 31,
          unit: 'days',
          icon: Icons.calendar_month,
          color: const Color(0xFF3B82F6),
          hint: 'Standard working days per month to calculate daily rate.',
          onChanged: (v) => setState(() {
            _workingDays = v;
            _isDirty = true;
          }),
        ),
        const SizedBox(height: 24),
        _ToggleRow(
          title: 'Enable Overtime Multiplier',
          subtitle:
              'Apply a multiplier for hours worked beyond the standard shift.',
          icon: Icons.more_time,
          color: const Color(0xFF8B5CF6),
          value: _enableOvertime,
          onChanged: (v) => setState(() {
            _enableOvertime = v;
            _isDirty = true;
          }),
        ),
        if (_enableOvertime)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: TextFormField(
              controller: _otMultiplierController,
              decoration: const InputDecoration(
                labelText: 'Overtime Multiplier (e.g., 1.5)',
                border: OutlineInputBorder(),
              ),
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              validator: (v) {
                final val = double.tryParse(v ?? '');
                if (val == null || !val.isFinite || val < 1 || val > 10) {
                  return 'Must be between 1.0 and 10.0';
                }
                return null;
              },
              onChanged: (v) {
                final parsed = double.tryParse(v);
                if (parsed != null && parsed.isFinite) _otMultiplier = parsed;
                if (!_isDirty) setState(() => _isDirty = true);
              },
              onSaved: (v) => _otMultiplier = double.tryParse(v ?? '') ?? _otMultiplier,
            ),
          ),
        const SizedBox(height: 24),
        _SliderRow(
          label: 'Max Hours Per Day',
          value: _maxHours,
          min: 1,
          max: 24,
          unit: 'hrs',
          icon: Icons.timer,
          color: const Color(0xFFEF4444),
          hint:
              'Flags shift as suspicious if exceeded. Prevents extreme overtime generation.',
          onChanged: (v) => setState(() {
            _maxHours = v;
            _isDirty = true;
          }),
        ),
      ],
    );
  }

  Widget _buildAllowancesTaxesCard(Color primaryColor) {
    return _SettingsCard(
      title: 'Allowances & Taxes',
      icon: Icons.account_balance_wallet,
      primaryColor: primaryColor,
      children: [
        TextFormField(
          controller: _housingAllowanceController,
          decoration: InputDecoration(
            labelText: 'Fixed Housing Allowance ($_currency)',
            border: const OutlineInputBorder(),
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final val = double.tryParse(v ?? '');
            if (val == null || !val.isFinite || val < 0 || val > 1000000) {
              return 'Enter a valid amount (0 - 1,000,000)';
            }
            return null;
          },
          onChanged: (v) {
            final parsed = double.tryParse(v);
            if (parsed != null && parsed.isFinite) _housingAllowance = parsed;
            if (!_isDirty) setState(() => _isDirty = true);
          },
          onSaved: (v) => _housingAllowance = double.tryParse(v ?? '') ?? _housingAllowance,
        ),
        const SizedBox(height: 16),
        TextFormField(
          controller: _transportAllowanceController,
          decoration: InputDecoration(
            labelText: 'Fixed Transport Allowance ($_currency)',
            border: const OutlineInputBorder(),
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final val = double.tryParse(v ?? '');
            if (val == null || !val.isFinite || val < 0 || val > 1000000) {
              return 'Enter a valid amount (0 - 1,000,000)';
            }
            return null;
          },
          onChanged: (v) {
            final parsed = double.tryParse(v);
            if (parsed != null && parsed.isFinite) _transportAllowance = parsed;
            if (!_isDirty) setState(() => _isDirty = true);
          },
          onSaved: (v) => _transportAllowance = double.tryParse(v ?? '') ?? _transportAllowance,
        ),
      ],
    );
  }

  Widget _buildDeductionsCard(Color primaryColor) {
    return _SettingsCard(
      title: 'Deductions & Penalties',
      icon: Icons.money_off,
      primaryColor: primaryColor,
      children: [
        _ToggleRow(
          title: 'Absent Deduction',
          subtitle: 'Deduct one daily rate for each full absent day.',
          icon: Icons.person_off_rounded,
          color: const Color(0xFFEF4444),
          value: _absentDeduction,
          onChanged: (v) => setState(() {
            _absentDeduction = v;
            _isDirty = true;
          }),
        ),
        const SizedBox(height: 24),
        _ToggleRow(
          title: 'Late Deduction',
          subtitle: 'Apply penalties for clocking in late.',
          icon: Icons.timer_off,
          color: const Color(0xFFF97316),
          value: _lateDeduction,
          onChanged: (v) => setState(() {
            _lateDeduction = v;
            _isDirty = true;
          }),
        ),
        if (_lateDeduction) ...[
          const SizedBox(height: 16),
          _SliderRow(
            label: 'Payroll Grace Period',
            value: _gracePeriod,
            min: 0,
            max: 60,
            unit: 'min',
            icon: Icons.shield,
            color: const Color(0xFF22C55E),
            hint: 'Late minutes below this threshold are completely forgiven.',
            onChanged: (v) => setState(() {
              _gracePeriod = v;
              _isDirty = true;
            }),
          ),
          const SizedBox(height: 24),
          _ToggleRow(
            title: 'Fraction-Based Late Deduction',
            subtitle:
                'Deduct proportion of daily rate instead of a fixed rate per minute.',
            icon: Icons.pie_chart,
            color: const Color(0xFF3B82F6),
            value: _lateFractionBased,
            onChanged: (v) => setState(() {
              _lateFractionBased = v;
              _isDirty = true;
            }),
          ),
          if (!_lateFractionBased)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: TextFormField(
                controller: _latePerMinuteController,
                decoration: InputDecoration(
                  labelText: 'Deduction per minute ($_currency)',
                  border: const OutlineInputBorder(),
                ),
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                validator: (v) {
                  final val = double.tryParse(v ?? '');
                  if (val == null || !val.isFinite || val < 0 || val > 10000) {
                    return 'Enter a valid amount (0 - 10,000)';
                  }
                  return null;
                },
                onChanged: (v) {
                  final parsed = double.tryParse(v);
                  if (parsed != null && parsed.isFinite) _latePerMinute = parsed;
                  if (!_isDirty) setState(() => _isDirty = true);
                },
                onSaved: (v) => _latePerMinute = double.tryParse(v ?? '') ?? _latePerMinute,
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: _SliderRow(
                label: 'Max Daily Late Deduction Cap',
                value: (_lateMaxFraction * 100).round().clamp(10, 100),
                min: 10,
                max: 100,
                unit: '%',
                icon: Icons.percent_rounded,
                color: const Color(0xFF3B82F6),
                hint:
                    'Max percentage of daily salary that can be deducted for lateness on a single day.',
                onChanged: (v) => setState(() {
                  _lateMaxFraction = v / 100.0;
                  _isDirty = true;
                }),
              ),
            ),
        ],
        const SizedBox(height: 24),
        _ToggleRow(
          title: 'Early Leave Deduction',
          subtitle: 'Apply penalties for clocking out early.',
          icon: Icons.logout_rounded,
          color: const Color(0xFFF59E0B),
          value: _earlyLeaveDeduction,
          onChanged: (v) => setState(() {
            _earlyLeaveDeduction = v;
            _isDirty = true;
          }),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: DropdownButtonFormField<String>(
            value: SafeDropdown.value(
              _partialShiftType,
              SafeDropdown.uniqueItems(
                const <DropdownMenuItem<String>>[
                  DropdownMenuItem(
                    value: 'half_day',
                    child: Text('Half Day (Deduct 0.5 daily rate)'),
                  ),
                  DropdownMenuItem(
                    value: 'fractional',
                    child: Text('Fractional (Proportional to missed minutes)'),
                  ),
                ],
              ),
              fallback: 'half_day',
            ),
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Partial Shift Deduction Mode',
              border: OutlineInputBorder(),
            ),
            items: SafeDropdown.uniqueItems(
              const <DropdownMenuItem<String>>[
                DropdownMenuItem(
                  value: 'half_day',
                  child: Text('Half Day (Deduct 0.5 daily rate)'),
                ),
                DropdownMenuItem(
                  value: 'fractional',
                  child: Text('Fractional (Proportional to missed minutes)'),
                ),
              ],
            ),
            onChanged: (v) {
              setState(() {
                _partialShiftType = v!;
                _isDirty = true;
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPayProtectionCard(Color primaryColor) {
    return _SettingsCard(
      title: 'Pay Protection',
      icon: Icons.security,
      primaryColor: primaryColor,
      children: [
        _ToggleRow(
          title: 'Minimum Wage Floor',
          subtitle:
              'Prevent net pay from dropping below a specific amount regardless of deductions.',
          icon: Icons.health_and_safety,
          color: const Color(0xFF10B981),
          value: _enableMinWage,
          onChanged: (v) => setState(() {
            _enableMinWage = v;
            _isDirty = true;
          }),
        ),
        if (_enableMinWage)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: TextFormField(
              controller: _minWageController,
              decoration: InputDecoration(
                labelText: 'Minimum Net Pay ($_currency)',
                border: const OutlineInputBorder(),
              ),
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              validator: (v) {
                final val = double.tryParse(v ?? '');
                if (val == null || !val.isFinite || val < 0 || val > 1000000) {
                  return 'Enter a valid amount (0 - 1,000,000)';
                }
                return null;
              },
              onChanged: (v) {
                final parsed = double.tryParse(v);
                if (parsed != null && parsed.isFinite) _minWage = parsed;
                if (!_isDirty) setState(() => _isDirty = true);
              },
              onSaved: (v) => _minWage = double.tryParse(v ?? '') ?? _minWage,
            ),
          ),
      ],
    );
  }

  Widget _buildLeaveRulesCard(ThemeData theme, Color primaryColor) {
    return _SettingsCard(
      title: 'Leave Management Rules',
      icon: Icons.beach_access,
      primaryColor: primaryColor,
      children: [
        _SliderRow(
          label: 'Annual Leave Quota',
          value: _annualLeaveQuota,
          min: 0,
          max: 60,
          unit: 'days',
          icon: Icons.flight_takeoff,
          color: const Color(0xFF3B82F6),
          hint: 'Maximum paid annual leave days allowed per year.',
          onChanged: (v) => setState(() {
            _annualLeaveQuota = v;
            _isDirty = true;
          }),
        ),
        const SizedBox(height: 24),
        _SliderRow(
          label: 'Sick Leave Quota',
          value: _sickLeaveQuota,
          min: 0,
          max: 30,
          unit: 'days',
          icon: Icons.medical_services,
          color: const Color(0xFFEF4444),
          hint: 'Maximum paid sick leave days allowed per year.',
          onChanged: (v) => setState(() {
            _sickLeaveQuota = v;
            _isDirty = true;
          }),
        ),
        const SizedBox(height: 24),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Weekend Configuration',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildWeekendChip('Monday', DateTime.monday, theme),
                _buildWeekendChip('Tuesday', DateTime.tuesday, theme),
                _buildWeekendChip('Wednesday', DateTime.wednesday, theme),
                _buildWeekendChip('Thursday', DateTime.thursday, theme),
                _buildWeekendChip('Friday', DateTime.friday, theme),
                _buildWeekendChip('Saturday', DateTime.saturday, theme),
                _buildWeekendChip('Sunday', DateTime.sunday, theme),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Selected days will not be deducted from leave balances.',
              style: TextStyle(
                fontSize: 11,
                color: theme.hintColor,
                height: 1.3,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildConfigHistoryCard(
      String? branchId, PayrollConfigService configService) {
    final colors = context.appColors;
    return StreamBuilder<QuerySnapshot>(
      stream:
          configService.getConfigHistoryStream(branchId: branchId, limit: 5),
      builder: (context, snapshot) {
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return _SettingsCard(
            title: 'Audit History',
            icon: Icons.history_rounded,
            primaryColor: colors.primary,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0),
                child: Text(
                  'No recent configuration changes recorded.',
                  style: TextStyle(color: colors.textMuted, fontSize: 13),
                ),
              ),
            ],
          );
        }

        final docs = snapshot.data!.docs;
        return _SettingsCard(
          title: 'Recent Audit History',
          icon: Icons.history_rounded,
          primaryColor: colors.primary,
          children: [
            for (final doc in docs) ...[
              () {
                final data = doc.data() as Map<String, dynamic>;
                final changedBy = data['changed_by']?.toString() ?? 'Admin';
                final changedFields = (data['changed_fields'] as List<dynamic>?)
                        ?.map((f) => f.toString())
                        .toList() ??
                    [];
                final timestamp = data['created_at'] as Timestamp?;
                final dateStr = timestamp != null
                    ? DateFormat('MMM dd, HH:mm').format(timestamp.toDate())
                    : 'Just now';
                final scope = data['scope']?.toString() == 'branch'
                    ? 'Branch'
                    : 'Global';

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.person_rounded,
                                  size: 14, color: colors.primary),
                              const SizedBox(width: 4),
                              Text(
                                changedBy,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              scope,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: colors.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Updated: ${changedFields.isEmpty ? "Settings updated" : changedFields.join(", ")}',
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.textMuted,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        dateStr,
                        style: TextStyle(
                          fontSize: 10,
                          color: colors.textMuted.withValues(alpha: 0.8),
                        ),
                      ),
                    ],
                  ),
                );
              }(),
            ],
          ],
        );
      },
    );
  }

  Widget _buildWeekendChip(String label, int dayId, ThemeData theme) {
    final colors = context.appColors;
    final isSelected = _weekendDays.contains(dayId);
    return FilterChip(
      label: Text(label,
          style: TextStyle(
              fontSize: 12,
              color: isSelected ? Colors.white : null,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
      selected: isSelected,
      onSelected: (selected) {
        setState(() {
          if (selected) {
            if (!_weekendDays.contains(dayId)) _weekendDays.add(dayId);
          } else {
            _weekendDays.remove(dayId);
          }
          _isDirty = true;
        });
      },
      selectedColor: colors.primary,
      checkmarkColor: colors.onPrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: BorderSide(color: isSelected ? colors.primary : colors.border),
    );
  }
}

class _PayrollSettingsActionBar extends StatelessWidget {
  const _PayrollSettingsActionBar({
    required this.isGlobal,
    required this.hasOverride,
    required this.isSaving,
    required this.isDeleting,
    required this.isDirty,
    required this.primaryColor,
    required this.onSave,
    required this.onDiscard,
    required this.onRemoveOverride,
  });

  final bool isGlobal;
  final bool hasOverride;
  final bool isSaving;
  final bool isDeleting;
  final bool isDirty;
  final Color primaryColor;
  final VoidCallback onSave;
  final VoidCallback onDiscard;
  final VoidCallback onRemoveOverride;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
        boxShadow: colors.panelShadow(blur: 14, y: -4),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 680;
          final copy = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isGlobal
                        ? 'Global payroll rules'
                        : 'Branch payroll override',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  if (isDirty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: colors.warning.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.circle, size: 8, color: colors.warning),
                          const SizedBox(width: 4),
                          Text(
                            'Unsaved Changes',
                            style: TextStyle(
                              color: colors.warning,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Text(
                isGlobal
                    ? 'Changes apply to every branch without a custom override.'
                    : 'Changes apply only to the selected branch.',
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          );
          final saveButton = ElevatedButton(
            onPressed: isSaving || isDeleting ? null : onSave,
            style: ElevatedButton.styleFrom(
              backgroundColor: primaryColor,
              foregroundColor: colors.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 17),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              elevation: 0,
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
              ),
            ),
            child: isSaving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(
                    isGlobal ? 'Save Global Rules' : 'Save Branch Rules',
                    textAlign: TextAlign.center,
                  ),
          );
          final discardButton = OutlinedButton(
            onPressed: isSaving || isDeleting ? null : onDiscard,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 17),
              side: BorderSide(color: colors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: Text(
              'Discard',
              style: TextStyle(
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          );
          final revertButton = OutlinedButton(
            onPressed: isSaving || isDeleting ? null : onRemoveOverride,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 17),
              side: BorderSide(color: colors.danger.withValues(alpha: 0.6)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: isDeleting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    'Revert to Default',
                    style: TextStyle(
                      color: colors.danger,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          );

          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                copy,
                const SizedBox(height: 12),
                if (isDirty) ...[
                  discardButton,
                  const SizedBox(height: 8),
                ],
                saveButton,
                if (!isGlobal && hasOverride) ...[
                  const SizedBox(height: 10),
                  revertButton,
                ],
              ],
            );
          }

          return Row(
            children: [
              Expanded(child: copy),
              if (isDirty) ...[
                discardButton,
                const SizedBox(width: 12),
              ],
              if (!isGlobal && hasOverride) ...[
                revertButton,
                const SizedBox(width: 12),
              ],
              saveButton,
            ],
          );
        },
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color primaryColor;
  final List<Widget> children;

  const _SettingsCard({
    required this.title,
    required this.icon,
    required this.primaryColor,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isCompact = MediaQuery.sizeOf(context).width < 720;
    return Container(
      padding: EdgeInsets.all(isCompact ? 16 : 24),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 18, y: 8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: colors.textSecondary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 18),
          ...children,
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData? icon;
  final Color color;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _ToggleRow({
    required this.title,
    required this.subtitle,
    this.icon,
    required this.color,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 420;
        final copy = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 12,
                color: colors.textMuted,
                height: 1.4,
              ),
            ),
          ],
        );
        final switchControl = Switch(
          value: value,
          onChanged: onChanged,
          activeThumbColor: Colors.white,
          activeTrackColor: color,
        );

        if (compact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              copy,
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerLeft, child: switchControl),
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: copy),
            const SizedBox(width: 16),
            switchControl,
          ],
        );
      },
    );
  }
}

class _SliderRow extends StatelessWidget {
  final String label;
  final int value, min, max;
  final String unit, hint;
  final IconData? icon;
  final Color color;
  final ValueChanged<int> onChanged;

  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.unit,
    this.icon,
    required this.color,
    required this.hint,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 460;
            final labelWidget = Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: colors.textPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            );
            final valueBadge = Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color.withValues(alpha: 0.3)),
              ),
              child: Text('$value $unit',
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.w900, fontSize: 14)),
            );

            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  labelWidget,
                  const SizedBox(height: 8),
                  valueBadge,
                ],
              );
            }

            return Row(
              children: [
                Expanded(child: labelWidget),
                const SizedBox(width: 12),
                valueBadge,
              ],
            );
          },
        ),
        Slider(
          value: value.toDouble(),
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min > 0 ? max - min : null,
          activeColor: color,
          inactiveColor: color.withValues(alpha: 0.15),
          onChanged: (v) => onChanged(v.round()),
        ),
        Text(hint,
            style:
                TextStyle(fontSize: 11, color: colors.textMuted, height: 1.3)),
      ],
    );
  }
}
