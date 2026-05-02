import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/BranchFilterSelector.dart';
import '../../main.dart';
import '../../services/staff/staff_service.dart';
import '../../services/staff/attendance_config_service.dart';
import '../../utils/responsive_helper.dart';

// ─────────────────────────────────────────────────────────────────────────────
// STATUS DEFINITIONS
// ─────────────────────────────────────────────────────────────────────────────

const Map<String, Color> _statusColor = {
  'present': Color(0xFF22C55E),
  'early': Color(0xFF3B82F6),
  'late': Color(0xFFF59E0B),
  'very_late': Color(0xFFEF4444),
  'absent': Color(0xFF6B7280),
  'early_leave': Color(0xFFF97316),
  'overtime': Color(0xFF8B5CF6),
  'partial_shift': Color(0xFFEC4899),
  'unscheduled_present': Color(0xFFFCD34D),
  'regularized': Color(0xFF14B8A6),
  'rejected': Color(0xFF9CA3AF),
};

const Map<String, String> _statusLabel = {
  'present': 'PRESENT',
  'early': 'EARLY',
  'late': 'LATE',
  'very_late': 'VERY LATE',
  'absent': 'ABSENT',
  'early_leave': 'EARLY LEAVE',
  'overtime': 'OVERTIME',
  'partial_shift': 'PARTIAL',
  'unscheduled_present': 'UNSCHEDULED',
  'regularized': 'REGULARIZED',
  'rejected': 'REJECTED',
};

const Map<String, IconData> _statusIcon = {
  'present': Icons.check_circle_rounded,
  'early': Icons.access_time,
  'late': Icons.timer_off_rounded,
  'very_late': Icons.warning_rounded,
  'absent': Icons.person_off_rounded,
  'early_leave': Icons.logout_rounded,
  'overtime': Icons.more_time,
  'partial_shift': Icons.incomplete_circle,
  'unscheduled_present': Icons.help_rounded,
  'regularized': Icons.edit_note,
  'rejected': Icons.cancel_rounded,
};

// ─────────────────────────────────────────────────────────────────────────────
// MAIN SCREEN
// ─────────────────────────────────────────────────────────────────────────────

class AttendanceScreen extends StatefulWidget {
  const AttendanceScreen({super.key});

  @override
  State<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends State<AttendanceScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabs;

  // Date range for History tab
  DateTime _historyStart =
      DateTime.now().subtract(const Duration(days: 6));
  DateTime _historyEnd = DateTime.now();
  String? _historyStatusFilter;

  // Stable stream references
  Stream<QuerySnapshot>? _todayStream;
  Stream<QuerySnapshot>? _pendingStream;
  Stream<QuerySnapshot>? _historyStream;
  Stream<List<Map<String, dynamic>>>? _staleStream;
  List<String>? _lastBranchIds;
  String? _lastSelectedBranchId;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _updateStreams(
      List<String> filterBranchIds, String? selectedBranchId, StaffService svc) {
    final changed = _lastBranchIds == null ||
        _lastSelectedBranchId != selectedBranchId ||
        !_lastBranchIds!.every((id) => filterBranchIds.contains(id)) ||
        filterBranchIds.length != _lastBranchIds!.length;

    if (changed) {
      _todayStream = svc.getTodayAttendanceStream(
          selectedBranchId: selectedBranchId, branchIds: filterBranchIds);
      _pendingStream = svc.getPendingApprovalsStream(
          selectedBranchId: selectedBranchId, branchIds: filterBranchIds);
      _staleStream = svc.getStaleClockedInStream(
          selectedBranchId: selectedBranchId, branchIds: filterBranchIds);
      _lastBranchIds = List.from(filterBranchIds);
      _lastSelectedBranchId = selectedBranchId;
    }
    _historyStream = svc.getAttendanceByDateRange(
      _historyStart,
      _historyEnd,
      selectedBranchId: selectedBranchId,
      branchIds: filterBranchIds,
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final staffService = context.read<StaffService>();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryColor = isDark ? theme.colorScheme.primary : theme.primaryColor;
    final filterBranchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

    _updateStreams(filterBranchIds, branchFilter.selectedBranchId, staffService);

    return Container(
      color: theme.scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header (Hidden on Desktop because MainScreen has its own AppBar) ──
          if (!ResponsiveHelper.isDesktop(context))
            _buildHeader(context, primaryColor, userScope, isDark),

          // ── Pending Alert Banner ─────────────────────────────────────────
          _PendingBanner(
            pendingStream: _pendingStream!,
            primaryColor: primaryColor,
            onViewPending: () => _tabs.animateTo(0),
          ),

          // ── Tab Bar ──────────────────────────────────────────────────────
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 32),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withOpacity(0.04)
                  : Colors.grey.withOpacity(0.06),
              borderRadius: BorderRadius.circular(12),
            ),
            child: TabBar(
              controller: _tabs,
              indicator: BoxDecoration(
                color: primaryColor,
                borderRadius: BorderRadius.circular(10),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              labelColor: Colors.white,
              unselectedLabelColor:
                  isDark ? Colors.white54 : Colors.grey[600],
              labelStyle: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8),
              dividerColor: Colors.transparent,
              tabs: const [
                Tab(text: 'TODAY'),
                Tab(text: 'HISTORY'),
                Tab(text: 'SETTINGS'),
              ],
            ),
          ),

          const SizedBox(height: 24),

