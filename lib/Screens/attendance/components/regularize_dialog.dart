import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
import '../../../Widgets/SafeDropdown.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../helpers/attendance_helpers.dart';

/// Modal dialog allowing managers to regularize attendance records with
/// overnight shift awareness, reason tracking, and payroll audit safeguards.
class RegularizeDialog extends StatefulWidget {
  final String docId;
  final Map<String, dynamic> record;
  final StaffService staffService;
  final String managerEmail;
  final List<String> allowedBranchIds;

  const RegularizeDialog({
    super.key,
    required this.docId,
    required this.record,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
  });

  static void show(
    BuildContext context,
    String docId,
    Map<String, dynamic> record,
    StaffService svc,
    String managerEmail,
    List<String> allowedBranchIds,
  ) {
    showDialog(
      context: context,
      builder: (_) => RegularizeDialog(
        docId: docId,
        record: record,
        staffService: svc,
        managerEmail: managerEmail,
        allowedBranchIds: allowedBranchIds,
      ),
    );
  }

  @override
  State<RegularizeDialog> createState() => _RegularizeDialogState();
}

class _RegularizeDialogState extends State<RegularizeDialog> {
  final _reasonController = TextEditingController();
  final _noteController = TextEditingController();
  String? _newStatus;
  TimeOfDay? _newClockIn;
  TimeOfDay? _newClockOut;
  TimeOfDay? _newScheduledStart;
  TimeOfDay? _newScheduledEnd;
  bool _clockOutNextDay = false;
  bool _saving = false;

  static const _validStatuses = [
    'present',
    'early',
    'late',
    'very_late',
    'absent',
    'early_leave',
    'overtime',
    'partial_shift',
    'regularized',
  ];

  @override
  void initState() {
    super.initState();
    _newStatus = widget.record['status'] as String? ?? 'regularized';
    _noteController.text = widget.record['note'] as String? ?? '';
    final ci = HrSafety.date(widget.record['clockIn']);
    final co = HrSafety.date(widget.record['clockOut']);
    if (ci != null) _newClockIn = TimeOfDay.fromDateTime(ci);
    if (co != null) _newClockOut = TimeOfDay.fromDateTime(co);

    final sStr = widget.record['scheduledStart'] as String?;
    if (sStr != null && sStr.isNotEmpty) {
      _newScheduledStart = timeOfDayFromClockString(sStr);
    }
    final eStr = widget.record['scheduledEnd'] as String?;
    if (eStr != null && eStr.isNotEmpty) {
      _newScheduledEnd = timeOfDayFromClockString(eStr);
    }

    if (ci != null && co != null) {
      final ciDate = DateTime(ci.year, ci.month, ci.day);
      final coDate = DateTime(co.year, co.month, co.day);
      if (coDate.isAfter(ciDate)) {
        _clockOutNextDay = true;
      }
    }
  }

