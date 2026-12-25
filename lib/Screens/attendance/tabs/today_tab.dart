import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/attendance_read_model.dart';
import '../../../services/staff/attendance_status.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../components/attendance_state_view.dart';
import '../components/attendance_table.dart';
import '../components/stale_sessions_banner.dart';
import '../helpers/attendance_helpers.dart';
import '../../../Widgets/large_kpi_card.dart';

/// Top alert banner showing count of pending unscheduled arrivals for today.
class PendingBanner extends StatelessWidget {
  final Stream<QuerySnapshot> pendingStream;
  final QuerySnapshot? initialPendingSnapshot;
  final List<String> filterBranchIds;
  final bool isSuperAdmin;
  final Color primaryColor;
  final VoidCallback onViewPending;
  final double horizontalPadding;

  const PendingBanner({
    super.key,
    required this.pendingStream,
    this.initialPendingSnapshot,
    required this.filterBranchIds,
    this.isSuperAdmin = false,
    required this.primaryColor,
    required this.onViewPending,
    this.horizontalPadding = 32.0,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: pendingStream,
      initialData: initialPendingSnapshot,
      builder: (context, snap) {
        if (snap.hasError) return const SizedBox.shrink();
        if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
          return Container(
            margin: EdgeInsets.fromLTRB(horizontalPadding, 0, horizontalPadding, 16),
            height: 56,
            decoration: BoxDecoration(
              color: primaryColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
          );
        }
        final count = snap.data == null
            ? 0
            : recordsFromAttendanceSnapshot(
                snap.data!,
                filterBranchIds,
                isSuperAdmin: isSuperAdmin,
              ).length;
        if (count == 0) return const SizedBox.shrink();
        return Container(
          margin: EdgeInsets.fromLTRB(horizontalPadding, 0, horizontalPadding, 16),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFFCD34D).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFFCD34D).withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.pending_actions_rounded,
                color: Color(0xFFD97706),
                size: 22,
              ),
              const SizedBox(width: 12),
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
                  foregroundColor: const Color(0xFFD97706),
                ),
                child: const Text(
                  'Review',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Today tab displaying live KPI cards, search filtering, pending arrival reviews,
/// stale session warnings, and live table rows.
class TodayTab extends StatefulWidget {
  final Stream<QuerySnapshot> todayStream;
  final Stream<QuerySnapshot> pendingStream;
  final Stream<List<Map<String, dynamic>>> staleStream;
  final QuerySnapshot? initialTodaySnapshot;
  final QuerySnapshot? initialPendingSnapshot;
  final List<Map<String, dynamic>>? initialStaleSnapshot;
  final List<String> filterBranchIds;
  final bool isSuperAdmin;
  final Color primaryColor;
  final StaffService staffService;
  final String userEmail;
  final double horizontalPadding;

  const TodayTab({
    super.key,
    required this.todayStream,
    required this.pendingStream,
    required this.staleStream,
    this.initialTodaySnapshot,
    this.initialPendingSnapshot,
    this.initialStaleSnapshot,
    required this.filterBranchIds,
    this.isSuperAdmin = false,
    required this.primaryColor,
    required this.staffService,
    required this.userEmail,
    this.horizontalPadding = 32.0,
  });

  @override
  State<TodayTab> createState() => _TodayTabState();
}

class _TodayTabState extends State<TodayTab>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String? _statusFilter;

  // Memoization caches (resolves PERF-02)
  QuerySnapshot? _lastTodaySnapshot;
  List<String>? _lastFilterBranchIds;
  List<Map<String, dynamic>> _memoizedTodayRecords = [];

  QuerySnapshot? _lastPendingSnapshot;
  List<String>? _lastPendingFilterBranchIds;
  List<Map<String, dynamic>> _memoizedPendingRecords = [];

  List<Map<String, dynamic>> _getTodayRecords(QuerySnapshot snap, List<String> branchIds) {
    if (identical(_lastTodaySnapshot, snap) &&
        _lastFilterBranchIds != null &&
        sameBranchScope(_lastFilterBranchIds, branchIds)) {
      return _memoizedTodayRecords;
    }
    _lastTodaySnapshot = snap;
    _lastFilterBranchIds = List.from(branchIds);
    _memoizedTodayRecords = recordsFromAttendanceSnapshot(
      snap,
      branchIds,
      isSuperAdmin: widget.isSuperAdmin,
    );
    return _memoizedTodayRecords;
  }

  List<Map<String, dynamic>> _getPendingRecords(QuerySnapshot snap, List<String> branchIds) {
    if (identical(_lastPendingSnapshot, snap) &&
        _lastPendingFilterBranchIds != null &&
        sameBranchScope(_lastPendingFilterBranchIds, branchIds)) {
      return _memoizedPendingRecords;
    }
    _lastPendingSnapshot = snap;
    _lastPendingFilterBranchIds = List.from(branchIds);
    _memoizedPendingRecords = recordsFromAttendanceSnapshot(
      snap,
      branchIds,
      isSuperAdmin: widget.isSuperAdmin,
    );
    return _memoizedPendingRecords;
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: widget.staleStream,
      initialData: widget.initialStaleSnapshot,
      builder: (context, staleSnap) {
        final staleSessions = (staleSnap.data ?? [])
            .where((record) => AttendanceRowModel.matchesBranches(
                  record,
                  widget.filterBranchIds,
                  isSuperAdmin: widget.isSuperAdmin,
                ))
            .toList();
        final staleCount = staleSessions.length;
        final staleIds = staleSessions
            .map((s) => (s['_docId'] ?? s['id'] ?? '').toString())
            .where((id) => id.isNotEmpty)
            .toSet();

        return StreamBuilder<QuerySnapshot>(
          stream: widget.todayStream,
          initialData: widget.initialTodaySnapshot,
          builder: (context, snap) {
            if (snap.hasError) {
              return const AttendanceStateView(
                icon: Icons.error_outline,
                title: 'Unable to load today\'s attendance',
                message:
                    'This attendance section could not refresh safely. Please retry or refresh the page.',
              );
            }
            if (!snap.hasData) {
              return const AttendanceStateView(
                icon: Icons.fingerprint_outlined,
                title: 'Loading today\'s attendance',
                message: 'Fetching live clock-in, stale session, and approval data.',
                showLoader: true,
              );
            }
            final allRecords = _getTodayRecords(snap.data!, widget.filterBranchIds);

            // Compute mutually exclusive KPI counts across all branch records (resolves UI-02)
            int present = 0, late = 0, absent = 0, pending = 0, overtime = 0, onLeave = 0, onBreak = 0;
            for (final r in allRecords) {
              final s = r['status'] as String? ?? '';
              final statusEnum = AttendanceStatus.fromString(s);

              // Secondary counters (independent of primary buckets)
              if (r['isOnBreak'] == true) {
                onBreak++;
              }
              if (statusEnum.isLateArrival) {
                late++;
              }

              // Primary mutually exclusive buckets
              if (statusEnum.isLeave) {
                onLeave++;
              } else if (s == 'absent') {
                absent++;
              } else if (statusEnum.isPendingApproval) {
                pending++;
              } else if (s == 'overtime') {
                overtime++;
              } else if (statusEnum.isPresentBucket) {
                present++;
              }
            }

            final filteredRecords = allRecords.where((r) {
              if (_statusFilter != null) {
                final s = r['status'] as String? ?? '';
                final statusEnum = AttendanceStatus.fromString(s);
                switch (_statusFilter) {
                  case 'present':
                    if (!statusEnum.isPresentBucket) return false;
                    break;
                  case 'late':
                    if (!statusEnum.isLateArrival) return false;
                    break;
                  case 'absent':
                    if (s != 'absent') return false;
                    break;
                  case 'break':
                    if (r['isOnBreak'] != true) return false;
                    break;
                  case 'leave':
                    if (!statusEnum.isLeave) return false;
                    break;
                  case 'overtime':
                    if (s != 'overtime') return false;
                    break;
                  case 'pending':
                    if (!statusEnum.isPendingApproval) return false;
                    break;
                  case 'stale':
                    final id = (r['_docId'] ?? r['id'] ?? '').toString();
                    if (!staleIds.contains(id)) return false;
                    break;
                  default:
                    break;
                }
              }
              if (_searchQuery.isNotEmpty) {
                final name = (r['staffName'] as String? ?? '').toLowerCase();
                final email = (r['staffEmail'] as String? ?? '').toLowerCase();
                final q = _searchQuery.toLowerCase();
                return name.contains(q) || email.contains(q);
              }
              return true;
            }).toList();

            final colors = context.appColors;

            return RefreshIndicator(
              onRefresh: () async {
                // UI-07: Pull to refresh debounce
                await Future.delayed(const Duration(milliseconds: 600));
              },
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  widget.horizontalPadding,
                  0,
                  widget.horizontalPadding,
                  32,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // KPI Row with live stale sessions count indicator (resolves UI-08)
                    TodayKpiRow(
                      present: present,
                      onBreak: onBreak,
                      onLeave: onLeave,
                      late: late,
                      absent: absent,
                      pending: pending,
                      overtime: overtime,
                      staleCount: staleCount,
                      primaryColor: widget.primaryColor,
                      activeFilter: _statusFilter,
                      onFilterSelected: (f) => setState(() => _statusFilter = f),
                    ),
                    const SizedBox(height: 20),

                    // Search Bar
                    Container(
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.border),
                      ),
                      child: TextField(
                        controller: _searchCtrl,
                        decoration: InputDecoration(
                          hintText: 'Search staff by name or email...',
                          hintStyle: TextStyle(fontSize: 13, color: colors.textMuted),
                          prefixIcon:
                              Icon(Icons.search_rounded, size: 20, color: colors.textMuted),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 18),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                )
                              : null,
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        ),
                        onChanged: (v) => setState(() => _searchQuery = v.trim()),
                      ),
                    ),
                    if (_statusFilter != null) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Text(
                            'Filtering by: ',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colors.textMuted,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: widget.primaryColor.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: widget.primaryColor.withValues(alpha: 0.3)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _statusFilter!.toUpperCase(),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: widget.primaryColor,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                InkWell(
                                  onTap: () => setState(() => _statusFilter = null),
                                  borderRadius: BorderRadius.circular(10),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: widget.primaryColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 24),

                    // Pending approvals section (resolves UI-03: single authoritative stream source)
                    StreamBuilder<QuerySnapshot>(
                      stream: widget.pendingStream,
                      initialData: widget.initialPendingSnapshot,
                      builder: (context, ps) {
                        if (ps.hasError) return const SizedBox.shrink();
                        final pendingRecords = ps.data == null
                            ? <Map<String, dynamic>>[]
                            : _getPendingRecords(
                                ps.data!,
                                widget.filterBranchIds,
                              );
                        if (pendingRecords.isEmpty) return const SizedBox.shrink();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _sectionHeader(
                              context,
                              'PENDING APPROVALS',
                              Icons.pending_actions,
                              const Color(0xFFFCD34D),
                            ),
                            const SizedBox(height: 12),
                            ...pendingRecords.map((data) {
                              return PendingApprovalCard(
                                docId: data['_docId'] as String? ?? data['id'] as String? ?? '',
                                data: data,
                                allowedBranchIds: widget.filterBranchIds,
                                staffService: widget.staffService,
                                managerEmail: widget.userEmail,
                                primaryColor: widget.primaryColor,
                              );
                            }),
                            const SizedBox(height: 24),
                          ],
                        );
                      },
                    ),

                    // Stale sessions section
                    StaleSessionsBanner(
                      staleStream: widget.staleStream,
                      initialStaleSnapshot: widget.initialStaleSnapshot,
                      filterBranchIds: widget.filterBranchIds,
                      isSuperAdmin: widget.isSuperAdmin,
                      staffService: widget.staffService,
                      managerEmail: widget.userEmail,
                      primaryColor: widget.primaryColor,
                    ),

                    // Full attendance table
                    _sectionHeader(
                      context,
                      'ALL RECORDS TODAY',
                      Icons.list_alt_rounded,
                      widget.primaryColor,
                    ),
                    const SizedBox(height: 12),
                    if (filteredRecords.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(32),
                        decoration: BoxDecoration(
                          color: Colors.grey.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(
                          children: [
                            Icon(Icons.event_busy, size: 64, color: Colors.grey.shade400),
                            const SizedBox(height: 16),
                            Text(
                              _searchQuery.isNotEmpty
                                  ? 'No records matching "$_searchQuery".'
                                  : 'No attendance records today.',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.grey.shade600,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      AttendanceTable(
                        records: filteredRecords,
                        primaryColor: widget.primaryColor,
                        staffService: widget.staffService,
                        managerEmail: widget.userEmail,
                        allowedBranchIds: widget.filterBranchIds,
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _sectionHeader(
    BuildContext context,
    String title,
    IconData icon,
    Color color,
  ) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.5,
            color: color,
          ),
        ),
      ],
    );
  }
}

class TodayKpiRow extends StatelessWidget {
  final int present, late, absent, pending, overtime, onLeave, onBreak;
  final int staleCount;
  final Color primaryColor;
  final String? activeFilter;
  final ValueChanged<String?>? onFilterSelected;

  const TodayKpiRow({
    super.key,
    required this.present,
    required this.late,
    required this.absent,
    required this.pending,
    required this.overtime,
    this.onLeave = 0,
    this.onBreak = 0,
    this.staleCount = 0,
    required this.primaryColor,
    this.activeFilter,
    this.onFilterSelected,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    final metrics = [
      LargeKpiMetric(
        label: 'Present',
        value: present.toString(),
        trend: present > 0 ? 'On duty' : 'None yet',
        icon: Icons.check_circle_rounded,
        color: const Color(0xFF22C55E),
        progress: present > 0 ? 1.0 : 0.0,
        isSelected: activeFilter == 'present',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'present' ? null : 'present')
            : null,
        tooltip: 'Staff clocked in and on duty today',
      ),
      LargeKpiMetric(
        label: 'Late',
        value: late.toString(),
        trend: late == 0 ? 'On time' : 'Tardy arrival',
        icon: Icons.timer_off_rounded,
        color: const Color(0xFFF59E0B),
        isSelected: activeFilter == 'late',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'late' ? null : 'late')
            : null,
        tooltip: 'Late clock-in occurrences today',
      ),
      LargeKpiMetric(
        label: 'Absent',
        value: absent.toString(),
        trend: absent == 0 ? 'Full attendance' : 'Missing shift',
        icon: Icons.person_off_rounded,
        color: const Color(0xFFEF4444),
        isSelected: activeFilter == 'absent',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'absent' ? null : 'absent')
            : null,
        tooltip: 'Staff absent from rostered shifts',
      ),
      LargeKpiMetric(
        label: 'On Break',
        value: onBreak.toString(),
        trend: onBreak > 0 ? 'Resting' : 'No active breaks',
        icon: Icons.coffee_rounded,
        color: const Color(0xFFF97316),
        isSelected: activeFilter == 'break',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'break' ? null : 'break')
            : null,
        tooltip: 'Staff currently on rest pause',
      ),
      LargeKpiMetric(
        label: 'On Leave',
        value: onLeave.toString(),
        trend: onLeave > 0 ? 'Approved' : 'No leaves',
        icon: Icons.beach_access_rounded,
        color: const Color(0xFF0EA5E9),
        isSelected: activeFilter == 'leave',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'leave' ? null : 'leave')
            : null,
        tooltip: 'Staff on scheduled or approved leave',
      ),
      LargeKpiMetric(
        label: 'Overtime',
        value: overtime.toString(),
        trend: overtime > 0 ? 'Extended shifts' : 'Standard hours',
        icon: Icons.more_time_rounded,
        color: const Color(0xFF8B5CF6),
        isSelected: activeFilter == 'overtime',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'overtime' ? null : 'overtime')
            : null,
        tooltip: 'Overtime shifts recorded today',
      ),
      LargeKpiMetric(
        label: 'Pending',
        value: pending.toString(),
        trend: pending == 0 ? 'All reviewed' : 'Needs review',
        icon: Icons.pending_actions_rounded,
        color: const Color(0xFFFCD34D),
        isSelected: activeFilter == 'pending',
        onTap: onFilterSelected != null
            ? () => onFilterSelected!(activeFilter == 'pending' ? null : 'pending')
            : null,
        tooltip: 'Unscheduled arrivals pending manager review',
      ),
      if (staleCount > 0)
        LargeKpiMetric(
          label: 'Stale Open',
          value: staleCount.toString(),
          trend: 'Shift window passed',
          icon: Icons.history_toggle_off_rounded,
          color: const Color(0xFFEF4444),
          isSelected: activeFilter == 'stale',
          onTap: onFilterSelected != null
              ? () => onFilterSelected!(activeFilter == 'stale' ? null : 'stale')
              : null,
          tooltip: 'Open clock-ins exceeding maximum shift duration',
        ),
    ];

    return LargeKpiGrid(
      cardBg: colors.surface,
      glassBorder: colors.border,
      premiumShadow: colors.panelShadow(blur: 32, y: 12),
      appTextVariant: colors.textMuted,
      appText: colors.textPrimary,
      metrics: metrics,
    );
  }
}