          // ── Tab Views ────────────────────────────────────────────────────
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                // Tab 0: Today
                _TodayTab(
                  todayStream: _todayStream!,
                  pendingStream: _pendingStream!,
                  staleStream: _staleStream!,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  userEmail: userScope.userEmail,
                ),
                // Tab 1: History
                _HistoryTab(
                  historyStream: _historyStream!,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  userEmail: userScope.userEmail,
                  startDate: _historyStart,
                  endDate: _historyEnd,
                  statusFilter: _historyStatusFilter,
                  branchIds: filterBranchIds, // Pass the active branch filter
                  isSuperAdmin: userScope.isSuperAdmin,
                  onDatesChanged: (start, end) =>
                      setState(() {
                        _historyStart = start;
                        _historyEnd = end;
                        _updateStreams(filterBranchIds,
                            branchFilter.selectedBranchId, staffService);
                      }),
                  onStatusFilterChanged: (s) =>
                      setState(() => _historyStatusFilter = s),
                ),
                // Tab 2: Config Settings
                _ConfigTab(primaryColor: primaryColor),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, Color primaryColor,
      UserScopeService userScope, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 32, 32, 24),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ATTENDANCE',
                style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w900,
                      letterSpacing: -1,
                      fontSize: 36,
                    ),
              ),
              Text(
                'Shift-based attendance tracking across all branches.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.color
                        ?.withOpacity(0.65),
                    fontWeight: FontWeight.w500),
              ),
            ],
          ),
          const BranchFilterSelector(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PENDING APPROVALS BANNER
// ─────────────────────────────────────────────────────────────────────────────

class _PendingBanner extends StatelessWidget {
  final Stream<QuerySnapshot> pendingStream;
  final Color primaryColor;
  final VoidCallback onViewPending;

  const _PendingBanner({
    required this.pendingStream,
    required this.primaryColor,
    required this.onViewPending,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: pendingStream,
      builder: (context, snap) {
        final count = snap.data?.docs.length ?? 0;
        if (count == 0) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.fromLTRB(32, 0, 32, 16),
          padding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFFCD34D).withOpacity(0.12),
            borderRadius: BorderRadius.circular(12),
            border:
                Border.all(color: const Color(0xFFFCD34D).withOpacity(0.4)),
          ),
          child: Row(
            children: [
              const Icon(Icons.pending_actions_rounded,
                  color: Color(0xFFD97706), size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$count unscheduled arrival${count > 1 ? 's' : ''} pending manager approval.',
                  style: const TextStyle(
                    color: Color(0xFF92400E),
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
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TAB 0 — TODAY
// ─────────────────────────────────────────────────────────────────────────────

class _TodayTab extends StatelessWidget {
  final Stream<QuerySnapshot> todayStream;
  final Stream<QuerySnapshot> pendingStream;
  final Stream<List<Map<String, dynamic>>> staleStream;
  final Color primaryColor;
  final StaffService staffService;
  final String userEmail;

  const _TodayTab({
    required this.todayStream,
    required this.pendingStream,
    required this.staleStream,
    required this.primaryColor,
    required this.staffService,
    required this.userEmail,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: todayStream,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final docs = snap.data!.docs;
        final records = docs.map((d) {
          final data = d.data() as Map<String, dynamic>;
          return {...data, '_docId': d.id};
        }).toList();

        // Compute KPI counts
        int present = 0, late = 0, absent = 0, pending = 0, overtime = 0;
        for (final r in records) {
          final s = r['status'] as String? ?? '';
          if (s == 'present' || s == 'early' || s == 'regularized') present++;
          if (s == 'late' || s == 'very_late' || s == 'partial_shift') late++;
          if (s == 'absent') absent++;
          if (s == 'unscheduled_present') pending++;
          if (s == 'overtime') overtime++;
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // KPI Row
              _TodayKpiRow(
                  present: present,
                  late: late,
                  absent: absent,
                  pending: pending,
                  overtime: overtime,
                  primaryColor: primaryColor),
              const SizedBox(height: 24),

              // Pending approvals section
              StreamBuilder<QuerySnapshot>(
                stream: pendingStream,
                builder: (context, ps) {
                  final pendingDocs = ps.data?.docs ?? [];
                  if (pendingDocs.isEmpty) return const SizedBox.shrink();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionHeader(
                          context, 'PENDING APPROVALS', Icons.pending_actions,
                          const Color(0xFFFCD34D)),
                      const SizedBox(height: 12),
                      ...pendingDocs.map((d) {
                        final data = d.data() as Map<String, dynamic>;
                        return _PendingApprovalCard(
                          docId: d.id,
                          data: data,
                          staffService: staffService,
                          managerEmail: userEmail,
                          primaryColor: primaryColor,
                        );
                      }),
                      const SizedBox(height: 24),
                    ],
                  );
                },
              ),

              // Stale sessions section
              _StaleSessionsBanner(
                staleStream: staleStream,
                staffService: staffService,
                managerEmail: userEmail,
                primaryColor: primaryColor,
              ),

              // Full attendance table
              _sectionHeader(
                  context, 'ALL RECORDS TODAY', Icons.list_alt_rounded,
                  primaryColor),
              const SizedBox(height: 12),
              _AttendanceTable(
                records: records,
                primaryColor: primaryColor,
                staffService: staffService,
                managerEmail: userEmail,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionHeader(
      BuildContext context, String title, IconData icon, Color color) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Text(title,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.5,
                color: color)),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TODAY KPI ROW
// ─────────────────────────────────────────────────────────────────────────────

class _TodayKpiRow extends StatelessWidget {
  final int present, late, absent, pending, overtime;
  final Color primaryColor;

  const _TodayKpiRow({
    required this.present,
    required this.late,
    required this.absent,
    required this.pending,
    required this.overtime,
    required this.primaryColor,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
            child: _kpi(context, 'Present', present.toString(),
                Icons.check_circle_rounded, const Color(0xFF22C55E))),
        const SizedBox(width: 16),
        Expanded(
            child: _kpi(context, 'Late', late.toString(),
                Icons.timer_off_rounded, const Color(0xFFF59E0B))),
        const SizedBox(width: 16),
        Expanded(
            child: _kpi(context, 'Absent', absent.toString(),
                Icons.person_off_rounded, const Color(0xFFEF4444))),
        const SizedBox(width: 16),
        Expanded(
            child: _kpi(context, 'Overtime', overtime.toString(),
                Icons.more_time, const Color(0xFF8B5CF6))),
        const SizedBox(width: 16),
        Expanded(
            child: _kpi(context, 'Pending', pending.toString(),
                Icons.pending_actions, const Color(0xFFFCD34D),
                highlight: pending > 0)),
      ],
    );
  }

  Widget _kpi(BuildContext context, String label, String value, IconData icon,
      Color color,
      {bool highlight = false}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: highlight
                ? color.withOpacity(0.5)
                : theme.dividerColor),
        boxShadow: highlight
            ? [
                BoxShadow(
                    color: color.withOpacity(0.1),
                    blurRadius: 12,
                    offset: const Offset(0, 4))
              ]
            : null,
      ),
      child: Stack(
        children: [
          Positioned(
            top: 0,
            right: 0,
            child: Icon(icon,
                color: color.withOpacity(isDark ? 0.15 : 0.06), size: 44),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label.toUpperCase(),
                  style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5,
                      color: theme.textTheme.bodySmall?.color?.withOpacity(0.6))),
              const SizedBox(height: 6),
              Text(value,
                  style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                      color: color)),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PENDING APPROVAL CARD
// ─────────────────────────────────────────────────────────────────────────────

class _PendingApprovalCard extends StatefulWidget {
  final String docId;
  final Map<String, dynamic> data;
  final StaffService staffService;
  final String managerEmail;
  final Color primaryColor;

  const _PendingApprovalCard({
    required this.docId,
    required this.data,
    required this.staffService,
    required this.managerEmail,
    required this.primaryColor,
  });

  @override
  State<_PendingApprovalCard> createState() => _PendingApprovalCardState();
}

class _PendingApprovalCardState extends State<_PendingApprovalCard> {
  bool _processing = false;

  Future<void> _approve() async {
    setState(() => _processing = true);
    try {
      await widget.staffService.approveUnscheduledArrival(
          widget.docId, widget.managerEmail);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Clock-in approved'),
            backgroundColor: Color(0xFF22C55E)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _reject() async {
    setState(() => _processing = true);
    try {
      await widget.staffService.rejectUnscheduledArrival(
          widget.docId, widget.managerEmail);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Clock-in rejected'),
            backgroundColor: Colors.orange));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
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
    final clockIn = widget.data['clockIn'] as Timestamp?;
    final timeStr =
        clockIn != null ? _fmtTime(clockIn.toDate()) : 'Unknown time';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: const Color(0xFFFCD34D).withOpacity(0.4)),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
                color: const Color(0xFFFCD34D).withOpacity(0.15),
                borderRadius: BorderRadius.circular(10)),
            child: const Icon(Icons.help_rounded,
                color: Color(0xFFF59E0B), size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: theme.textTheme.bodyLarge?.color)),
                Text('$email  •  Clocked in at $timeStr — No shift assigned',
                    style:
                        TextStyle(fontSize: 11, color: theme.hintColor)),
              ],
            ),
          ),
          if (_processing)
            const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2))
          else ...[
            TextButton(
              onPressed: _reject,
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('REJECT',
                  style: TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w900)),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: _approve,
              style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF22C55E),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                  textStyle: const TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w900),
                  elevation: 0),
              child: const Text('APPROVE'),
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// STALE SESSIONS BANNER
// ─────────────────────────────────────────────────────────────────────────────