  @override
  void dispose() {
    _reasonController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_reasonController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reason is required for regularization'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() => _saving = true);

    final now = TimeUtils.nowQatar();
    final baseCi = HrSafety.date(widget.record['clockIn']);
    final baseCo = HrSafety.date(widget.record['clockOut']);
    final baseDate = baseCi ?? now;

    DateTime? newCi;
    DateTime? newCo;
    if (_newClockIn != null) {
      newCi = DateTime(
        baseDate.year,
        baseDate.month,
        baseDate.day,
        _newClockIn!.hour,
        _newClockIn!.minute,
      );
    }
    if (_newClockOut != null) {
      final coBase = baseCo ?? newCi ?? now;
      if (_clockOutNextDay) {
        final nextDay = DateTime(coBase.year, coBase.month, coBase.day)
            .add(const Duration(days: 1));
        newCo = DateTime(
          nextDay.year,
          nextDay.month,
          nextDay.day,
          _newClockOut!.hour,
          _newClockOut!.minute,
        );
      } else {
        newCo = DateTime(
          coBase.year,
          coBase.month,
          coBase.day,
          _newClockOut!.hour,
          _newClockOut!.minute,
        );
      }
    }

    if (newCi != null && newCo != null && newCo.isBefore(newCi)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Clock-Out time cannot be before Clock-In time'),
          backgroundColor: Colors.red,
        ),
      );
      setState(() => _saving = false);
      return;
    }

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: FirebaseFirestore.instance,
        docId: widget.docId,
        actionLabel: 'regularize attendance',
        branchIds: widget.allowedBranchIds,
      );
      guard.throwIfBlocked();

      await widget.staffService.regularizeRecord(
        docId: widget.docId,
        managerId: widget.managerEmail,
        reason: _reasonController.text.trim(),
        newClockIn: newCi,
        newClockOut: newCo,
        newStatus: _newStatus,
        newScheduledStart: _newScheduledStart != null
            ? '${_newScheduledStart!.hour.toString().padLeft(2, '0')}:${_newScheduledStart!.minute.toString().padLeft(2, '0')}'
            : null,
        newScheduledEnd: _newScheduledEnd != null
            ? '${_newScheduledEnd!.hour.toString().padLeft(2, '0')}:${_newScheduledEnd!.minute.toString().padLeft(2, '0')}'
            : null,
        newNote: _noteController.text.trim().isNotEmpty
            ? _noteController.text.trim()
            : null,
        clockOutNextDay: _clockOutNextDay,
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Record regularized'),
            backgroundColor: Color(0xFF14B8A6),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ci = HrSafety.date(widget.record['clockIn']);
    final co = HrSafety.date(widget.record['clockOut']);
    final statusItems = SafeDropdown.uniqueItems(
      _validStatuses.map(
        (s) => DropdownMenuItem<String>(
          value: s,
          child: Text(
            attendanceStatusLabel[s] ?? s.toUpperCase(),
            style: TextStyle(
              color: attendanceStatusColor[s],
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          const Icon(Icons.edit_note, color: Color(0xFF14B8A6)),
          const SizedBox(width: 8),
          Text(
            'Regularize — ${widget.record['staffName'] ?? 'Staff'}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _label('Status'),
              DropdownButtonFormField<String>(
                value: SafeDropdown.value(
                  _newStatus,
                  statusItems,
                  fallback: 'regularized',
                ),
                decoration: const InputDecoration(isDense: true),
                items: statusItems,
                onChanged: (v) => setState(() => _newStatus = v),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label('Clock In'),
                        InkWell(
                          onTap: () async {
                            final t = await showTimePicker(
                              context: context,
                              initialTime: _newClockIn ??
                                  (ci != null
                                      ? TimeOfDay.fromDateTime(ci)
                                      : TimeOfDay.now()),
                            );
                            if (t != null) {
                              setState(() => _newClockIn = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: theme.dividerColor),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.login_rounded,
                                  size: 16,
                                  color: Color(0xFF22C55E),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _newClockIn?.format(context) ??
                                      (ci != null ? fmtAttendanceTime(ci) : 'Not set'),
                                  style: TextStyle(
                                    color: theme.textTheme.bodyLarge?.color,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label('Clock Out'),
                        InkWell(
                          onTap: () async {
                            final t = await showTimePicker(
                              context: context,
                              initialTime: _newClockOut ??
                                  (co != null
                                      ? TimeOfDay.fromDateTime(co)
                                      : TimeOfDay.now()),
                            );
                            if (t != null) {
                              setState(() => _newClockOut = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: theme.dividerColor),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.logout_rounded,
                                  size: 16,
                                  color: Color(0xFFEF4444),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _newClockOut?.format(context) ??
                                      (co != null ? fmtAttendanceTime(co) : 'Not set'),
                                  style: TextStyle(
                                    color: theme.textTheme.bodyLarge?.color,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(
                  'Clock-out is on the next day (overnight shift)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: theme.textTheme.bodyMedium?.color,
                  ),
                ),
                value: _clockOutNextDay,
                onChanged: (v) => setState(() => _clockOutNextDay = v ?? false),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label('Scheduled Start'),
                        InkWell(
                          onTap: () async {
                            final t = await showTimePicker(
                              context: context,
                              initialTime: _newScheduledStart ??
                                  const TimeOfDay(hour: 9, minute: 0),
                            );
                            if (t != null) {
                              setState(() => _newScheduledStart = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: theme.dividerColor),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.schedule, size: 16, color: Colors.blue),
                                const SizedBox(width: 8),
                                Text(
                                  _newScheduledStart?.format(context) ?? 'Not set',
                                  style: TextStyle(
                                    color: theme.textTheme.bodyLarge?.color,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _label('Scheduled End'),
                        InkWell(
                          onTap: () async {
                            final t = await showTimePicker(
                              context: context,
                              initialTime: _newScheduledEnd ??
                                  const TimeOfDay(hour: 17, minute: 0),
                            );
                            if (t != null) setState(() => _newScheduledEnd = t);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: theme.dividerColor),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.schedule, size: 16, color: Colors.blue),
                                const SizedBox(width: 8),
                                Text(
                                  _newScheduledEnd?.format(context) ?? 'Not set',
                                  style: TextStyle(
                                    color: theme.textTheme.bodyLarge?.color,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _label('Reason *'),
              TextField(
                controller: _reasonController,
                decoration: const InputDecoration(
                  hintText: 'System downtime, approved leave…',
                  isDense: true,
                ),
                maxLines: 2,
              ),
              const SizedBox(height: 16),
              _label('Manager Note (optional)'),
              TextField(
                controller: _noteController,
                decoration: const InputDecoration(isDense: true),
                maxLines: 2,
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF14B8A6).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFF14B8A6).withValues(alpha: 0.2),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.info_outline, size: 14, color: Color(0xFF14B8A6)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'All changes are logged in an immutable audit trail for payroll compliance.',
                        style: TextStyle(fontSize: 11, color: Color(0xFF0F766E)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF14B8A6),
            foregroundColor: Colors.white,
          ),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('SAVE CHANGES'),
        ),
      ],
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
            color: Colors.grey,
          ),
        ),
      );
}
