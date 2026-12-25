import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
import '../../../Widgets/qore_shimmer.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/attendance_config_service.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/payroll_config_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// CONFIG / SETTINGS TAB
// ─────────────────────────────────────────────────────────────────────────────

class ConfigTab extends StatefulWidget {
  final Color primaryColor;
  final double horizontalPadding;

  const ConfigTab({
    super.key,
    required this.primaryColor,
    this.horizontalPadding = 32.0,
  });

  @override
  State<ConfigTab> createState() => _ConfigTabState();
}

class _ConfigTabState extends State<ConfigTab>
    with AutomaticKeepAliveClientMixin {
  int _grace = 10;
  int _earlyArrival = 15;
  int _overtimeTrigger = 10;
  int _autoAbsent = 30;
  int _veryLate = 60;
  bool _allowUnscheduled = true;
  bool _loading = true;
  bool _saving = false;

  late AttendanceConfigService _configService;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _configService = context.read<AttendanceConfigService>();
    if (_configService.isLoaded) {
      _loadFromService();
    } else {
      _loading = true;
      _configService.addListener(_onConfigUpdated);
    }
  }

  void _onConfigUpdated() {
    if (_configService.isLoaded && mounted) {
      _configService.removeListener(_onConfigUpdated);
      _loadFromService();
    }
  }

  @override
  void dispose() {
    _configService.removeListener(_onConfigUpdated);
    super.dispose();
  }

  void _loadFromService() {
    final c = _configService;
    setState(() {
      _grace = c.gracePeriodMinutes;
      _earlyArrival = c.earlyArrivalMinutes;
      _overtimeTrigger = c.overtimeTriggerMinutes;
      _autoAbsent = c.autoAbsentAfterMinutes <= 0 ? 30 : c.autoAbsentAfterMinutes;
      _veryLate = c.veryLateThresholdMinutes;
      _allowUnscheduled = c.allowUnscheduled;
      _loading = false;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final validation = AttendanceActionGuard.validateConfig(
      gracePeriodMinutes: _grace,
      earlyArrivalMinutes: _earlyArrival,
      overtimeTriggerMinutes: _overtimeTrigger,
      autoAbsentAfterMinutes: _autoAbsent,
      veryLateThresholdMinutes: _veryLate,
      maxHoursPerDay: _configService.maxHoursPerDay,
    );
    if (!validation.allowed) {
      await showAttendanceErrorDialog(context, validation);
      return;
    }

    setState(() => _saving = true);
    try {
      await HrSafety.requireAttendanceEnabled(
        FirebaseFirestore.instance,
        action: 'save attendance settings',
      );
      await _configService.updateConfig(
        gracePeriodMinutes: _grace,
        earlyArrivalMinutes: _earlyArrival,
        overtimeTriggerMinutes: _overtimeTrigger,
        autoAbsentAfterMinutes: _autoAbsent,
        veryLateThresholdMinutes: _veryLate,
        allowUnscheduled: _allowUnscheduled,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Attendance config saved'),
            backgroundColor: Color(0xFF22C55E)));
      }
    } catch (e) {
      debugPrint('Attendance config save failed: $e');
      if (mounted) {
        await showAttendanceErrorDialog(
          context,
          Exception(AttendanceActionGuard.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final primaryColor = widget.primaryColor;

    if (_loading) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: widget.horizontalPadding),
        child: const QoreShimmer(
          child: Column(
            children: [
              QoreSkeletonBox(height: 96, radius: 16),
              SizedBox(height: 16),
              QoreSkeletonBox(height: 180, radius: 16),
            ],
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(widget.horizontalPadding, 0, widget.horizontalPadding, 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Info card
          RulesHealthCard(
            primaryColor: primaryColor,
            grace: _grace,
            earlyArrival: _earlyArrival,
            overtimeTrigger: _overtimeTrigger,
            autoAbsent: _autoAbsent,
            veryLate: _veryLate,
            maxHoursPerDay: _configService.maxHoursPerDay,
            allowUnscheduled: _allowUnscheduled,
            isLoaded: _configService.isLoaded,
          ),

          // Settings
          SettingsCard(
            title: 'Clock-In Rules',
            icon: Icons.login_rounded,
            primaryColor: primaryColor,
            children: [
              SliderRow(
                label: 'Grace Period',
                value: _grace,
                min: 0,
                max: 240,
                unit: 'min',
                icon: Icons.timer,
                color: const Color(0xFF22C55E),
                hint:
                    'Clock-ins within this window after shift start are marked PRESENT.',
                onChanged: (v) => setState(() => _grace = v),
              ),
              const SizedBox(height: 20),
              SliderRow(
                label: 'Early Arrival Window',
                value: _earlyArrival,
                min: 0,
                max: 240,
                unit: 'min',
                icon: Icons.access_time,
                color: const Color(0xFF3B82F6),
                hint:
                    'Clock-ins this many minutes BEFORE shift start are flagged EARLY.',
                onChanged: (v) => setState(() => _earlyArrival = v),
              ),
              const SizedBox(height: 20),
              SliderRow(
                label: 'Very Late Threshold',
                value: _veryLate,
                min: 15,
                max: 240,
                unit: 'min',
                icon: Icons.warning_rounded,
                color: const Color(0xFFEF4444),
                hint:
                    'Clock-ins more than this many minutes late are marked VERY LATE.',
                onChanged: (v) => setState(() => _veryLate = v),
              ),
            ],
          ),

          // Real-time cross-validation warning: when grace >= veryLate
          if (_grace >= _veryLate)
            Container(
              margin: const EdgeInsets.only(top: 16),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFEF4444).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: const Color(0xFFEF4444).withValues(alpha: 0.3)),
              ),
              child: Row(children: [
                const Icon(Icons.warning_rounded,
                    color: Color(0xFFEF4444), size: 18),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Conflict: Grace Period is ≥ Very Late Threshold. '
                    'The "Late" status band has zero width — any clock-in '
                    'after the grace window will immediately be marked Very Late. '
                    'Reduce grace period or increase the very late threshold.',
                    style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFFDC2626),
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ]),
            ),

          // Payroll Config Cross-reference
          Consumer<PayrollConfigService>(
            builder: (context, payrollConfig, _) {
              if (!payrollConfig.isLoaded) return const SizedBox.shrink();
              final configData = payrollConfig.getConfigForBranch(null);
              return Container(
                margin: const EdgeInsets.only(top: 28),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.2)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.info_outline,
                            color: Colors.amber, size: 24),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Payroll Integration Reference',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyLarge
                                          ?.color)),
                              const SizedBox(height: 4),
                              Text(
                                  'These settings are managed in Payroll Settings (Global Default).',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context).hintColor)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _readOnlyKpi(
                            context,
                            'Late Deduction',
                            configData.lateDeductionEnabled
                                ? 'Enabled'
                                : 'Disabled'),
                        _readOnlyKpi(context, 'Grace Period',
                            '${configData.payrollGracePeriodMinutes} min'),
                        _readOnlyKpi(
                            context,
                            'Early Leave',
                            configData.earlyLeaveDeductionEnabled
                                ? 'Enabled'
                                : 'Disabled'),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),

          const SizedBox(height: 20),

          SettingsCard(
            title: 'Clock-Out Rules',
            icon: Icons.logout_rounded,
            primaryColor: primaryColor,
            children: [
              SliderRow(
                label: 'Overtime Buffer',
                value: _overtimeTrigger,
                min: 0,
                max: 60,
                unit: 'min',
                icon: Icons.more_time,
                color: const Color(0xFF8B5CF6),
                hint:
                    'Clock-outs more than this many minutes after shift end trigger OVERTIME.',
                onChanged: (v) => setState(() => _overtimeTrigger = v),
              ),
            ],
          ),

          const SizedBox(height: 20),

          SettingsCard(
            title: 'Absence & Unscheduled',
            icon: Icons.person_off_rounded,
            primaryColor: primaryColor,
            children: [
              SliderRow(
                label: 'Auto-Absent After',
                value: _autoAbsent,
                min: 5,
                max: 240,
                unit: 'min',
                icon: Icons.person_off_rounded,
                color: const Color(0xFFEF4444),
                hint:
                    'If no clock-in after this many minutes past shift start, employee is auto-marked ABSENT.',
                onChanged: (v) => setState(() => _autoAbsent = v),
              ),
              if (_grace >= _autoAbsent) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF4444).withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.3)),
                  ),
                  child: const Row(children: [
                    Icon(Icons.warning_rounded,
                        color: Color(0xFFEF4444), size: 16),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Conflict: Grace Period is ≥ Auto-Absent Window. '
                        'Employees would be marked absent before grace ends. '
                        'Increase auto-absent or reduce grace.',
                        style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFFDC2626),
                            fontWeight: FontWeight.w600),
                      ),
                    ),
                  ]),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          const Icon(Icons.help_rounded,
                              size: 18, color: Color(0xFFFCD34D)),
                          const SizedBox(width: 8),
                          Text('Allow Unscheduled Clock-Ins',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                  color: theme.textTheme.bodyLarge?.color)),
                        ]),
                        const SizedBox(height: 4),
                        Text(
                            'When enabled, employees without an assigned shift can clock in (pending manager approval).',
                            style: TextStyle(
                                fontSize: 12,
                                color: theme.hintColor,
                                height: 1.4)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Switch(
                    value: _allowUnscheduled,
                    onChanged: (v) => setState(() => _allowUnscheduled = v),
                    activeColor: primaryColor,
                  ),
                ],
              ),
            ],
          ),

          const SizedBox(height: 32),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _saving ? null : _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: primaryColor,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 18),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                elevation: 0,
                textStyle:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w900),
              ),
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('SAVE CONFIGURATION'),
            ),
          ),
        ],
      ),
    );
  }
}