class _StaleSessionsBanner extends StatelessWidget {
  final Stream<List<Map<String, dynamic>>> staleStream;
  final StaffService staffService;
  final String managerEmail;
  final Color primaryColor;

  const _StaleSessionsBanner({
    required this.staleStream,
    required this.staffService,
    required this.managerEmail,
    required this.primaryColor,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: staleStream,
      builder: (context, snap) {
        final sessions = snap.data ?? [];
        if (sessions.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Section header
            Row(children: [
              const Icon(Icons.history_toggle_off_rounded,
                  size: 18, color: Color(0xFFEF4444)),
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
            ]),
            const SizedBox(height: 6),
            // Subtitle explaining the issue
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFEF4444).withOpacity(0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: const Color(0xFFEF4444).withOpacity(0.25)),
              ),
              child: Row(children: [
                const Icon(Icons.info_outline,
                    size: 14, color: Color(0xFFEF4444)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'These employees clocked in on a previous day but never clocked out. '
                    'Force closing will record their clock-out as now.',
                    style: TextStyle(
                        fontSize: 11,
                        color: Color(0xFF7F1D1D),
                        height: 1.4),
                  ),
                ),
              ]),
            ),
            // One card per stale session
            ...sessions.map((r) => _StaleSessionCard(
                  record: r,
                  staffService: staffService,
                  managerEmail: managerEmail,
                )),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}

class _StaleSessionCard extends StatefulWidget {
  final Map<String, dynamic> record;
  final StaffService staffService;
  final String managerEmail;

  const _StaleSessionCard({
    required this.record,
    required this.staffService,
    required this.managerEmail,
  });

  @override
  State<_StaleSessionCard> createState() => _StaleSessionCardState();
}

class _StaleSessionCardState extends State<_StaleSessionCard> {
  bool _closing = false;

