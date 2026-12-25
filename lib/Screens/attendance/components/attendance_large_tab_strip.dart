import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/large_segmented_tabs.dart';
import '../../../services/staff/attendance_read_model.dart';
import '../../../theme/app_theme_tokens.dart';
import '../helpers/attendance_helpers.dart';

// ─────────────────────────────────────────────────────────────────────────────
// LARGE SCREEN TAB STRIP — mirrors PayrollScreen's _PayrollLargeTabStrip
// ─────────────────────────────────────────────────────────────────────────────

class AttendanceLargeTabStrip extends StatelessWidget {
  const AttendanceLargeTabStrip({
    super.key,
    required this.controller,
    required this.onHelp,
    required this.horizontalPadding,
    required this.pendingStream,
    this.initialPendingSnapshot,
    this.staleStream,
    this.initialStaleSnapshot,
    required this.filterBranchIds,
    this.isSuperAdmin = false,
    required this.primaryColor,
    required this.onViewPending,
  });

  final TabController controller;
  final VoidCallback onHelp;
  final double horizontalPadding;
  final Stream<QuerySnapshot> pendingStream;
  final QuerySnapshot? initialPendingSnapshot;
  final Stream<List<Map<String, dynamic>>>? staleStream;
  final List<Map<String, dynamic>>? initialStaleSnapshot;
  final List<String> filterBranchIds;
  final bool isSuperAdmin;
  final Color primaryColor;
  final VoidCallback onViewPending;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final compact = MediaQuery.sizeOf(context).width < 720;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ── Tab bar row ────────────────────────────────────────────────────
        Padding(
          padding: EdgeInsets.fromLTRB(
              horizontalPadding, 16, horizontalPadding, 12),
          child: Row(
            children: [
              Expanded(
                child: QoreLargeTabControllerBar(
                  controller: controller,
                  labels: const ['Today', 'History', 'Leaves', 'Settings'],
                  icons: const [
                    Icons.today_rounded,
                    Icons.history_rounded,
                    Icons.event_note_rounded,
                    Icons.tune_rounded,
                  ],
                  compact: compact,
                ),
              ),
              const SizedBox(width: 12),
              Tooltip(
                message: 'Attendance guide',
                child: IconButton.filledTonal(
                  onPressed: onHelp,
                  icon: const Icon(Icons.help_outline_rounded),
                  style: IconButton.styleFrom(
                    backgroundColor: colors.primary.withValues(alpha: 0.10),
                    foregroundColor: colors.primary,
                    fixedSize: const Size(48, 48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(color: colors.border),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // ── Pending banner (inline, slim, below tab bar) ───────────────────
        StreamBuilder<QuerySnapshot>(
          stream: pendingStream,
          initialData: initialPendingSnapshot,
          builder: (context, snap) {
            if (snap.hasError || snap.data == null) {
              return const SizedBox.shrink();
            }
            final count = recordsFromAttendanceSnapshot(
              snap.data!,
              filterBranchIds,
              isSuperAdmin: isSuperAdmin,
            ).length;
            if (count == 0) return const SizedBox.shrink();
            return Container(
              margin: EdgeInsets.fromLTRB(
                  horizontalPadding, 0, horizontalPadding, 8),
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFFCD34D).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: const Color(0xFFFCD34D).withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.pending_actions_rounded,
                      color: Color(0xFFD97706), size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$count unscheduled arrival${count > 1 ? 's' : ''} pending manager approval.',
                      style: TextStyle(
                        color: Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFFFCD34D)
                            : const Color(0xFF92400E),
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: onViewPending,
                    style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFFD97706)),
                    child: const Text('Review',
                        style: TextStyle(fontWeight: FontWeight.w900)),
                  ),
                ],
              ),
            );
          },
        ),
        // ── Stale sessions banner (inline, alert, below tab bar) ───────────
        if (staleStream != null)
          StreamBuilder<List<Map<String, dynamic>>>(
            stream: staleStream,
            initialData: initialStaleSnapshot,
            builder: (context, snap) {
              if (snap.hasError) return const SizedBox.shrink();
              final list = (snap.data ?? [])
                  .where((record) => AttendanceRowModel.matchesBranches(
                        record,
                        filterBranchIds,
                        isSuperAdmin: isSuperAdmin,
                      ))
                  .toList();
              if (list.isEmpty) return const SizedBox.shrink();
              return Container(
                margin: EdgeInsets.fromLTRB(
                    horizontalPadding, 0, horizontalPadding, 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFEF4444).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: const Color(0xFFEF4444).withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.warning_amber_rounded,
                        color: Color(0xFFEF4444), size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${list.length} overnight stale session${list.length > 1 ? 's' : ''} detected without clock-out.',
                        style: TextStyle(
                          color: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFFFCA5A5)
                              : const Color(0xFF991B1B),
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: onViewPending,
                      style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFFEF4444)),
                      child: const Text('Review',
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ATTENDANCE HELP ROW — mirrors PayrollScreen's _HelpRow
// ─────────────────────────────────────────────────────────────────────────────

class AttendanceHelpRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String desc;

  const AttendanceHelpRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.desc,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 24),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary)),
              const SizedBox(height: 2),
              Text(desc,
                  style:
                      TextStyle(fontSize: 13, color: colors.textMuted)),
            ],
          ),
        ),
      ],
    );
  }
}
