import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/attendance_read_model.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../helpers/attendance_helpers.dart';

/// Warning banner streaming unclosed attendance sessions from previous days.
class StaleSessionsBanner extends StatelessWidget {
  final Stream<List<Map<String, dynamic>>> staleStream;
  final List<Map<String, dynamic>>? initialStaleSnapshot;
  final List<String> filterBranchIds;
  final bool isSuperAdmin;
  final StaffService staffService;
  final String managerEmail;
  final Color primaryColor;
  final VoidCallback? onRetry;

  const StaleSessionsBanner({
    super.key,
    required this.staleStream,
    this.initialStaleSnapshot,
    required this.filterBranchIds,
    this.isSuperAdmin = false,
    required this.staffService,
    required this.managerEmail,
    required this.primaryColor,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: staleStream,
      initialData: initialStaleSnapshot,
      builder: (context, snap) {
        if (snap.hasError) {
          return Container(
            margin: const EdgeInsets.only(bottom: 24),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFEF4444).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: const Color(0xFFEF4444).withValues(alpha: 0.2),
              ),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Stale session alerts are temporarily unavailable.',
                    style: TextStyle(
                      color: Color(0xFF991B1B),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (onRetry != null)
                  TextButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 16, color: Color(0xFF991B1B)),
                    label: const Text(
                      'Retry',
                      style: TextStyle(color: Color(0xFF991B1B), fontWeight: FontWeight.bold),
                    ),
                  ),
              ],
            ),
          );
        }

        final sessions = (snap.data ?? [])
            .where((record) => AttendanceRowModel.matchesBranches(
                  record,
                  filterBranchIds,
                  isSuperAdmin: isSuperAdmin,
                ))
            .toList();

        if (sessions.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.history_toggle_off_rounded,
                  size: 18,
                  color: Color(0xFFEF4444),
                ),
                const SizedBox(width: 8),
                Text(
                  'STALE OPEN SESSIONS (${sessions.length})',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: Color(0xFFEF4444),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFEF4444).withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFEF4444).withValues(alpha: 0.25),
                ),
              ),
              child: const Row(
                children: [
                  Icon(Icons.info_outline, size: 14, color: Color(0xFFEF4444)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'These employees clocked in on a previous day but never clocked out. '
                      'Force closing will record their clock-out at the current time — use Regularize if you need to adjust the time.',
                      style: TextStyle(
                        fontSize: 11,
                        color: Color(0xFF7F1D1D),
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ...sessions.map(
              (r) => StaleSessionCard(
                record: r,
                staffService: staffService,
                managerEmail: managerEmail,
                allowedBranchIds: filterBranchIds,
              ),
            ),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}

/// Card representing a single stale session with force-close action.
class StaleSessionCard extends StatefulWidget {
  final Map<String, dynamic> record;
  final StaffService staffService;
  final String managerEmail;
  final List<String> allowedBranchIds;

  const StaleSessionCard({
    super.key,
    required this.record,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
  });

  @override
  State<StaleSessionCard> createState() => _StaleSessionCardState();
}

class _StaleSessionCardState extends State<StaleSessionCard> {
  bool _closing = false;

  Future<void> _forceClose() async {
    if (_closing) return;
    final staffName = widget.record['staffName'] ?? 'this staff member';
    final sessionDate = widget.record['date'] ?? 'unknown date';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFEF4444)),
            SizedBox(width: 8),
            Text('Force Close Session'),
          ],
        ),
        content: Text(
          'Are you sure you want to force-close the stale session for $staffName from $sessionDate?\n\n'
          'Clock-out will be recorded at the current time. Use Regularize if you need to set a different clock-out time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('FORCE CLOSE'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    setState(() => _closing = true);
    try {
      final docId = widget.record['_docId'] as String;
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: FirebaseFirestore.instance,
        docId: docId,
        actionLabel: 'force close stale attendance',
        branchIds: widget.allowedBranchIds,
        requireOpenSession: true,
      );
      guard.throwIfBlocked();

      await widget.staffService.clockOut(
        docId,
        notes: 'Force-closed by manager ${widget.managerEmail}'
            ' — session from ${widget.record['date'] ?? 'unknown date'}',
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '✅ Closed stale session for ${widget.record['staffName'] ?? 'Staff'}',
            ),
            backgroundColor: const Color(0xFF22C55E),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _closing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = widget.record['staffName'] as String? ?? 'Unknown';
    final email = widget.record['staffEmail'] as String? ?? '';
    final date = widget.record['date'] as String? ?? '—';
    final clockIn = HrSafety.date(widget.record['clockIn']);
    final clockInStr = clockIn != null ? fmtAttendanceTime(clockIn) : '?';

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 520;
        final iconBox = Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: const Color(0xFFEF4444).withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: const Icon(
            Icons.history_toggle_off_rounded,
            color: Color(0xFFEF4444),
            size: 20,
          ),
        );
        final details = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: theme.textTheme.bodyLarge?.color,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              '$email  •  Session from $date  •  Clocked in at $clockInStr',
              style: TextStyle(fontSize: 11, color: theme.hintColor),
            ),
          ],
        );
        final action = _closing
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : ElevatedButton(
                onPressed: _forceClose,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFEF4444),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  textStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w900),
                  elevation: 0,
                ),
                child: const Text('FORCE CLOSE'),
              );

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.3)),
          ),
          child: isNarrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        iconBox,
                        const SizedBox(width: 12),
                        Expanded(child: details),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: action,
                    ),
                  ],
                )
              : Row(
                  children: [
                    iconBox,
                    const SizedBox(width: 12),
                    Expanded(child: details),
                    const SizedBox(width: 12),
                    action,
                  ],
                ),
        );
      },
    );
  }
}