  Future<void> _forceClose() async {
    setState(() => _closing = true);
    try {
      final docId = widget.record['_docId'] as String;
      await widget.staffService.clockOut(docId,
          notes: 'Force-closed by manager ${widget.managerEmail}'
              ' — session from ${widget.record['date'] ?? 'unknown date'}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '✅ Closed stale session for ${widget.record['staffName'] ?? 'Staff'}'),
          backgroundColor: const Color(0xFF22C55E),
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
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
    final clockIn = widget.record['clockIn'] as Timestamp?;
    final clockInStr = clockIn != null ? _fmtTime(clockIn.toDate()) : '?';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: const Color(0xFFEF4444).withOpacity(0.3)),
      ),
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
              color: const Color(0xFFEF4444).withOpacity(0.1),
              borderRadius: BorderRadius.circular(8)),
          child: const Icon(Icons.history_toggle_off_rounded,
              color: Color(0xFFEF4444), size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name,
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: theme.textTheme.bodyLarge?.color)),
              Text('$email  •  Session from $date  •  Clocked in at $clockInStr',
                  style: TextStyle(fontSize: 11, color: theme.hintColor)),
            ],
          ),
        ),
        if (_closing)
          const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2))
        else
          ElevatedButton(
            onPressed: _forceClose,
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
                textStyle: const TextStyle(
                    fontSize: 10, fontWeight: FontWeight.w900),
                elevation: 0),
            child: const Text('FORCE CLOSE'),
          ),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ATTENDANCE TABLE (shared by Today & History tabs)
// ─────────────────────────────────────────────────────────────────────────────

class _AttendanceTable extends StatelessWidget {
  final List<Map<String, dynamic>> records;
  final Color primaryColor;
  final StaffService staffService;
  final String managerEmail;
  final bool showDate;

