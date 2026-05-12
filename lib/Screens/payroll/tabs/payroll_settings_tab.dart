import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/SafeDropdown.dart';
import '../../../theme/app_theme_tokens.dart';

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

  bool _isInit = false;
  bool _isSaving = false;
  bool _isDeleting = false;

  String? _lastLoadedBranchId;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final branchFilter = context.watch<BranchFilterService>();
    final currentBranchId = branchFilter.selectedBranchId;

    final configService = context.watch<PayrollConfigService>();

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

    _lastLoadedBranchId = branchId;
    _isInit = true;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    _formKey.currentState!.save();
    setState(() => _isSaving = true);
    try {
      final branchId = context.read<BranchFilterService>().selectedBranchId;
      await context.read<PayrollConfigService>().updateConfig(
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
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Payroll settings saved',
                style: TextStyle(fontWeight: FontWeight.bold)),
            backgroundColor: Color(0xFF22C55E)));
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Failed to save: $e'));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _removeOverride() async {
    final branchId = context.read<BranchFilterService>().selectedBranchId;
    if (branchId == null) return;
    setState(() => _isDeleting = true);
    try {
      await context.read<PayrollConfigService>().removeBranchOverride(branchId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Branch override removed. Reverted to default.'),
            backgroundColor: Colors.blue));
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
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

    final branchFilter = context.read<BranchFilterService>();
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

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 0, horizontalPadding, 48),
      child: Form(
        key: _formKey,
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
                border: Border.all(color: primaryColor.withValues(alpha: 0.2)),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compactCard = constraints.maxWidth < 620;
                  final branchInfo = Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(isGlobal ? Icons.public : Icons.store_mall_directory,
                          color: primaryColor, size: 28),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Editing rules for: $branchLabel',
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 16,
                                    color: theme.textTheme.bodyLarge?.color)),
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
                            Text(DateFormat('MMM dd, HH:mm').format(updatedAt),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: theme.textTheme.bodyMedium?.color)),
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

            // Section 1: General & Currency
            _SettingsCard(
              title: 'General Settings',
              icon: Icons.settings,
              primaryColor: primaryColor,
              children: [
                TextFormField(
                  initialValue: _currency,
                  decoration: const InputDecoration(
                      labelText: 'Currency Symbol (e.g., QAR, USD)',
                      border: OutlineInputBorder()),
                  validator: (v) => v!.isEmpty ? 'Required' : null,
                  onChanged: (v) => _currency = v,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  value: SafeDropdown.value(
                    _approvalMode,
                    SafeDropdown.uniqueItems(
                      const <DropdownMenuItem<String>>[
                        DropdownMenuItem(
                            value: 'auto',
                            child: Text('Auto (Save immediately)')),
                        DropdownMenuItem(
                            value: 'manual',
                            child: Text('Manual (Requires Review)')),
                      ],
                    ),
                    fallback: 'auto',
                  ),
                  isExpanded: true,
                  decoration: const InputDecoration(
                      labelText: 'Approval Mode', border: OutlineInputBorder()),
                  items: SafeDropdown.uniqueItems(
                    const <DropdownMenuItem<String>>[
                      DropdownMenuItem(
                          value: 'auto',
                          child: Text('Auto (Save immediately)')),
                      DropdownMenuItem(
                          value: 'manual',
                          child: Text('Manual (Requires Review)')),
                    ],
                  ),
                  onChanged: (v) => setState(() => _approvalMode = v!),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Section 2: Computation Rules
            _SettingsCard(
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
                  hint:
                      'Standard working days per month to calculate daily rate.',
                  onChanged: (v) => setState(() => _workingDays = v),
                ),
                const SizedBox(height: 24),
                _ToggleRow(
                  title: 'Enable Overtime Multiplier',
                  subtitle:
                      'Apply a multiplier for hours worked beyond the standard shift.',
                  icon: Icons.more_time,
                  color: const Color(0xFF8B5CF6),
                  value: _enableOvertime,
                  onChanged: (v) => setState(() => _enableOvertime = v),
                ),
                if (_enableOvertime)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: TextFormField(
                      initialValue: _otMultiplier.toString(),
                      decoration: const InputDecoration(
                          labelText: 'Overtime Multiplier (e.g., 1.5)',
                          border: OutlineInputBorder()),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      validator: (v) {
                        final val = double.tryParse(v ?? '');
                        if (val == null || val < 1) return 'Must be >= 1.0';
                        return null;
                      },
                      onChanged: (v) =>
                          _otMultiplier = double.tryParse(v) ?? 1.5,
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
                  onChanged: (v) => setState(() => _maxHours = v),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Section 2.5: Allowances & Taxes
            _SettingsCard(
              title: 'Allowances & Taxes',
              icon: Icons.account_balance_wallet,
              primaryColor: primaryColor,
              children: [
                TextFormField(
                  initialValue: _housingAllowance.toString(),
                  decoration: InputDecoration(
                      labelText: 'Fixed Housing Allowance ($_currency)',
                      border: const OutlineInputBorder()),
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (v) => _housingAllowance = double.tryParse(v) ?? 0,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  initialValue: _transportAllowance.toString(),
                  decoration: InputDecoration(
                      labelText: 'Fixed Transport Allowance ($_currency)',
                      border: const OutlineInputBorder()),
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (v) =>
                      _transportAllowance = double.tryParse(v) ?? 0,
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Section 3: Deductions
            _SettingsCard(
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
                  onChanged: (v) => setState(() => _absentDeduction = v),
                ),
                const SizedBox(height: 24),
                _ToggleRow(
                  title: 'Late Deduction',
                  subtitle: 'Apply penalties for clocking in late.',
                  icon: Icons.timer_off,
                  color: const Color(0xFFF97316),
                  value: _lateDeduction,
                  onChanged: (v) => setState(() => _lateDeduction = v),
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
                    hint:
                        'Late minutes below this threshold are completely forgiven.',
                    onChanged: (v) => setState(() => _gracePeriod = v),
                  ),
                  const SizedBox(height: 24),
                  _ToggleRow(
                    title: 'Fraction-Based Late Deduction',
                    subtitle:
                        'Deduct proportion of daily rate instead of a fixed rate per minute.',
                    icon: Icons.pie_chart,
                    color: const Color(0xFF3B82F6),
                    value: _lateFractionBased,
                    onChanged: (v) => setState(() => _lateFractionBased = v),
                  ),
                  if (!_lateFractionBased)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: TextFormField(
                        initialValue: _latePerMinute.toString(),
                        decoration: InputDecoration(
                            labelText: 'Deduction per minute ($_currency)',
                            border: const OutlineInputBorder()),
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        onChanged: (v) =>
                            _latePerMinute = double.tryParse(v) ?? 0,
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
                  onChanged: (v) => setState(() => _earlyLeaveDeduction = v),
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
                              child: Text('Half Day (Deduct 0.5 daily rate)')),
                          DropdownMenuItem(
                              value: 'fractional',
                              child: Text(
                                  'Fractional (Proportional to missed minutes)')),
                        ],
                      ),
                      fallback: 'half_day',
                    ),
                    isExpanded: true,
                    decoration: const InputDecoration(
                        labelText: 'Partial Shift Deduction Mode',
                        border: OutlineInputBorder()),
                    items: SafeDropdown.uniqueItems(
                      const <DropdownMenuItem<String>>[
                        DropdownMenuItem(
                            value: 'half_day',
                            child: Text('Half Day (Deduct 0.5 daily rate)')),
                        DropdownMenuItem(
                            value: 'fractional',
                            child: Text(
                                'Fractional (Proportional to missed minutes)')),
                      ],
                    ),
                    onChanged: (v) => setState(() => _partialShiftType = v!),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Section 4: Pay Protection
            _SettingsCard(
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
                  onChanged: (v) => setState(() => _enableMinWage = v),
                ),
                if (_enableMinWage)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: TextFormField(
                      initialValue: _minWage.toString(),
                      decoration: InputDecoration(
                          labelText: 'Minimum Net Pay ($_currency)',
                          border: const OutlineInputBorder()),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      validator: (v) => double.tryParse(v ?? '') == null
                          ? 'Invalid amount'
                          : null,
                      onChanged: (v) => _minWage = double.tryParse(v) ?? 0,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),

            // Section 5: Leave Management Rules
            _SettingsCard(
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
                  onChanged: (v) => setState(() => _annualLeaveQuota = v),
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
                  onChanged: (v) => setState(() => _sickLeaveQuota = v),
                ),
                const SizedBox(height: 24),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.weekend,
                            size: 16, color: Color(0xFF8B5CF6)),
                        const SizedBox(width: 8),
                        Text('Weekend Configuration',
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: theme.textTheme.bodyLarge?.color)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildWeekendChip('Friday', DateTime.friday, theme),
                        _buildWeekendChip('Saturday', DateTime.saturday, theme),
                        _buildWeekendChip('Sunday', DateTime.sunday, theme),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                        'Selected days will not be deducted from leave balances.',
                        style: TextStyle(
                            fontSize: 11, color: theme.hintColor, height: 1.3)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 32),

            // Save Buttons
            LayoutBuilder(
              builder: (context, constraints) {
                final compactButtons = constraints.maxWidth < 620;
                final saveButton = ElevatedButton(
                  onPressed: _isSaving || _isDeleting ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: primaryColor,
                    foregroundColor: colors.onPrimary,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                    textStyle: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w900),
                  ),
                  child: _isSaving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : Text(
                          'SAVE FOR ${isGlobal ? 'ALL BRANCHES' : 'THIS BRANCH'}',
                          textAlign: TextAlign.center,
                        ),
                );
                final revertButton = OutlinedButton.icon(
                  onPressed: _isSaving || _isDeleting ? null : _removeOverride,
                  icon: _isDeleting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(Icons.delete_outline, color: colors.danger),
                  label: Text('Revert to Default',
                      style: TextStyle(color: colors.danger)),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        vertical: 18, horizontal: 24),
                    side: BorderSide(color: colors.danger),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                );

                if (compactButtons) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      saveButton,
                      if (!isGlobal && hasOverride) ...[
                        const SizedBox(height: 12),
                        revertButton,
                      ],
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: saveButton),
                    if (!isGlobal && hasOverride) ...[
                      const SizedBox(width: 16),
                      revertButton,
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ),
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
        });
      },
      selectedColor: colors.primary,
      checkmarkColor: colors.onPrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: BorderSide(color: isSelected ? colors.primary : colors.border),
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
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: primaryColor),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title.toUpperCase(),
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0,
                        color: colors.textMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _ToggleRow({
    required this.title,
    required this.subtitle,
    required this.icon,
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
            Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: colors.textPrimary)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(subtitle,
                style: TextStyle(
                    fontSize: 12, color: colors.textMuted, height: 1.4)),
          ],
        );
        final switchControl = Switch(
          value: value,
          onChanged: onChanged,
          activeColor: color,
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
  final IconData icon;
  final Color color;
  final ValueChanged<int> onChanged;

  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.unit,
    required this.icon,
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
            final labelRow = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(label,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: colors.textPrimary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
              ],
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
                  labelRow,
                  const SizedBox(height: 8),
                  valueBadge,
                ],
              );
            }

            return Row(
              children: [
                Expanded(child: labelRow),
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