class PendingApprovalCard extends StatefulWidget {
  final String docId;
  final Map<String, dynamic> data;
  final List<String> allowedBranchIds;
  final StaffService staffService;
  final String managerEmail;
  final Color primaryColor;

  const PendingApprovalCard({
    super.key,
    required this.docId,
    required this.data,
    required this.allowedBranchIds,
    required this.staffService,
    required this.managerEmail,
    required this.primaryColor,
  });

  @override
  State<PendingApprovalCard> createState() => _PendingApprovalCardState();
}

class _PendingApprovalCardState extends State<PendingApprovalCard> {
  bool _processing = false;

  Future<void> _approve() async {
    if (_processing || widget.docId.isEmpty) return;
    setState(() => _processing = true);
    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: FirebaseFirestore.instance,
        docId: widget.docId,
        actionLabel: 'approve unscheduled attendance',
        branchIds: widget.allowedBranchIds,
        allowedStatuses: const {'unscheduled_present'},
      );
      guard.throwIfBlocked();
      await widget.staffService.approveUnscheduledArrival(
        widget.docId,
        widget.managerEmail,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Clock-in approved'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _reject() async {
    if (_processing || widget.docId.isEmpty) return;
    setState(() => _processing = true);
    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: FirebaseFirestore.instance,
        docId: widget.docId,
        actionLabel: 'reject unscheduled attendance',
        branchIds: widget.allowedBranchIds,
        allowedStatuses: const {'unscheduled_present'},
      );
      guard.throwIfBlocked();
      await widget.staffService.rejectUnscheduledArrival(
        widget.docId,
        widget.managerEmail,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Clock-in rejected'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = widget.data['staffName'] ?? 'Unknown';
    final email = widget.data['staffEmail'] ?? '';
    final clockIn = HrSafety.date(widget.data['clockIn']);
    final timeStr = clockIn != null ? fmtAttendanceTime(clockIn) : 'Unknown time';

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 480;

        final actions = _processing
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Row(
                mainAxisSize: isNarrow ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _reject,
                    style: TextButton.styleFrom(foregroundColor: Colors.red),
                    child: const Text(
                      'REJECT',
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _approve,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF22C55E),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      textStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w900),
                      elevation: 0,
                    ),
                    child: const Text('APPROVE'),
                  ),
                ],
              );

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFFCD34D).withValues(alpha: 0.4)),
          ),
          child: isNarrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: const Color(0xFFFCD34D).withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.help_rounded,
                            color: Color(0xFFF59E0B),
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: theme.textTheme.bodyLarge?.color,
                                ),
                              ),
                              Text(
                                '$email  •  Clocked in at $timeStr',
                                style: TextStyle(fontSize: 11, color: theme.hintColor),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    actions,
                  ],
                )
              : Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFCD34D).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.help_rounded,
                        color: Color(0xFFF59E0B),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              color: theme.textTheme.bodyLarge?.color,
                            ),
                          ),
                          Text(
                            '$email  •  Clocked in at $timeStr — No shift assigned',
                            style: TextStyle(fontSize: 11, color: theme.hintColor),
                          ),
                        ],
                      ),
                    ),
                    actions,
                  ],
                ),
        );
      },
    );
  }
}