  const _AttendanceTable({
    required this.records,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    this.showDate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (records.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Text('No attendance records found.',
              style: TextStyle(color: theme.hintColor, fontSize: 14)),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Column(
        children: [
          // Header
          _TableHeader(showDate: showDate),
          const Divider(height: 1),
          // Rows
          ...records.map((r) => _AttendanceRow(
                record: r,
                primaryColor: primaryColor,
                staffService: staffService,
                managerEmail: managerEmail,
                showDate: showDate,
              )),
        ],
      ),
    );
  }
}

class _TableHeader extends StatelessWidget {
  final bool showDate;
  const _TableHeader({this.showDate = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintColor = theme.hintColor.withOpacity(0.6);
    const style =
        TextStyle(fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 1);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Expanded(
              flex: 3,
              child: Text('EMPLOYEE',
                  style: style.copyWith(color: hintColor))),
          if (showDate)
            Expanded(
                flex: 2,
                child: Text('DATE',
                    style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('SHIFT',
                  style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('CLOCK IN',
                  style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('CLOCK OUT',
                  style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('HOURS',
                  style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('STATUS',
                  style: style.copyWith(color: hintColor))),
          const SizedBox(width: 80),
        ],
      ),
    );
  }
}

class _AttendanceRow extends StatelessWidget {
  final Map<String, dynamic> record;
  final Color primaryColor;
  final StaffService staffService;
  final String managerEmail;
  final bool showDate;

  const _AttendanceRow({
    required this.record,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    this.showDate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final name = record['staffName'] as String? ?? 'Unknown';
    final email = record['staffEmail'] as String? ?? '';
    final status = record['status'] as String? ?? 'present';
    final clockIn = record['clockIn'] as Timestamp?;
    final clockOut = record['clockOut'] as Timestamp?;
    final scheduledStart = record['scheduledStart'] as String? ?? '—';
    final scheduledEnd = record['scheduledEnd'] as String? ?? '—';
    final lateMin = (record['lateMinutes'] as num?)?.toInt() ?? 0;
    final earlyMin = (record['earlyLeaveMinutes'] as num?)?.toInt() ?? 0;
    final overtimeMin = (record['overtimeMinutes'] as num?)?.toInt() ?? 0;
    final totalH = (record['totalHoursWorked'] as num?)?.toDouble() ?? 0.0;
    final docId = record['_docId'] as String? ?? '';

    final color = _statusColor[status] ?? Colors.grey;
    final label = _statusLabel[status] ?? status.toUpperCase();
    final icon = _statusIcon[status] ?? Icons.circle;

    final clockInStr =
        clockIn != null ? _fmtTime(clockIn.toDate()) : '—';
    final clockOutStr =
        clockOut != null ? _fmtTime(clockOut.toDate()) : '—';
    final totalStr = totalH > 0
        ? '${totalH.floor()}h ${((totalH % 1) * 60).round()}m'
        : clockIn != null ? 'Active' : '—';

    return Container(
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            // Employee
            Expanded(
              flex: 3,
              child: Row(children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: primaryColor.withOpacity(isDark ? 0.2 : 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: Text(
                      name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: isDark
                              ? primaryColor.withOpacity(0.9)
                              : primaryColor),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: theme.textTheme.bodyLarge?.color),
                          overflow: TextOverflow.ellipsis),
                      Text(email,
                          style: TextStyle(
                              fontSize: 10,
                              color: theme.hintColor),
                          overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ]),
            ),
            // Date column (history tab only)
            if (showDate)
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      record['date'] as String? ?? '—',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: theme.textTheme.bodyLarge?.color),
                    ),
                    Text(
                      _dayLabel(record['date'] as String? ?? ''),
                      style: TextStyle(
                          fontSize: 9,
                          color: theme.hintColor),
                    ),
                  ],
                ),
              ),
            // Shift
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(scheduledStart,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: theme.textTheme.bodyLarge?.color)),
                  if (scheduledEnd.isNotEmpty && scheduledEnd != '—')
                    Text('→ $scheduledEnd',
                        style: TextStyle(
                            fontSize: 10,
                            color: theme.hintColor)),
                ],
              ),
            ),
            // Clock In
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(clockInStr,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: clockIn != null
                              ? const Color(0xFF22C55E)
                              : theme.hintColor)),
                  if (lateMin > 0)
                    Text('+${lateMin}m late',
                        style: const TextStyle(
                            fontSize: 9,
                            color: Color(0xFFF59E0B),
                            fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            // Clock Out
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(clockOutStr,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: clockOut != null
                              ? const Color(0xFFEF4444)
                              : theme.hintColor)),
                  if (earlyMin > 0)
                    Text('-${earlyMin}m early',
                        style: const TextStyle(
                            fontSize: 9,
                            color: Color(0xFFF97316),
                            fontWeight: FontWeight.w700)),
                  if (overtimeMin > 0)
                    Text('+${overtimeMin}m OT',
                        style: const TextStyle(
                            fontSize: 9,
                            color: Color(0xFF8B5CF6),
                            fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            // Hours
            Expanded(
              flex: 2,
              child: Text(totalStr,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: theme.textTheme.bodyLarge?.color)),
            ),
            // Status badge
            Expanded(
              flex: 2,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: color.withOpacity(0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 11, color: color),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(label,
                          style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w900,
                              color: color),
                          overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ),
            ),
            // Actions
            SizedBox(
              width: 80,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (docId.isNotEmpty) ...[
                    // Manual clock-in / clock-out
                    if (record['clockIn'] != null &&
                        record['clockOut'] == null &&
                        status != 'absent')
                      _actionBtn(
                        Icons.logout_rounded,
                        Colors.red,
                        'Clock Out',
                        () => _manualClockOut(context, docId, name),
                      ),
                    if (record['clockIn'] == null)
                      _actionBtn(
                        Icons.login_rounded,
                        const Color(0xFF22C55E),
                        'Clock In',
                        () => _manualClockIn(context, record),
                      ),
                    // Regularize
                    _actionBtn(
                      Icons.edit_note,
                      Colors.grey,
                      'Regularize',
                      () =>
                          _RegularizeDialog.show(context, docId, record,
                              staffService, managerEmail),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _dayLabel(String dateStr) {
    if (dateStr.isEmpty) return '';
    try {
      final parts = dateStr.split('-');
      if (parts.length < 3) return '';
      final dt = DateTime(
          int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return days[dt.weekday - 1];
    } catch (_) {
      return '';
    }
  }

  Widget _actionBtn(
      IconData icon, Color color, String tooltip, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }

  Future<void> _manualClockOut(
      BuildContext context, String docId, String name) async {
    try {
      await staffService.clockOut(docId,
          notes: 'Manually clocked out by manager');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('✅ $name clocked out'),
            backgroundColor: const Color(0xFF22C55E)));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    }
  }

  Future<void> _manualClockIn(
      BuildContext context, Map<String, dynamic> r) async {
    try {
      await staffService.clockIn(
        staffId: r['staffId'] ?? r['staffEmail'] ?? '',
        staffEmail: r['staffEmail'] ?? '',
        staffName: r['staffName'] ?? '',
        branchIds: List<String>.from(r['branchIds'] ?? []),
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('✅ ${r['staffName']} clocked in'),
            backgroundColor: const Color(0xFF22C55E)));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// REGULARIZE DIALOG
// ─────────────────────────────────────────────────────────────────────────────

class _RegularizeDialog extends StatefulWidget {
  final String docId;
  final Map<String, dynamic> record;
  final StaffService staffService;
  final String managerEmail;

  const _RegularizeDialog({
    required this.docId,
    required this.record,
    required this.staffService,
    required this.managerEmail,
  });

  static void show(BuildContext context, String docId,
      Map<String, dynamic> record, StaffService svc, String managerEmail) {
    showDialog(
      context: context,
      builder: (_) => _RegularizeDialog(
        docId: docId,
        record: record,
        staffService: svc,
        managerEmail: managerEmail,
      ),
    );
  }

  @override
  State<_RegularizeDialog> createState() => _RegularizeDialogState();
}

class _RegularizeDialogState extends State<_RegularizeDialog> {
  final _reasonController = TextEditingController();
  final _noteController = TextEditingController();
  String? _newStatus;
  TimeOfDay? _newClockIn;
  TimeOfDay? _newClockOut;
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
    final ci = widget.record['clockIn'] as Timestamp?;
    final co = widget.record['clockOut'] as Timestamp?;
    if (ci != null) _newClockIn = TimeOfDay.fromDateTime(ci.toDate());
    if (co != null) _newClockOut = TimeOfDay.fromDateTime(co.toDate());
  }

  @override
  void dispose() {
    _reasonController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_reasonController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Reason is required for regularization'),
          backgroundColor: Colors.orange));
      return;
    }
    setState(() => _saving = true);

    final now = DateTime.now();
    final baseCiTs = widget.record['clockIn'] as Timestamp?;
    final baseCoTs = widget.record['clockOut'] as Timestamp?;
    final baseDate = baseCiTs?.toDate() ?? now;

    DateTime? newCi;
    DateTime? newCo;
    if (_newClockIn != null) {
      newCi = DateTime(
          baseDate.year, baseDate.month, baseDate.day,
          _newClockIn!.hour, _newClockIn!.minute);
    }
    if (_newClockOut != null) {
      final coBase = baseCoTs?.toDate() ?? newCi ?? now;
      newCo = DateTime(
          coBase.year, coBase.month, coBase.day,
          _newClockOut!.hour, _newClockOut!.minute);
    }

    try {
      await widget.staffService.regularizeRecord(
        docId: widget.docId,
        managerId: widget.managerEmail,
        reason: _reasonController.text.trim(),
        newClockIn: newCi,
        newClockOut: newCo,
        newStatus: _newStatus,
        newNote: _noteController.text.trim().isNotEmpty
            ? _noteController.text.trim()
            : null,
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Record regularized'),
            backgroundColor: Color(0xFF14B8A6)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ci = widget.record['clockIn'] as Timestamp?;
    final co = widget.record['clockOut'] as Timestamp?;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          const Icon(Icons.edit_note, color: Color(0xFF14B8A6)),
          const SizedBox(width: 8),
          Text(
              'Regularize — ${widget.record['staffName'] ?? 'Staff'}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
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
                initialValue: _validStatuses.contains(_newStatus)
                    ? _newStatus
                    : 'regularized',
                decoration: const InputDecoration(isDense: true),
                items: _validStatuses
                    .map((s) => DropdownMenuItem(
                          value: s,
                          child: Text(
                              _statusLabel[s] ?? s.toUpperCase(),
                              style: TextStyle(
                                  color: _statusColor[s],
                                  fontWeight: FontWeight.w700)),
                        ))
                    .toList(),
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
                                        ? TimeOfDay.fromDateTime(ci.toDate())
                                        : TimeOfDay.now()));
                            if (t != null) {
                              setState(() => _newClockIn = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            decoration: BoxDecoration(
                                border: Border.all(
                                    color: theme.dividerColor),
                                borderRadius:
                                    BorderRadius.circular(8)),
                            child: Row(children: [
                              const Icon(Icons.login_rounded,
                                  size: 16, color: Color(0xFF22C55E)),
                              const SizedBox(width: 8),
                              Text(
                                  _newClockIn?.format(context) ??
                                      (ci != null
                                          ? _fmtTime(ci.toDate())
                                          : 'Not set'),
                                  style: TextStyle(
                                      color: theme
                                          .textTheme.bodyLarge?.color)),
                            ]),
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
                                        ? TimeOfDay.fromDateTime(
                                            co.toDate())
                                        : TimeOfDay.now()));
                            if (t != null) {
                              setState(() => _newClockOut = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            decoration: BoxDecoration(
                                border: Border.all(
                                    color: theme.dividerColor),
                                borderRadius:
                                    BorderRadius.circular(8)),
                            child: Row(children: [
                              const Icon(Icons.logout_rounded,
                                  size: 16, color: Color(0xFFEF4444)),
                              const SizedBox(width: 8),
                              Text(
                                  _newClockOut?.format(context) ??
                                      (co != null
                                          ? _fmtTime(co.toDate())
                                          : 'Not set'),
                                  style: TextStyle(
                                      color: theme
                                          .textTheme.bodyLarge?.color)),
                            ]),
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
                    isDense: true),
                maxLines: 2,
              ),
              const SizedBox(height: 16),
              _label('Manager Note (optional)'),
              TextField(
                controller: _noteController,
                decoration:
                    const InputDecoration(isDense: true),
                maxLines: 2,
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: const Color(0xFF14B8A6).withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: const Color(0xFF14B8A6).withOpacity(0.2))),
                child: Row(children: [
                  const Icon(Icons.info_outline,
                      size: 14, color: Color(0xFF14B8A6)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'All changes are logged in an immutable audit trail for payroll compliance.',
                      style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF0F766E)),
                    ),
                  ),
                ]),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel',
                style: TextStyle(color: Colors.grey))),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF14B8A6),
              foregroundColor: Colors.white),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : const Text('SAVE CHANGES'),
        ),
      ],
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
                color: Colors.grey)),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// TAB 1 — HISTORY