class RulesHealthCard extends StatelessWidget {
  final Color primaryColor;
  final int grace;
  final int earlyArrival;
  final int overtimeTrigger;
  final int autoAbsent;
  final int veryLate;
  final int maxHoursPerDay;
  final bool allowUnscheduled;
  final bool isLoaded;

  const RulesHealthCard({
    super.key,
    required this.primaryColor,
    required this.grace,
    required this.earlyArrival,
    required this.overtimeTrigger,
    required this.autoAbsent,
    required this.veryLate,
    required this.maxHoursPerDay,
    required this.allowUnscheduled,
    required this.isLoaded,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final validation = AttendanceActionGuard.validateConfig(
      gracePeriodMinutes: grace,
      earlyArrivalMinutes: earlyArrival,
      overtimeTriggerMinutes: overtimeTrigger,
      autoAbsentAfterMinutes: autoAbsent,
      veryLateThresholdMinutes: veryLate,
      maxHoursPerDay: maxHoursPerDay,
    );
    final healthy = isLoaded && validation.allowed;
    final color = healthy ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);

    Widget metric(String label, String value, IconData icon) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.16)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: theme.hintColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.textTheme.bodyLarge?.color,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ]),
      );
    }

    return Container(
      padding: const EdgeInsets.all(20),
      margin: const EdgeInsets.only(bottom: 28),
      decoration: BoxDecoration(
        color: primaryColor.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: primaryColor.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  healthy ? Icons.verified_rounded : Icons.info_outline,
                  color: color,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      healthy
                          ? 'Attendance rules ready'
                          : 'Attendance rules need attention',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 15,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      healthy
                          ? 'Rules are loaded and safe for clock-in, approvals, exports, and payroll review.'
                          : validation.message.isNotEmpty
                              ? validation.message
                              : 'Attendance rules are still loading. Please wait or refresh before saving.',
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.hintColor,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              metric('Grace', '$grace min', Icons.timer_rounded),
              metric('Early', '$earlyArrival min', Icons.login_rounded),
              metric('Very late', '$veryLate min', Icons.warning_rounded),
              metric(
                  'Auto absent', '$autoAbsent min', Icons.person_off_rounded),
              metric('Overtime', '$overtimeTrigger min', Icons.more_time),
              metric('Max shift', '${maxHoursPerDay}h', Icons.lock_clock),
              metric(
                'Unscheduled',
                allowUnscheduled ? 'Allowed' : 'Blocked',
                Icons.help_rounded,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class SettingsCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color primaryColor;
  final List<Widget> children;

  const SettingsCard({
    super.key,
    required this.title,
    required this.icon,
    required this.primaryColor,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: primaryColor),
              const SizedBox(width: 10),
              Text(title.toUpperCase(),
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5,
                      color:
                          theme.textTheme.bodySmall?.color?.withValues(alpha: 0.6))),
            ],
          ),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    );
  }
}