// ─────────────────────────────────────────────────────────────────────────────

class _HistoryTab extends StatefulWidget {
  final Color primaryColor;
  final StaffService staffService;
  final String userEmail;
  final DateTime startDate, endDate;
  final String? statusFilter;
  final void Function(DateTime, DateTime) onDatesChanged;
  final void Function(String?) onStatusFilterChanged;
  final List<String> branchIds;
  final bool isSuperAdmin;

  const _HistoryTab({
    required this.historyStream,
    required this.primaryColor,
    required this.staffService,
    required this.userEmail,
    required this.startDate,
    required this.endDate,
    required this.statusFilter,
    required this.onDatesChanged,
    required this.onStatusFilterChanged,
    required this.branchIds,
    required this.isSuperAdmin,
  });

  final Stream<QuerySnapshot> historyStream;

  @override
  State<_HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<_HistoryTab> {
  String? _selectedBranchId;
  List<Map<String, dynamic>> _branches = [];

  @override
  void initState() {
    super.initState();
    if (widget.isSuperAdmin) _loadBranches();
  }

  Future<void> _loadBranches() async {
    final snap =
        await FirebaseFirestore.instance.collection('Branch').get();
    if (mounted) {
      setState(() {
        _branches = snap.docs
            .map((d) => {'id': d.id, 'name': d['name'] ?? d.id})
            .toList();
      });
    }
  }

  Stream<QuerySnapshot> get _effectiveStream {
    if (_selectedBranchId != null && _selectedBranchId!.isNotEmpty) {
      return widget.staffService.getAttendanceByDateRange(
        widget.startDate,
        widget.endDate,
        selectedBranchId: _selectedBranchId,
      );
    }
    return widget.historyStream;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Filters bar
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 16),
          child: Row(
            children: [
              // Date range picker
              _DateRangeButton(
                  start: widget.startDate,
                  end: widget.endDate,
                  primaryColor: widget.primaryColor,
                  onChanged: widget.onDatesChanged),
              const SizedBox(width: 12),
              // Status filter chip
              _StatusFilterChip(
                  selected: widget.statusFilter,
                  primaryColor: widget.primaryColor,
                  onChanged: widget.onStatusFilterChanged),
              const SizedBox(width: 12),
              // Branch selector (super admin with multiple branches only)
              if (widget.isSuperAdmin && _branches.length > 1)
                _BranchDropdown(
                  branches: _branches,
                  selected: _selectedBranchId,
                  primaryColor: widget.primaryColor,
                  onChanged: (v) => setState(() => _selectedBranchId = v),
                ),
              const Spacer(),
              // Record count badge
            ],
          ),
        ),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: _effectiveStream,
            builder: (context, snap) {
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              var docs = snap.data!.docs;
              var records = docs.map((d) {
                final data = d.data() as Map<String, dynamic>;
                return {...data, '_docId': d.id};
              }).toList();

              // Apply client-side status filter
              if (widget.statusFilter != null) {
                records = records
                    .where((r) => r['status'] == widget.statusFilter)
                    .toList();
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Summary bar
                  Padding(
                    padding:
                        const EdgeInsets.fromLTRB(32, 0, 32, 12),
                    child: Row(children: [
                      _summaryChip(
                          context,
                          '${records.length} records',
                          Icons.list_alt_rounded,
                          widget.primaryColor),
                      const SizedBox(width: 8),
                      _summaryChip(
                          context,
                          '${records.where((r) => r['status'] == 'late' || r['status'] == 'very_late').length} late',
                          Icons.timer_off_rounded,
                          const Color(0xFFF59E0B)),
                      const SizedBox(width: 8),
                      _summaryChip(
                          context,
                          '${records.where((r) => r['status'] == 'absent').length} absent',
                          Icons.person_off_rounded,
                          const Color(0xFFEF4444)),
                    ]),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding:
                          const EdgeInsets.fromLTRB(32, 0, 32, 32),
                      child: _AttendanceTable(
                        records: records,
                        primaryColor: widget.primaryColor,
                        staffService: widget.staffService,
                        managerEmail: widget.userEmail,
                        showDate: true,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _summaryChip(
      BuildContext context, String label, IconData icon, Color color) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
          color: color.withOpacity(0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(0.25))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 5),
        Text(label,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color)),
      ]),
    );
  }
}

/// Inline branch dropdown for super-admin branch switching in History tab.
class _BranchDropdown extends StatelessWidget {
  final List<Map<String, dynamic>> branches;
  final String? selected;
  final Color primaryColor;
  final void Function(String?) onChanged;

  const _BranchDropdown({
    required this.branches,
    required this.selected,
    required this.primaryColor,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopupMenuButton<String?>(
      onSelected: onChanged,
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(
            value: null, child: Text('All Branches')),
        ...branches.map((b) => PopupMenuItem<String?>(
              value: b['id'] as String,
              child: Text(b['name'] as String),
            )),
      ],
      child: Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(
              color: selected != null
                  ? primaryColor.withOpacity(0.5)
                  : theme.dividerColor),
          borderRadius: BorderRadius.circular(10),
          color: selected != null
              ? primaryColor.withOpacity(0.08)
              : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.business, size: 15, color: primaryColor),
          const SizedBox(width: 8),
          Text(
            selected != null
                ? (branches
                        .firstWhere((b) => b['id'] == selected,
                            orElse: () => {'name': selected!})
                        ['name'] as String)
                : 'All Branches',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: selected != null
                    ? primaryColor
                    : theme.textTheme.bodyLarge?.color),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.arrow_drop_down, size: 16, color: Colors.grey),
        ]),
      ),
    );
  }
}


class _DateRangeButton extends StatelessWidget {
  final DateTime start, end;
  final Color primaryColor;
  final void Function(DateTime, DateTime) onChanged;

  const _DateRangeButton({
    required this.start,
    required this.end,
    required this.primaryColor,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () async {
        final range = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2024),
          lastDate: DateTime.now().add(const Duration(days: 1)),
          initialDateRange: DateTimeRange(start: start, end: end),
          builder: (ctx, child) => Theme(
            data: Theme.of(ctx).copyWith(
                colorScheme: Theme.of(ctx)
                    .colorScheme
                    .copyWith(primary: primaryColor)),
            child: child!,
          ),
        );
        if (range != null) onChanged(range.start, range.end);
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(color: theme.dividerColor),
          borderRadius: BorderRadius.circular(10),
          color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.date_range, size: 16, color: primaryColor),
            const SizedBox(width: 8),
            Text(
              '${_fmtDate(start)} → ${_fmtDate(end)}',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: theme.textTheme.bodyLarge?.color),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusFilterChip extends StatelessWidget {
  final String? selected;
  final Color primaryColor;
  final void Function(String?) onChanged;

  const _StatusFilterChip({
    required this.selected,
    required this.primaryColor,
    required this.onChanged,
  });

  static const _options = [
    'present',
    'late',
    'very_late',
    'absent',
    'early_leave',
    'overtime',
    'partial_shift',
    'regularized',
    'unscheduled_present',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopupMenuButton<String?>(
      onSelected: onChanged,
      itemBuilder: (_) => [
        const PopupMenuItem(value: null, child: Text('All Statuses')),
        ..._options.map((s) => PopupMenuItem(
              value: s,
              child: Row(children: [
                Icon(_statusIcon[s] ?? Icons.circle,
                    size: 14, color: _statusColor[s] ?? Colors.grey),
                const SizedBox(width: 8),
                Text(_statusLabel[s] ?? s),
              ]),
            )),
      ],
      child: Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(
              color: selected != null
                  ? (_statusColor[selected!] ?? primaryColor).withOpacity(0.5)
                  : theme.dividerColor),
          borderRadius: BorderRadius.circular(10),
          color: selected != null
              ? (_statusColor[selected!] ?? primaryColor).withOpacity(0.08)
              : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
                selected != null
                    ? (_statusIcon[selected!] ?? Icons.filter_list)
                    : Icons.filter_list,
                size: 16,
                color: selected != null
                    ? (_statusColor[selected!] ?? primaryColor)
                    : primaryColor),
            const SizedBox(width: 8),
            Text(
                selected != null
                    ? (_statusLabel[selected!] ?? selected!)
                    : 'All Statuses',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: selected != null
                        ? _statusColor[selected!]
                        : Theme.of(context).textTheme.bodyLarge?.color)),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down, size: 16, color: Colors.grey),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TAB 2 — CONFIG / SETTINGS
// ─────────────────────────────────────────────────────────────────────────────

class _ConfigTab extends StatefulWidget {
  final Color primaryColor;
  const _ConfigTab({required this.primaryColor});