Widget _readOnlyKpi(BuildContext context, String title, String value) {
  return Column(
    children: [
      Text(title,
          style: TextStyle(fontSize: 10, color: Theme.of(context).hintColor)),
      const SizedBox(height: 4),
      Text(value,
          style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).textTheme.bodyLarge?.color)),
    ],
  );
}

class SliderRow extends StatelessWidget {
  final String label;
  final int value, min, max;
  final String unit, hint;
  final IconData icon;
  final Color color;
  final ValueChanged<int> onChanged;

  const SliderRow({
    super.key,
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
    final theme = Theme.of(context);
    final effectiveMin = math.min(min, value);
    final effectiveMax = math.max(max, math.max(effectiveMin + 1, value));
    final clampedValue = value.clamp(effectiveMin, effectiveMax).toDouble();
    final divisions =
        effectiveMax > effectiveMin ? (effectiveMax - effectiveMin) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: theme.textTheme.bodyLarge?.color)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color.withValues(alpha: 0.3)),
              ),
              child: Text('$value $unit',
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.w900, fontSize: 14)),
            ),
          ],
        ),
        Slider(
          value: clampedValue,
          min: effectiveMin.toDouble(),
          max: effectiveMax.toDouble(),
          divisions: divisions,
          activeColor: color,
          inactiveColor: color.withValues(alpha: 0.15),
          onChanged: (v) => onChanged(v.round()),
        ),
        Text(hint,
            style:
                TextStyle(fontSize: 11, color: theme.hintColor, height: 1.3)),
      ],
    );
  }
}