  @override
  State<_ConfigTab> createState() => _ConfigTabState();
}

class _ConfigTabState extends State<_ConfigTab> {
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
  void initState() {
    super.initState();
    _configService = context.read<AttendanceConfigService>();
    _loadFromService();
  }

  void _loadFromService() {
    final c = _configService;
    setState(() {
      _grace = c.gracePeriodMinutes;
      _earlyArrival = c.earlyArrivalMinutes;
      _overtimeTrigger = c.overtimeTriggerMinutes;
      _autoAbsent = c.autoAbsentAfterMinutes;
      _veryLate = c.veryLateThresholdMinutes;
      _allowUnscheduled = c.allowUnscheduled;
      _loading = false;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primaryColor = widget.primaryColor;

    if (_loading) return const Center(child: CircularProgressIndicator());

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 0, 32, 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Info card
          Container(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 28),
            decoration: BoxDecoration(
              color: primaryColor.withOpacity(0.06),
              borderRadius: BorderRadius.circular(16),
              border:
                  Border.all(color: primaryColor.withOpacity(0.2)),
            ),
            child: Row(
              children: [
                Icon(Icons.settings_suggest,
                    color: primaryColor, size: 24),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Attendance Thresholds',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                              color:
                                  theme.textTheme.bodyLarge?.color)),
                      const SizedBox(height: 4),
                      Text(
                          'Changes apply immediately to all future clock-in and clock-out events across all branches.',
                          style: TextStyle(
                              fontSize: 12, color: theme.hintColor)),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Settings
          _SettingsCard(
            title: 'Clock-In Rules',
            icon: Icons.login_rounded,
            primaryColor: primaryColor,
            children: [
              _SliderRow(
                label: 'Grace Period',
                value: _grace,
                min: 0,
                max: 30,
                unit: 'min',
                icon: Icons.timer,
                color: const Color(0xFF22C55E),
                hint:
                    'Clock-ins within this window after shift start are marked PRESENT.',
                onChanged: (v) => setState(() => _grace = v),
              ),
              const SizedBox(height: 20),
              _SliderRow(
                label: 'Early Arrival Window',
                value: _earlyArrival,
                min: 5,
                max: 60,
                unit: 'min',
                icon: Icons.access_time,
                color: const Color(0xFF3B82F6),
                hint:
                    'Clock-ins this many minutes BEFORE shift start are flagged EARLY.',
                onChanged: (v) => setState(() => _earlyArrival = v),
              ),
              const SizedBox(height: 20),
              _SliderRow(
                label: 'Very Late Threshold',
                value: _veryLate,
                min: 30,
                max: 180,
                unit: 'min',
                icon: Icons.warning_rounded,
                color: const Color(0xFFEF4444),
                hint:
                    'Clock-ins more than this many minutes late are marked VERY LATE.',
                onChanged: (v) => setState(() => _veryLate = v),
              ),
            ],
          ),

          const SizedBox(height: 20),

          _SettingsCard(
            title: 'Clock-Out Rules',
            icon: Icons.logout_rounded,
            primaryColor: primaryColor,
            children: [
              _SliderRow(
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

          _SettingsCard(
            title: 'Absence & Unscheduled',
            icon: Icons.person_off_rounded,
            primaryColor: primaryColor,
            children: [
              _SliderRow(
                label: 'Auto-Absent After',
                value: _autoAbsent,
                min: 15,
                max: 120,
                unit: 'min',
                icon: Icons.person_off_rounded,
                color: const Color(0xFFEF4444),
                hint:
                    'If no clock-in after this many minutes past shift start, employee is auto-marked ABSENT.',
                onChanged: (v) => setState(() => _autoAbsent = v),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Icon(Icons.help_rounded,
                              size: 18,
                              color: const Color(0xFFFCD34D)),
                          const SizedBox(width: 8),
                          Text('Allow Unscheduled Clock-Ins',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                  color: theme
                                      .textTheme.bodyLarge?.color)),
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
                    onChanged: (v) =>
                        setState(() => _allowUnscheduled = v),
                    activeThumbColor: primaryColor,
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
                textStyle: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w900),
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
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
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
                      color: theme.textTheme.bodySmall?.color
                          ?.withOpacity(0.6))),
            ],
          ),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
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
    final theme = Theme.of(context);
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
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: color.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color.withOpacity(0.3)),
              ),
              child: Text('$value $unit',
                  style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w900,
                      fontSize: 14)),
            ),
          ],
        ),
        Slider(
          value: value.toDouble(),
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min,
          activeColor: color,
          inactiveColor: color.withOpacity(0.15),
          onChanged: (v) => onChanged(v.round()),
        ),
        Text(hint,
            style: TextStyle(
                fontSize: 11, color: theme.hintColor, height: 1.3)),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// HELPERS
// ─────────────────────────────────────────────────────────────────────────────

String _fmtTime(DateTime dt) {
  final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
  final m = dt.minute.toString().padLeft(2, '0');
  final ampm = dt.hour >= 12 ? 'PM' : 'AM';
  return '$h:$m $ampm';
}

String _fmtDate(DateTime dt) =>
    '${dt.day}/${dt.month}/${dt.year}';
