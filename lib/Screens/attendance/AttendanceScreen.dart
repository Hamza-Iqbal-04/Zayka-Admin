import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AttendanceErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/staff/staff_service.dart';
import '../../services/staff/attendance_config_service.dart';
import '../../services/staff/attendance_action_guard.dart';
import '../../services/staff/attendance_read_model.dart';
import 'package:csv/csv.dart';
import 'package:file_saver/file_saver.dart';
import 'dart:typed_data';
import '../../Widgets/ExportReportDialog.dart';
import '../../services/staff/payroll_config_service.dart';
import '../../services/staff/leave_management_service.dart';
import '../../services/staff/hr_safety.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../Widgets/large_segmented_tabs.dart';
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
  'suspicious': Color(0xFFDC2626),
  'auto_closed': Color(0xFF7C3AED),
  // ── Leave statuses ──────────────────────────────────────────────────────
  // Sky-blue: paid leave approved by manager — no salary deduction
  'approved_leave': Color(0xFF0EA5E9),
  // Red: unpaid leave — daily rate deducted from pay
  'unpaid_leave': Color(0xFFDC2626),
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
  'suspicious': 'SUSPICIOUS',
  'auto_closed': 'AUTO CLOSED',
  // Leave statuses
  'approved_leave': 'ON LEAVE',
  'unpaid_leave': 'UNPAID LEAVE',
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
  'suspicious': Icons.report_problem_rounded,
  'auto_closed': Icons.lock_clock,
  // Leave statuses
  'approved_leave': Icons.event_available_rounded,
  'unpaid_leave': Icons.money_off_rounded,
};

class _AttendanceStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool showLoader;

  const _AttendanceStateView({
    required this.icon,
    required this.title,
    required this.message,
    this.showLoader = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: const Color(0xFF8AB4F8).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(icon, size: 36, color: const Color(0xFF8AB4F8)),
              ),
              const SizedBox(height: 20),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.hintColor,
                  height: 1.5,
                ),
              ),
              if (showLoader) ...[
                const SizedBox(height: 20),
                const CircularProgressIndicator(color: Color(0xFF8AB4F8)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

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
  bool _tabControllerActive = false;

  // Date range for History tab
  DateTime _historyStart =
      TimeUtils.nowQatar().subtract(const Duration(days: 6));
  DateTime _historyEnd = TimeUtils.nowQatar();
  String? _historyStatusFilter;

  // ── Stable broadcast stream controllers ───────────────────────────────────
  // These controllers are created once and live for the entire lifetime of this
  // State. StreamBuilders always listen to the same controller stream, which
  // means they never detach/re-attach. The *underlying* Firestore subscriptions
  // are individually tracked and cancelled before a new one starts, so old
  // listeners never accumulate — eliminating the asBroadcastStream() leak that
  // caused the infinite rebuild loop on long-open pages.
  final _todayCtrl = StreamController<QuerySnapshot>.broadcast();
  final _pendingCtrl = StreamController<QuerySnapshot>.broadcast();
  final _staleCtrl = StreamController<List<Map<String, dynamic>>>.broadcast();
  final _historyCtrl = StreamController<QuerySnapshot>.broadcast();

  // ── Active Firestore subscriptions (one per logical stream slot) ─────────
  StreamSubscription<QuerySnapshot>? _todaySub;
  StreamSubscription<QuerySnapshot>? _pendingSub;
  StreamSubscription<List<Map<String, dynamic>>>? _staleSub;
  StreamSubscription<QuerySnapshot>? _historySub;

  StaffService? _lastStreamService;
  List<String>? _lastRealtimeBranchIds;
  String? _lastRealtimeSelectedBranchId;
  List<String>? _lastHistoryBranchIds;
  String? _lastHistorySelectedBranchId;
  DateTime? _lastHistoryStart;
  DateTime? _lastHistoryEnd;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _tabControllerActive = true;
  }

  @override
  void dispose() {
    _tabControllerActive = false;
    _tabs.dispose();
    // Cancel all active Firestore subscriptions before closing controllers.
    // This is the critical cleanup that prevents listener accumulation.
    _todaySub?.cancel();
    _pendingSub?.cancel();
    _staleSub?.cancel();
    _historySub?.cancel();
    _todayCtrl.close();
    _pendingCtrl.close();
    _staleCtrl.close();
    _historyCtrl.close();
    super.dispose();
  }

  void _safeAnimateToTab(int index) {
    if (!mounted || !_tabControllerActive) return;
    if (index < 0 || index >= _tabs.length) return;
    _tabs.animateTo(index);
  }

  bool _hasValidBranchScope(List<String> filterBranchIds,
      List<String> allowedBranchIds, bool isSuperAdmin) {
    // EC-13: SuperAdmins don't have explicit branchIds — they see everything
    if (isSuperAdmin) return true;
    if (filterBranchIds.isEmpty) return false;
    return filterBranchIds.every(allowedBranchIds.contains);
  }

  void _handleHistoryDatesChanged(
      DateTime start,
      DateTime end,
      List<String> filterBranchIds,
      String? selectedBranchId,
      StaffService svc) {
    if (end.isBefore(start)) {
      showAttendanceErrorDialog(
        context,
        Exception('End date cannot be earlier than start date.'),
      );
      return;
    }

    // EC-14: Hard cap at 90 days — block query (not just warn) to prevent OOM
    if (end.difference(start).inDays > 90) {
      showAttendanceErrorDialog(
        context,
        Exception(
            'Maximum date range is 90 days. Please narrow your selection.'),
      );
      return; // Do NOT update the stream
    }

    setState(() {
      _historyStart = start;
      _historyEnd = end;
    });
  }

  void _updateStreams(List<String> filterBranchIds, String? selectedBranchId,
      StaffService svc) {
    final scopedBranchIds = _normalizeBranchIds(filterBranchIds);
    final scopedSelectedBranchId = _normalizeSelectedBranchId(selectedBranchId);
    final serviceChanged = !identical(_lastStreamService, svc);

    // Realtime streams: today, pending approvals, stale sessions
    final realtimeChanged = serviceChanged ||
        _todaySub == null ||
        _lastRealtimeSelectedBranchId != scopedSelectedBranchId ||
        !_sameBranchScope(_lastRealtimeBranchIds, scopedBranchIds);

    if (realtimeChanged) {
      // Cancel old subscriptions BEFORE starting new ones — this is the
      // critical step that prevents Firestore listener accumulation.
      _todaySub?.cancel();
      _todaySub = svc
          .getTodayAttendanceStream(
              selectedBranchId: scopedSelectedBranchId,
              branchIds: scopedBranchIds)
          .listen(_todayCtrl.add,
              onError: _todayCtrl.addError, cancelOnError: false);

      // One pending subscription fans out to both the Today tab inner
      // StreamBuilder AND the pending banner via the broadcast controller.
      _pendingSub?.cancel();
      _pendingSub = svc
          .getPendingApprovalsStream(
              selectedBranchId: scopedSelectedBranchId,
              branchIds: scopedBranchIds)
          .listen(_pendingCtrl.add,
              onError: _pendingCtrl.addError, cancelOnError: false);

      _staleSub?.cancel();
      _staleSub = svc
          .getStaleClockedInStream(
              selectedBranchId: scopedSelectedBranchId,
              branchIds: scopedBranchIds)
          .listen(_staleCtrl.add,
              onError: _staleCtrl.addError, cancelOnError: false);

      _lastRealtimeBranchIds = List<String>.from(scopedBranchIds);
      _lastRealtimeSelectedBranchId = scopedSelectedBranchId;
    }

    // History stream: date-range query — re-subscribe only when scope or dates change
    final historyChanged = serviceChanged ||
        _historySub == null ||
        _lastHistorySelectedBranchId != scopedSelectedBranchId ||
        !_sameBranchScope(_lastHistoryBranchIds, scopedBranchIds) ||
        !_sameCalendarDay(_lastHistoryStart, _historyStart) ||
        !_sameCalendarDay(_lastHistoryEnd, _historyEnd);

    if (historyChanged) {
      _historySub?.cancel();
      _historySub = svc
          .getAttendanceByDateRange(
            _historyStart,
            _historyEnd,
            selectedBranchId: scopedSelectedBranchId,
            branchIds: scopedBranchIds,
          )
          .listen(_historyCtrl.add,
              onError: _historyCtrl.addError, cancelOnError: false);

      _lastHistoryBranchIds = List<String>.from(scopedBranchIds);
      _lastHistorySelectedBranchId = scopedSelectedBranchId;
      _lastHistoryStart = _historyStart;
      _lastHistoryEnd = _historyEnd;
    }

    _lastStreamService = svc;
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final branchFilter = context.watch<BranchFilterService>();
    final staffService = context.read<StaffService>();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryColor =
        isDark ? theme.colorScheme.primary : theme.primaryColor;
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final hasValidBranchScope = _hasValidBranchScope(
        filterBranchIds, userScope.branchIds, userScope.isSuperAdmin);

    if (!HrSafety.attendanceOperational(features)) {
      return const _AttendanceStateView(
        icon: Icons.lock_clock_outlined,
        title: 'Attendance is unavailable',
        message:
            'Attendance is disabled for the current tier or configuration. Enable it in App Control to use this workspace.',
      );
    }

    if (!hasValidBranchScope) {
      return const _AttendanceStateView(
        icon: Icons.account_tree_outlined,
        title: 'No branch scope available',
        message:
            'Assign at least one branch, or reset the branch filter to continue reviewing attendance.',
      );
    }

    _updateStreams(
        filterBranchIds, branchFilter.selectedBranchId, staffService);

    // Streams are always available via the broadcast controllers —
    // individual StreamBuilders show their own loading state via
    // ConnectionState.waiting until the first Firestore event arrives.

    final colors = context.appColors;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    final largeWorkspace = ResponsiveHelper.isLargeWorkspace(context);

    return Container(
      color: colors.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Large screen: premium tab strip header ───────────────────────
          if (largeWorkspace)
            _AttendanceLargeTabStrip(
              controller: _tabs,
              onHelp: () => _showAttendanceHelp(context),
              horizontalPadding: horizontalPadding,
              pendingStream: _pendingCtrl.stream,
              filterBranchIds: filterBranchIds,
              primaryColor: primaryColor,
              onViewPending: () => _safeAnimateToTab(0),
            )
          else ...
          [
            // ── Mobile: pending banner + tab bar ──────────────────────────
            _PendingBanner(
              pendingStream: _pendingCtrl.stream,
              filterBranchIds: filterBranchIds,
              primaryColor: primaryColor,
              onViewPending: () => _safeAnimateToTab(0),
            ),
            QoreMobileTabBar(
              controller: _tabs,
              isScrollable: true,
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              tabs: const [
                Tab(text: 'Today'),
                Tab(text: 'History'),
                Tab(text: 'Leaves'),
                Tab(text: 'Settings'),
              ],
            ),
            const SizedBox(height: 8),
          ],

          if (branchFilter.selectedBranchId == null)
            _buildAllBranchesAlert(context),

          // ── Tab Views ────────────────────────────────────────────────────
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                // Tab 0: Today
                _TodayTab(
                  todayStream: _todayCtrl.stream,
                  pendingStream: _pendingCtrl.stream,
                  staleStream: _staleCtrl.stream,
                  filterBranchIds: filterBranchIds,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  userEmail: userScope.userEmail,
                ),
                // Tab 1: History
                _HistoryTab(
                  historyStream: _historyCtrl.stream,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  userEmail: userScope.userEmail,
                  startDate: _historyStart,
                  endDate: _historyEnd,
                  statusFilter: _historyStatusFilter,
                  branchIds: filterBranchIds,
                  isSuperAdmin: userScope.isSuperAdmin,
                  onDatesChanged: (start, end) => _handleHistoryDatesChanged(
                    start,
                    end,
                    filterBranchIds,
                    branchFilter.selectedBranchId,
                    staffService,
                  ),
                  onStatusFilterChanged: (s) =>
                      setState(() => _historyStatusFilter = s),
                ),
                // Tab 2: Leave Management
                _LeaveTab(
                  primaryColor: primaryColor,
                  branchIds: filterBranchIds,
                  managerEmail: userScope.userEmail,
                  isSuperAdmin: userScope.isSuperAdmin,
                ),
                // Tab 3: Config Settings
                _ConfigTab(primaryColor: primaryColor),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllBranchesAlert(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    return Container(
      width: double.infinity,
      margin: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B).withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFF59E0B).withOpacity(0.3)),
      ),
      child: const Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706), size: 18),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'All Branches Selected. Operations and modifications are restricted; select a specific branch to make changes.',
              style: TextStyle(
                color: Color(0xFFB45309),
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showAttendanceHelp(BuildContext context) {
    final colors = context.appColors;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(children: [
          Icon(Icons.fingerprint_rounded, color: colors.primary),
          const SizedBox(width: 8),
          Text('Attendance Guide',
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: colors.textPrimary)),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _AttendanceHelpRow(
                icon: Icons.today_rounded,
                color: colors.primary,
                title: 'Today',
                desc:
                    'Live attendance dashboard — view clock-ins, approve unscheduled arrivals, and resolve stale sessions.'),
            const SizedBox(height: 12),
            _AttendanceHelpRow(
                icon: Icons.history_rounded,
                color: colors.info,
                title: 'History',
                desc:
                    'Browse past attendance records by date range, filter by employee or status, and export CSV or PDF reports.'),
            const SizedBox(height: 12),
            _AttendanceHelpRow(
                icon: Icons.event_note_rounded,
                color: colors.success,
                title: 'Leaves',
                desc:
                    'Review and approve leave requests, configure leave types, and track balances per employee.'),
            const SizedBox(height: 12),
            _AttendanceHelpRow(
                icon: Icons.tune_rounded,
                color: colors.warning,
                title: 'Settings',
                desc:
                    'Configure late thresholds, grace periods, auto-absent rules, and shift tolerance policies.'),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Got it')),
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
  final List<String> filterBranchIds;
  final Color primaryColor;
  final VoidCallback onViewPending;

  const _PendingBanner({
    required this.pendingStream,
    required this.filterBranchIds,
    required this.primaryColor,
    required this.onViewPending,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: pendingStream,
      builder: (context, snap) {
        if (snap.hasError) return const SizedBox.shrink();
        if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
          return Container(
            margin: const EdgeInsets.fromLTRB(32, 0, 32, 16),
            height: 56,
            decoration: BoxDecoration(
              color: primaryColor.withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
            ),
          );
        }
        final count = snap.data == null
            ? 0
            : _recordsFromSnapshot(snap.data!, filterBranchIds).length;
        if (count == 0) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.fromLTRB(32, 0, 32, 16),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFFCD34D).withOpacity(0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFFCD34D).withOpacity(0.4)),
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
  final List<String> filterBranchIds;
  final Color primaryColor;
  final StaffService staffService;
  final String userEmail;

  const _TodayTab({
    required this.todayStream,
    required this.pendingStream,
    required this.staleStream,
    required this.filterBranchIds,
    required this.primaryColor,
    required this.staffService,
    required this.userEmail,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: todayStream,
      builder: (context, snap) {
        if (snap.hasError) {
          return _AttendanceStateView(
            icon: Icons.error_outline,
            title: 'Unable to load today\'s attendance',
            message:
                'This attendance section could not refresh safely. Please retry or refresh the page.',
          );
        }
        if (!snap.hasData) {
          return const _AttendanceStateView(
            icon: Icons.fingerprint_outlined,
            title: 'Loading today\'s attendance',
            message:
                'Fetching live clock-in, stale session, and approval data.',
            showLoader: true,
          );
        }
        final records = _recordsFromSnapshot(snap.data!, filterBranchIds);

        // Compute KPI counts
        int present = 0, late = 0, absent = 0, pending = 0, overtime = 0;
        for (final r in records) {
          final s = r['status'] as String? ?? '';
          // approved_leave = paid leave → no deduction, count as present
          if (s == 'present' || s == 'early' || s == 'regularized' ||
              s == 'approved_leave') present++;
          if (s == 'late' || s == 'very_late' || s == 'partial_shift') late++;
          // unpaid_leave = salary deducted → count with absent
          if (s == 'absent' || s == 'unpaid_leave') absent++;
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
                  if (ps.hasError) {
                    return const SizedBox.shrink();
                  }
                  final pendingRecords = ps.data == null
                      ? <Map<String, dynamic>>[]
                      : _recordsFromSnapshot(ps.data!, filterBranchIds);
                  if (pendingRecords.isEmpty) return const SizedBox.shrink();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionHeader(context, 'PENDING APPROVALS',
                          Icons.pending_actions, const Color(0xFFFCD34D)),
                      const SizedBox(height: 12),
                      ...pendingRecords.map((data) {
                        return _PendingApprovalCard(
                          docId: data['_docId'] as String? ?? '',
                          data: data,
                          allowedBranchIds: filterBranchIds,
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
                filterBranchIds: filterBranchIds,
                staffService: staffService,
                managerEmail: userEmail,
                primaryColor: primaryColor,
              ),

              // Full attendance table
              _sectionHeader(context, 'ALL RECORDS TODAY',
                  Icons.list_alt_rounded, primaryColor),
              const SizedBox(height: 12),
              if (records.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(32),
                  decoration: BoxDecoration(
                    color: Colors.grey.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    children: [
                      Icon(Icons.event_busy,
                          size: 64, color: Colors.grey.shade400),
                      const SizedBox(height: 16),
                      Text('No attendance records today.',
                          style: TextStyle(
                              fontSize: 16,
                              color: Colors.grey.shade600,
                              fontWeight: FontWeight.bold)),
                    ],
                  ),
                )
              else
                _AttendanceTable(
                  records: records,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  managerEmail: userEmail,
                  allowedBranchIds: filterBranchIds,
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
    final items = [
      _kpi(context, 'Present', present.toString(), Icons.check_circle_rounded,
          const Color(0xFF22C55E)),
      _kpi(context, 'Late', late.toString(), Icons.timer_off_rounded,
          const Color(0xFFF59E0B)),
      _kpi(context, 'Absent', absent.toString(), Icons.person_off_rounded,
          const Color(0xFFEF4444)),
      _kpi(context, 'Overtime', overtime.toString(), Icons.more_time,
          const Color(0xFF8B5CF6)),
      _kpi(context, 'Pending', pending.toString(), Icons.pending_actions,
          const Color(0xFFFCD34D),
          highlight: pending > 0),
    ];

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 760) {
        final tileWidth = constraints.maxWidth < 420
            ? constraints.maxWidth
            : (constraints.maxWidth - 16) / 2;
        return Wrap(
          spacing: 16,
          runSpacing: 16,
          children: items
              .map((item) => SizedBox(width: tileWidth, child: item))
              .toList(),
        );
      }

      return Row(
        children: [
          for (int i = 0; i < items.length; i++) ...[
            Expanded(child: items[i]),
            if (i != items.length - 1) const SizedBox(width: 16),
          ],
        ],
      );
    });
  }

  Widget _kpi(BuildContext context, String label, String value, IconData icon,
      Color color,
      {bool highlight = false}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: highlight ? color.withValues(alpha: 0.5) : colors.border),
        boxShadow: highlight
            ? [
                BoxShadow(
                    color: color.withValues(alpha: 0.1),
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
                color: color.withValues(alpha: isDark ? 0.15 : 0.06), size: 44),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label.toUpperCase(),
                  style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0,
                      color: colors.textMuted)),
              const SizedBox(height: 6),
              Text(value,
                  style: TextStyle(
                      fontSize: 32, fontWeight: FontWeight.w900, color: color)),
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
  final List<String> allowedBranchIds;
  final StaffService staffService;
  final String managerEmail;
  final Color primaryColor;

  const _PendingApprovalCard({
    required this.docId,
    required this.data,
    required this.allowedBranchIds,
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
      await widget.staffService
          .approveUnscheduledArrival(widget.docId, widget.managerEmail);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Clock-in approved'),
            backgroundColor: Color(0xFF22C55E)));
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
      await widget.staffService
          .rejectUnscheduledArrival(widget.docId, widget.managerEmail);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Clock-in rejected'),
            backgroundColor: Colors.orange));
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
    final timeStr = clockIn != null ? _fmtTime(clockIn) : 'Unknown time';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFCD34D).withOpacity(0.4)),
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
                    style: TextStyle(fontSize: 11, color: theme.hintColor)),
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
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: _approve,
              style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF22C55E),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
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
  final List<String> filterBranchIds;
  final StaffService staffService;
  final String managerEmail;
  final Color primaryColor;

  const _StaleSessionsBanner({
    required this.staleStream,
    required this.filterBranchIds,
    required this.staffService,
    required this.managerEmail,
    required this.primaryColor,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: staleStream,
      builder: (context, snap) {
        if (snap.hasError) {
          return Container(
            margin: const EdgeInsets.only(bottom: 24),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFEF4444).withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
              border:
                  Border.all(color: const Color(0xFFEF4444).withOpacity(0.2)),
            ),
            child: const Text(
              'Stale session alerts are temporarily unavailable.',
              style: TextStyle(
                color: Color(0xFF991B1B),
                fontWeight: FontWeight.w700,
              ),
            ),
          );
        }
        final sessions = (snap.data ?? [])
            .where((record) => _recordMatchesBranches(record, filterBranchIds))
            .toList();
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
                        fontSize: 11, color: Color(0xFF7F1D1D), height: 1.4),
                  ),
                ),
              ]),
            ),
            // One card per stale session
            ...sessions.map((r) => _StaleSessionCard(
                  record: r,
                  staffService: staffService,
                  managerEmail: managerEmail,
                  allowedBranchIds: filterBranchIds,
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
  final List<String> allowedBranchIds;

  const _StaleSessionCard({
    required this.record,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
  });

  @override
  State<_StaleSessionCard> createState() => _StaleSessionCardState();
}

class _StaleSessionCardState extends State<_StaleSessionCard> {
  bool _closing = false;

  Future<void> _forceClose() async {
    if (_closing) return;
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
    final clockInStr = clockIn != null ? _fmtTime(clockIn) : '?';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFEF4444).withOpacity(0.3)),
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
              Text(
                  '$email  •  Session from $date  •  Clocked in at $clockInStr',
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
                textStyle:
                    const TextStyle(fontSize: 10, fontWeight: FontWeight.w900),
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
  final List<String> allowedBranchIds;
  final bool showDate;

  const _AttendanceTable({
    required this.records,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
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

    return LayoutBuilder(builder: (context, constraints) {
      final minTableWidth = showDate ? 980.0 : 860.0;
      final tableWidth = constraints.maxWidth < minTableWidth
          ? minTableWidth
          : constraints.maxWidth;

      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: tableWidth,
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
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
                      allowedBranchIds: allowedBranchIds,
                      showDate: showDate,
                    )),
              ],
            ),
          ),
        ),
      );
    });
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
              child: Text('EMPLOYEE', style: style.copyWith(color: hintColor))),
          if (showDate)
            Expanded(
                flex: 2,
                child: Text('DATE', style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('SHIFT', style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('CLOCK IN', style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child:
                  Text('CLOCK OUT', style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('HOURS', style: style.copyWith(color: hintColor))),
          Expanded(
              flex: 2,
              child: Text('STATUS', style: style.copyWith(color: hintColor))),
          const SizedBox(width: 80),
        ],
      ),
    );
  }
}

class _AttendanceRow extends StatefulWidget {
  final Map<String, dynamic> record;
  final Color primaryColor;
  final StaffService staffService;
  final String managerEmail;
  final List<String> allowedBranchIds;
  final bool showDate;

  const _AttendanceRow({
    required this.record,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
    this.showDate = false,
  });

  @override
  State<_AttendanceRow> createState() => _AttendanceRowState();
}

class _AttendanceRowState extends State<_AttendanceRow> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final name = widget.record['staffName'] as String? ?? 'Unknown';
    final email = widget.record['staffEmail'] as String? ?? '';
    final status = widget.record['status'] as String? ?? 'present';
    final clockIn = HrSafety.date(widget.record['clockIn']);
    final clockOut = HrSafety.date(widget.record['clockOut']);
    final scheduledStart = widget.record['scheduledStart'] as String? ?? '—';
    final scheduledEnd = widget.record['scheduledEnd'] as String? ?? '—';
    final lateMin = (widget.record['lateMinutes'] as num?)?.toInt() ?? 0;
    final earlyMin = (widget.record['earlyLeaveMinutes'] as num?)?.toInt() ?? 0;
    final overtimeMin = (widget.record['overtimeMinutes'] as num?)?.toInt() ?? 0;
    double totalH = 0.0;
    if (clockIn != null && clockOut != null) {
      totalH = clockOut.difference(clockIn).inSeconds / 3600.0;
      if (totalH < 0) totalH = 0.0;
    }
    final docId = widget.record['_docId'] as String? ?? '';

    final color = _statusColor[status] ?? Colors.grey;
    final label = _statusLabel[status] ?? status.toUpperCase();
    final icon = _statusIcon[status] ?? Icons.circle;

    final clockInStr = clockIn != null ? _fmtTime(clockIn) : '—';
    final clockOutStr = clockOut != null ? _fmtTime(clockOut) : '—';
    final totalStr = totalH > 0
        ? '${totalH.floor()}h ${((totalH % 1) * 60).round()}m'
        : clockIn != null
            ? 'Active'
            : '—';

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
                    color: widget.primaryColor.withOpacity(isDark ? 0.2 : 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: Text(
                      name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: isDark
                              ? widget.primaryColor.withOpacity(0.9)
                              : widget.primaryColor),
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
                          style:
                              TextStyle(fontSize: 10, color: theme.hintColor),
                          overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ]),
            ),
            // Date column (history tab only)
            if (widget.showDate)
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.record['date'] as String? ?? '—',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: theme.textTheme.bodyLarge?.color),
                    ),
                    Text(
                      _dayLabel(widget.record['date'] as String? ?? ''),
                      style: TextStyle(fontSize: 9, color: theme.hintColor),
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
                        style: TextStyle(fontSize: 10, color: theme.hintColor)),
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
                  if (_busy)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else if (docId.isNotEmpty) ...[
                    // Manual clock-in / clock-out
                    if (widget.record['clockIn'] != null &&
                        widget.record['clockOut'] == null &&
                        status != 'absent')
                      _actionBtn(
                        Icons.logout_rounded,
                        Colors.red,
                        'Clock Out',
                        () => _manualClockOut(context, docId, name),
                      ),
                    if (widget.record['clockIn'] == null)
                      _actionBtn(
                        Icons.login_rounded,
                        const Color(0xFF22C55E),
                        'Clock In',
                        () => _manualClockIn(context, widget.record),
                      ),
                    // Regularize
                    _actionBtn(
                      Icons.edit_note,
                      Colors.grey,
                      'Regularize',
                      () => _RegularizeDialog.show(
                        context,
                        docId,
                        widget.record,
                        widget.staffService,
                        widget.managerEmail,
                        widget.allowedBranchIds,
                      ),
                    ),
                    if (status == 'suspicious' || status == 'auto_closed') ...[
                      _actionBtn(
                        Icons.check_circle_outline,
                        const Color(0xFF22C55E),
                        'Approve Record',
                        () => _approveSuspicious(context, docId),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _approveSuspicious(BuildContext context, String docId) async {
    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: FirebaseFirestore.instance,
        docId: docId,
        actionLabel: 'approve suspicious attendance',
        branchIds: widget.allowedBranchIds,
        allowedStatuses: const {'suspicious', 'auto_closed'},
      );
      guard.throwIfBlocked();
      await widget.staffService.approveAttendanceRecord(
        docId,
        approvedBy: widget.managerEmail,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Record approved'),
            backgroundColor: Color(0xFF22C55E)));
      }
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    }
  }

  String _dayLabel(String dateStr) {
    if (dateStr.isEmpty) return '';
    try {
      final parts = dateStr.split('-');
      if (parts.length < 3) return '';
      final year = int.tryParse(parts[0]);
      final month = int.tryParse(parts[1]);
      final day = int.tryParse(parts[2]);
      if (year == null || month == null || day == null) return '';
      final dt = DateTime(year, month, day);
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
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: FirebaseFirestore.instance,
        docId: docId,
        actionLabel: 'manual clock out',
        branchIds: widget.allowedBranchIds,
        requireOpenSession: true,
      );
      guard.throwIfBlocked();
      await widget.staffService.clockOut(docId,
          notes: 'Manually clocked out by manager');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('✅ $name clocked out'),
            backgroundColor: const Color(0xFF22C55E)));
      }
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    }
  }

  Future<void> _manualClockIn(
      BuildContext context, Map<String, dynamic> r) async {
    try {
      await HrSafety.requireAttendanceEnabled(
        FirebaseFirestore.instance,
        action: 'manual clock in',
      );
      final docId = HrSafety.text(r['_docId']);
      if (docId.isNotEmpty) {
        final guard = await AttendanceActionGuard.validateLatestRecord(
          db: FirebaseFirestore.instance,
          docId: docId,
          actionLabel: 'manual clock in',
          branchIds: widget.allowedBranchIds,
          requireClockInMissing: true,
        );
        guard.throwIfBlocked();
      }
      await widget.staffService.clockIn(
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
        await showAttendanceErrorDialog(context, e);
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
  final List<String> allowedBranchIds;

  const _RegularizeDialog({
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
      List<String> allowedBranchIds) {
    showDialog(
      context: context,
      builder: (_) => _RegularizeDialog(
        docId: docId,
        record: record,
        staffService: svc,
        managerEmail: managerEmail,
        allowedBranchIds: allowedBranchIds,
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
  TimeOfDay? _newScheduledStart;
  TimeOfDay? _newScheduledEnd;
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
      _newScheduledStart = _timeOfDayFromClockString(sStr);
    }
    final eStr = widget.record['scheduledEnd'] as String?;
    if (eStr != null && eStr.isNotEmpty) {
      _newScheduledEnd = _timeOfDayFromClockString(eStr);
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
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Reason is required for regularization'),
          backgroundColor: Colors.orange));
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
      newCi = DateTime(baseDate.year, baseDate.month, baseDate.day,
          _newClockIn!.hour, _newClockIn!.minute);
    }
    if (_newClockOut != null) {
      final coBase = baseCo ?? newCi ?? now;
      newCo = DateTime(coBase.year, coBase.month, coBase.day,
          _newClockOut!.hour, _newClockOut!.minute);
    }

    if (newCi != null && newCo != null && newCo.isBefore(newCi)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Clock-Out time cannot be before Clock-In time'),
          backgroundColor: Colors.red));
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
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Record regularized'),
            backgroundColor: Color(0xFF14B8A6)));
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
          child: Text(_statusLabel[s] ?? s.toUpperCase(),
              style: TextStyle(
                  color: _statusColor[s], fontWeight: FontWeight.w700)),
        ),
      ),
    );

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          const Icon(Icons.edit_note, color: Color(0xFF14B8A6)),
          const SizedBox(width: 8),
          Text('Regularize — ${widget.record['staffName'] ?? 'Staff'}',
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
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
                                        : TimeOfDay.now()));
                            if (t != null) {
                              setState(() => _newClockIn = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            decoration: BoxDecoration(
                                border: Border.all(color: theme.dividerColor),
                                borderRadius: BorderRadius.circular(8)),
                            child: Row(children: [
                              const Icon(Icons.login_rounded,
                                  size: 16, color: Color(0xFF22C55E)),
                              const SizedBox(width: 8),
                              Text(
                                  _newClockIn?.format(context) ??
                                      (ci != null ? _fmtTime(ci) : 'Not set'),
                                  style: TextStyle(
                                      color: theme.textTheme.bodyLarge?.color)),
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
                                        ? TimeOfDay.fromDateTime(co)
                                        : TimeOfDay.now()));
                            if (t != null) {
                              setState(() => _newClockOut = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            decoration: BoxDecoration(
                                border: Border.all(color: theme.dividerColor),
                                borderRadius: BorderRadius.circular(8)),
                            child: Row(children: [
                              const Icon(Icons.logout_rounded,
                                  size: 16, color: Color(0xFFEF4444)),
                              const SizedBox(width: 8),
                              Text(
                                  _newClockOut?.format(context) ??
                                      (co != null ? _fmtTime(co) : 'Not set'),
                                  style: TextStyle(
                                      color: theme.textTheme.bodyLarge?.color)),
                            ]),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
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
                                    const TimeOfDay(hour: 9, minute: 0));
                            if (t != null) {
                              setState(() => _newScheduledStart = t);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            decoration: BoxDecoration(
                                border: Border.all(color: theme.dividerColor),
                                borderRadius: BorderRadius.circular(8)),
                            child: Row(children: [
                              const Icon(Icons.schedule,
                                  size: 16, color: Colors.blue),
                              const SizedBox(width: 8),
                              Text(
                                  _newScheduledStart?.format(context) ??
                                      'Not set',
                                  style: TextStyle(
                                      color: theme.textTheme.bodyLarge?.color)),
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
                        _label('Scheduled End'),
                        InkWell(
                          onTap: () async {
                            final t = await showTimePicker(
                                context: context,
                                initialTime: _newScheduledEnd ??
                                    const TimeOfDay(hour: 17, minute: 0));
                            if (t != null) setState(() => _newScheduledEnd = t);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            decoration: BoxDecoration(
                                border: Border.all(color: theme.dividerColor),
                                borderRadius: BorderRadius.circular(8)),
                            child: Row(children: [
                              const Icon(Icons.schedule,
                                  size: 16, color: Colors.blue),
                              const SizedBox(width: 8),
                              Text(
                                  _newScheduledEnd?.format(context) ??
                                      'Not set',
                                  style: TextStyle(
                                      color: theme.textTheme.bodyLarge?.color)),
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
                decoration: const InputDecoration(isDense: true),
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
                      style: TextStyle(fontSize: 11, color: Color(0xFF0F766E)),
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
            child: const Text('Cancel', style: TextStyle(color: Colors.grey))),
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
  bool _exportingCsv = false;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didUpdateWidget(covariant _HistoryTab oldWidget) {
    super.didUpdateWidget(oldWidget);
  }

  Stream<QuerySnapshot> get _effectiveStream {
    return widget.historyStream;
  }

  List<String> get _effectiveFilterBranchIds {
    return widget.branchIds;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Filters bar
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 16),
          child: LayoutBuilder(builder: (context, constraints) {
            final filterControls = <Widget>[
              _DateRangeButton(
                start: widget.startDate,
                end: widget.endDate,
                primaryColor: widget.primaryColor,
                onChanged: widget.onDatesChanged,
              ),
              const SizedBox(width: 12),
              _StatusFilterChip(
                selected: widget.statusFilter,
                primaryColor: widget.primaryColor,
                onChanged: widget.onStatusFilterChanged,
              ),
            ];
            final exportControls = Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                IconButton(
                  icon: _exportingCsv
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download, color: Colors.green),
                  tooltip: 'Download CSV',
                  onPressed: _exportingCsv ? null : _downloadCsv,
                ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.picture_as_pdf, size: 16),
                  label: const Text('Export Report'),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: widget.primaryColor,
                      foregroundColor: Colors.white),
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (_) => const ExportReportDialog(
                        preSelectedSections: {
                          'staff_summary',
                          'payroll_summary'
                        },
                      ),
                    );
                  },
                ),
              ],
            );

            if (constraints.maxWidth < 760) {
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ...filterControls.where((w) => w is! SizedBox),
                  exportControls,
                ],
              );
            }

            return Row(
              children: [
                ...filterControls,
                const Spacer(),
                exportControls,
              ],
            );
          }),
        ),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: _effectiveStream,
            builder: (context, snap) {
              if (snap.hasError) {
                return const _AttendanceStateView(
                  icon: Icons.error_outline,
                  title: 'Unable to load attendance history',
                  message:
                      'The selected attendance history could not be loaded. Please retry or refresh the page.',
                );
              }
              if (!snap.hasData) {
                return const _AttendanceStateView(
                  icon: Icons.history_rounded,
                  title: 'Loading attendance history',
                  message:
                      'Bringing in the selected date range and status filters.',
                  showLoader: true,
                );
              }
              var records =
                  _recordsFromSnapshot(snap.data!, _effectiveFilterBranchIds);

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
                    padding: const EdgeInsets.fromLTRB(32, 0, 32, 12),
                    child: Row(children: [
                      _summaryChip(context, '${records.length} records',
                          Icons.list_alt_rounded, widget.primaryColor),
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
                      padding: const EdgeInsets.fromLTRB(32, 0, 32, 32),
                      child: _AttendanceTable(
                        records: records,
                        primaryColor: widget.primaryColor,
                        staffService: widget.staffService,
                        managerEmail: widget.userEmail,
                        allowedBranchIds: _effectiveFilterBranchIds,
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

  Future<void> _downloadCsv() async {
    if (_exportingCsv) return;
    setState(() => _exportingCsv = true);
    try {
      final snap = await widget.historyStream.first;
      if (snap.docs.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No attendance records to export.')),
          );
        }
        return;
      }

      final records = _recordsFromSnapshot(snap, _effectiveFilterBranchIds);
      if (widget.statusFilter != null) {
        records.removeWhere((r) => r['status'] != widget.statusFilter);
      }

      final rows = <List<dynamic>>[
        [
          'Staff Name',
          'Email',
          'Date',
          'Scheduled Start',
          'Scheduled End',
          'Clock In',
          'Clock Out',
          'Status',
          'Total Hours',
          'Late Minutes',
          'Overtime Minutes'
        ],
      ];

      for (final r in records) {
        final ci = HrSafety.date(r['clockIn']);
        final co = HrSafety.date(r['clockOut']);
        double calcHours = 0.0;
        if (ci != null && co != null) {
          calcHours = co.difference(ci).inSeconds / 3600.0;
          if (calcHours < 0) calcHours = 0.0;
        }

        rows.add([
          HrSafety.text(r['staffName']),
          HrSafety.text(r['staffEmail']),
          HrSafety.text(r['date']),
          HrSafety.text(r['scheduledStart']),
          HrSafety.text(r['scheduledEnd']),
          ci != null ? _fmtTime(TimeUtils.getRestaurantTime(ci)) : '',
          co != null ? _fmtTime(TimeUtils.getRestaurantTime(co)) : '',
          HrSafety.text(r['status']),
          calcHours,
          HrSafety.integer(r['lateMinutes']),
          HrSafety.integer(r['overtimeMinutes']),
        ]);
      }

      final csvData = const ListToCsvConverter().convert(rows);
      final bytes = Uint8List.fromList(csvData.codeUnits);
      await FileSaver.instance.saveFile(
        name:
            'attendance_history_${TimeUtils.nowQatar().millisecondsSinceEpoch}.csv',
        bytes: bytes,
        mimeType: MimeType.csv,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Attendance CSV is ready.'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
      }
    } catch (e) {
      debugPrint('Attendance CSV export failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content:
                Text('Attendance CSV could not be exported. Please retry.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingCsv = false);
    }
  }

  Widget _summaryChip(
      BuildContext context, String label, IconData icon, Color color) {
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
                fontSize: 11, fontWeight: FontWeight.w700, color: color)),
      ]),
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
          lastDate: TimeUtils.nowQatar(),
          initialDateRange: DateTimeRange(start: start, end: end),
          builder: (ctx, child) => Theme(
            data: Theme.of(ctx).copyWith(
                colorScheme:
                    Theme.of(ctx).colorScheme.copyWith(primary: primaryColor)),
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
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303134)
              : Colors.white,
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
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(
              color: selected != null
                  ? (_statusColor[selected!] ?? primaryColor)
                  : theme.dividerColor),
          borderRadius: BorderRadius.circular(10),
          color: selected != null
              ? (_statusColor[selected!] ?? primaryColor)
              : Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
                selected != null
                    ? (_statusIcon[selected!] ?? Icons.filter_list)
                    : Icons.filter_list,
                size: 16,
                color: selected != null ? Colors.white : primaryColor),
            const SizedBox(width: 8),
            Text(
                selected != null
                    ? (_statusLabel[selected!] ?? selected!)
                    : 'All Statuses',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: selected != null
                        ? Colors.white
                        : Theme.of(context).textTheme.bodyLarge?.color)),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down,
                size: 16, color: selected != null ? Colors.white : Colors.grey),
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
      _autoAbsent = c.autoAbsentAfterMinutes;
      _veryLate = c.veryLateThresholdMinutes;
      _allowUnscheduled = c.allowUnscheduled;
      _loading = false;
    });
  }

  Future<void> _save() async {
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
    final theme = Theme.of(context);
    final primaryColor = widget.primaryColor;

    if (_loading) return const Center(child: CircularProgressIndicator());

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 0, 32, 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Info card
          _RulesHealthCard(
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

          // Payroll Config Cross-reference
          Consumer<PayrollConfigService>(
            builder: (context, payrollConfig, _) {
              if (!payrollConfig.isLoaded) return const SizedBox.shrink();
              final configData = payrollConfig.getConfigForBranch(null);
              return Container(
                margin: const EdgeInsets.only(top: 28),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.amber.withOpacity(0.2)),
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
                              size: 18, color: const Color(0xFFFCD34D)),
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

class _RulesHealthCard extends StatelessWidget {
  final Color primaryColor;
  final int grace;
  final int earlyArrival;
  final int overtimeTrigger;
  final int autoAbsent;
  final int veryLate;
  final int maxHoursPerDay;
  final bool allowUnscheduled;
  final bool isLoaded;

  const _RulesHealthCard({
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
          color: color.withOpacity(0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.16)),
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
                  fontSize: 9,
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
        color: primaryColor.withOpacity(0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: primaryColor.withOpacity(0.2)),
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
                  color: color.withOpacity(0.12),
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
                          theme.textTheme.bodySmall?.color?.withOpacity(0.6))),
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
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: color.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color.withOpacity(0.3)),
              ),
              child: Text('$value $unit',
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.w900, fontSize: 14)),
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
            style:
                TextStyle(fontSize: 11, color: theme.hintColor, height: 1.3)),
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

String _fmtDate(DateTime dt) => '${dt.day}/${dt.month}/${dt.year}';

Stream<T> _shareAttendanceStream<T>(Stream<T> stream) {
  return stream.isBroadcast ? stream : stream.asBroadcastStream();
}

String? _normalizeSelectedBranchId(String? branchId) {
  final normalized = branchId?.trim() ?? '';
  return normalized.isEmpty ? null : normalized;
}

bool _sameCalendarDay(DateTime? a, DateTime b) {
  if (a == null) return false;
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

bool _sameBranchScope(List<String>? a, List<String> b) {
  if (a == null) return false;
  final normalizedA = _normalizeBranchIds(a);
  final normalizedB = _normalizeBranchIds(b);
  if (normalizedA.length != normalizedB.length) return false;
  for (var i = 0; i < normalizedA.length; i++) {
    if (normalizedA[i] != normalizedB[i]) return false;
  }
  return true;
}

List<String> _normalizeBranchIds(Iterable<dynamic> branchIds) {
  return branchIds
      .map((id) => id.toString().trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
}

bool _recordMatchesBranches(
  Map<String, dynamic> record,
  List<String> filterBranchIds,
) {
  return AttendanceRowModel.matchesBranches(record, filterBranchIds);
}

List<Map<String, dynamic>> _recordsFromSnapshot(
  QuerySnapshot snapshot,
  List<String> filterBranchIds,
) {
  return AttendanceRowModel.recordsFromSnapshot(snapshot, filterBranchIds);
}

TimeOfDay? _timeOfDayFromClockString(String value) {
  final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
  if (match == null) return null;
  final hour = int.tryParse(match.group(1)!);
  final minute = int.tryParse(match.group(2)!);
  if (hour == null || minute == null) return null;
  if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
  return TimeOfDay(hour: hour, minute: minute);
}

// ─────────────────────────────────────────────────────────────────────────────
// TAB 3 — LEAVE MANAGEMENT
// ─────────────────────────────────────────────────────────────────────────────

class _LeaveTab extends StatefulWidget {
  final Color primaryColor;
  final List<String> branchIds;
  final String managerEmail;
  final bool isSuperAdmin;

  const _LeaveTab({
    required this.primaryColor,
    required this.branchIds,
    required this.managerEmail,
    required this.isSuperAdmin,
  });

  @override
  State<_LeaveTab> createState() => _LeaveTabState();
}

class _LeaveTabState extends State<_LeaveTab> {
  final _leaveService = LeaveManagementService();
  // 0=Pending, 1=All Requests, 2=Submit
  int _subTab = 0;

  // Broadcast controllers — stable for the lifetime of this widget
  final _pendingLeavesCtrl = StreamController<List<LeaveRequest>>.broadcast();
  final _allLeavesCtrl = StreamController<List<LeaveRequest>>.broadcast();

  // Tracked subscriptions — cancelled and replaced when branch scope changes
  StreamSubscription<List<LeaveRequest>>? _pendingLeavesSub;
  StreamSubscription<List<LeaveRequest>>? _allLeavesSub;
  List<String>? _lastLeaveBranchIds;

  @override
  void didUpdateWidget(covariant _LeaveTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameBranchScope(oldWidget.branchIds, widget.branchIds)) {
      _lastLeaveBranchIds = null; // force re-subscription on next build
    }
  }

  @override
  void dispose() {
    _pendingLeavesSub?.cancel();
    _allLeavesSub?.cancel();
    _pendingLeavesCtrl.close();
    _allLeavesCtrl.close();
    super.dispose();
  }

  void _ensureLeaveStreams() {
    final branchIds = _normalizeBranchIds(widget.branchIds);
    if (_pendingLeavesSub != null &&
        _allLeavesSub != null &&
        _sameBranchScope(_lastLeaveBranchIds, branchIds)) {
      return;
    }

    _pendingLeavesSub?.cancel();
    _pendingLeavesSub = _leaveService
        .getPendingLeavesStream(branchIds: branchIds)
        .listen(_pendingLeavesCtrl.add,
            onError: _pendingLeavesCtrl.addError, cancelOnError: false);

    _allLeavesSub?.cancel();
    _allLeavesSub = _leaveService
        .getLeaveRequestsStream(branchIds: branchIds)
        .listen(_allLeavesCtrl.add,
            onError: _allLeavesCtrl.addError, cancelOnError: false);

    _lastLeaveBranchIds = List<String>.from(branchIds);
  }

  @override
  Widget build(BuildContext context) {
    final primary = widget.primaryColor;
    _ensureLeaveStreams();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Sub-tab bar
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 16),
          child: Wrap(
            spacing: 8,
            children: [
              _SubTabChip(
                  label: 'Pending',
                  icon: Icons.pending_actions,
                  selected: _subTab == 0,
                  color: primary,
                  onTap: () => setState(() => _subTab = 0)),
              _SubTabChip(
                  label: 'All Requests',
                  icon: Icons.list_alt,
                  selected: _subTab == 1,
                  color: primary,
                  onTap: () => setState(() => _subTab = 1)),
              _SubTabChip(
                  label: 'Submit Request',
                  icon: Icons.add_circle_outline,
                  selected: _subTab == 2,
                  color: primary,
                  onTap: () => setState(() => _subTab = 2)),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _subTab,
            children: [
              // Pending Requests
              _LeaveRequestList(
                stream: _pendingLeavesCtrl.stream,
                leaveService: _leaveService,
                managerEmail: widget.managerEmail,
                primaryColor: primary,
                showActions: true,
                emptyMessage: 'No pending leave requests.',
              ),
              // All Requests
              _LeaveRequestList(
                stream: _allLeavesCtrl.stream,
                leaveService: _leaveService,
                managerEmail: widget.managerEmail,
                primaryColor: primary,
                showActions: false,
                emptyMessage: 'No leave requests found.',
              ),
              // Submit Request
              _SubmitLeaveForm(
                branchIds: widget.branchIds,
                submitterEmail: widget.managerEmail,
                leaveService: _leaveService,
                primaryColor: primary,
                onSubmitted: () => setState(() => _subTab = 0),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SubTabChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final Color color;
  final VoidCallback onTap;

  const _SubTabChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? color : color.withOpacity(0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? color : color.withOpacity(0.2)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: selected ? Colors.white : color),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : color)),
        ]),
      ),
    );
  }
}

class _LeaveRequestList extends StatefulWidget {
  final Stream<List<LeaveRequest>> stream;
  final LeaveManagementService leaveService;
  final String managerEmail;
  final Color primaryColor;
  final bool showActions;
  final String emptyMessage;

  const _LeaveRequestList({
    required this.stream,
    required this.leaveService,
    required this.managerEmail,
    required this.primaryColor,
    required this.showActions,
    required this.emptyMessage,
  });

  @override
  State<_LeaveRequestList> createState() => _LeaveRequestListState();
}

class _LeaveRequestListState extends State<_LeaveRequestList> {
  final Set<String> _busyActions = <String>{};

  Color _statusColor(LeaveStatus s) {
    switch (s) {
      case LeaveStatus.pending:
        return const Color(0xFFF59E0B);
      case LeaveStatus.approved:
        return const Color(0xFF22C55E);
      case LeaveStatus.rejected:
        return const Color(0xFFEF4444);
      case LeaveStatus.cancelled:
        return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<LeaveRequest>>(
      stream: widget.stream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          debugPrint('Leave request stream failed: ${snapshot.error}');
          return _AttendanceStateView(
            icon: Icons.event_busy_rounded,
            title: 'Leave requests unavailable',
            message:
                'Leave requests could not refresh safely. Please retry or change filters.',
          );
        }
        final requests = snapshot.data ?? [];
        if (requests.isEmpty) {
          return Center(
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.event_available,
                  size: 48, color: widget.primaryColor.withOpacity(0.3)),
              const SizedBox(height: 12),
              Text(widget.emptyMessage,
                  style: TextStyle(color: Theme.of(context).hintColor)),
            ]),
          );
        }
        return Column(
          children: [
            ValueListenableBuilder<int>(
              valueListenable: widget.leaveService.malformedRowCount,
              builder: (context, malformedCount, _) {
                if (malformedCount <= 0) return const SizedBox.shrink();
                return Container(
                  margin: const EdgeInsets.fromLTRB(32, 0, 32, 12),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.amber.withOpacity(0.25)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.info_outline,
                          color: Colors.amber, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '$malformedCount leave record${malformedCount == 1 ? '' : 's'} could not be shown because the saved data is incomplete.',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(32, 0, 32, 32),
                itemCount: requests.length,
                itemBuilder: (_, i) {
                  final req = requests[i];
                  final sc = _statusColor(req.status);
                  final approveBusy =
                      _busyActions.contains('${req.id}:approve');
                  final rejectBusy = _busyActions.contains('${req.id}:reject');
                  final cancelBusy = _busyActions.contains('${req.id}:cancel');
                  final busy = approveBusy || rejectBusy || cancelBusy;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF303134)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: sc.withOpacity(0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: sc.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(req.status.key.toUpperCase(),
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900,
                                    color: sc)),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: widget.primaryColor.withOpacity(0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(req.leaveType.label,
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: widget.primaryColor)),
                          ),
                          if (!req.isPaid)
                            Container(
                              margin: const EdgeInsets.only(left: 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.red.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text('UNPAID',
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      color: Colors.red)),
                            ),
                          const Spacer(),
                          Text(
                              '${req.totalDays} day${req.totalDays != 1 ? 's' : ''}',
                              style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color)),
                        ]),
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(req.staffName,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15)),
                                Text(req.staffEmail,
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: Theme.of(context).hintColor)),
                              ])),
                          Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '${_fmtDate(req.startDate)} → ${_fmtDate(req.endDate)}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13),
                                ),
                                Text(
                                  'Requested ${_fmtDate(req.requestedAt)}',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Theme.of(context).hintColor),
                                ),
                              ]),
                        ]),
                        if (req.reason.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            req.reason,
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                                height: 1.4),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        if (widget.showActions &&
                            req.status == LeaveStatus.pending) ...[
                          const SizedBox(height: 12),
                          const Divider(),
                          const SizedBox(height: 8),
                          Row(children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                icon: rejectBusy
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      )
                                    : const Icon(Icons.close, size: 14),
                                label:
                                    Text(rejectBusy ? 'REJECTING' : 'REJECT'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.red,
                                  side: const BorderSide(color: Colors.red),
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 10),
                                ),
                                onPressed: busy
                                    ? null
                                    : () => _showRejectDialog(context, req),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton.icon(
                                icon: approveBusy
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white),
                                      )
                                    : const Icon(Icons.check, size: 14),
                                label:
                                    Text(approveBusy ? 'APPROVING' : 'APPROVE'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF22C55E),
                                  foregroundColor: Colors.white,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 10),
                                ),
                                onPressed: busy
                                    ? null
                                    : () => _approveRequest(context, req),
                              ),
                            ),
                          ]),
                        ],
                        if (!widget.showActions &&
                            (req.status == LeaveStatus.pending ||
                                req.status == LeaveStatus.approved)) ...[
                          const SizedBox(height: 12),
                          const Divider(),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton.icon(
                              icon: cancelBusy
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : const Icon(Icons.event_busy_rounded,
                                      size: 14),
                              label: Text(
                                  cancelBusy ? 'CANCELLING' : 'CANCEL LEAVE'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.orange,
                                side: const BorderSide(color: Colors.orange),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                              ),
                              onPressed: busy
                                  ? null
                                  : () => _showCancelDialog(context, req),
                            ),
                          ),
                        ],
                        if (req.reviewNote != null &&
                            req.reviewNote!.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: sc.withOpacity(0.06),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Note: ${req.reviewNote}',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: sc,
                                  fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _approveRequest(BuildContext context, LeaveRequest req) async {
    final key = '${req.id}:approve';
    if (_busyActions.contains(key)) return;
    setState(() => _busyActions.add(key));
    try {
      final guard = await AttendanceActionGuard.validateLatestLeaveRequest(
        db: FirebaseFirestore.instance,
        requestId: req.id,
        actionLabel: 'approve leave',
        allowedStatuses: const {'pending'},
        blockIfAttendancePayrollLocked: true,
      );
      guard.throwIfBlocked();
      await widget.leaveService.approveLeave(
        requestId: req.id,
        reviewedBy: widget.managerEmail,
        operationId: 'approve_leave_${req.id}_${widget.managerEmail}',
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Leave approved and attendance records created'),
            backgroundColor: Color(0xFF22C55E)));
      }
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(
          context,
          Exception(AttendanceActionGuard.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _busyActions.remove(key));
    }
  }

  void _showRejectDialog(BuildContext context, LeaveRequest req) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reject Leave Request'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
              labelText: 'Reason for rejection (required)',
              border: OutlineInputBorder()),
          maxLines: 3,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () async {
              if (ctrl.text.trim().isEmpty) return;
              final key = '${req.id}:reject';
              if (_busyActions.contains(key)) return;
              setState(() => _busyActions.add(key));
              try {
                final guard =
                    await AttendanceActionGuard.validateLatestLeaveRequest(
                  db: FirebaseFirestore.instance,
                  requestId: req.id,
                  actionLabel: 'reject leave',
                  allowedStatuses: const {'pending'},
                );
                guard.throwIfBlocked();
                await widget.leaveService.rejectLeave(
                    requestId: req.id,
                    reviewedBy: widget.managerEmail,
                    reviewNote: ctrl.text.trim(),
                    operationId:
                        'reject_leave_${req.id}_${widget.managerEmail}');
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('Leave rejected'),
                      backgroundColor: Colors.orange));
                }
              } catch (e) {
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) {
                  await showAttendanceErrorDialog(
                    context,
                    Exception(AttendanceActionGuard.friendlyError(e)),
                  );
                }
              } finally {
                if (mounted) setState(() => _busyActions.remove(key));
              }
            },
            child: const Text('REJECT', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _showCancelDialog(BuildContext context, LeaveRequest req) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Leave Request'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Reason for cancellation (optional)',
            border: OutlineInputBorder(),
          ),
          maxLines: 3,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Keep'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            onPressed: () async {
              Navigator.pop(ctx);
              await _cancelRequest(context, req, ctrl.text.trim());
            },
            child: const Text('CANCEL LEAVE',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Future<void> _cancelRequest(
    BuildContext context,
    LeaveRequest req,
    String reason,
  ) async {
    final key = '${req.id}:cancel';
    if (_busyActions.contains(key)) return;
    setState(() => _busyActions.add(key));
    try {
      final guard = await AttendanceActionGuard.validateLatestLeaveRequest(
        db: FirebaseFirestore.instance,
        requestId: req.id,
        actionLabel: 'cancel leave',
        allowedStatuses: const {'pending', 'approved'},
        blockIfAttendancePayrollLocked: true,
      );
      guard.throwIfBlocked();
      await widget.leaveService.cancelLeave(
        requestId: req.id,
        cancelledBy: widget.managerEmail,
        reason: reason,
        operationId: 'cancel_leave_${req.id}_${widget.managerEmail}',
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Leave cancelled safely'),
          backgroundColor: Colors.orange,
        ));
      }
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(
          context,
          Exception(AttendanceActionGuard.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _busyActions.remove(key));
    }
  }
}

class _SubmitLeaveForm extends StatefulWidget {
  final List<String> branchIds;
  final String submitterEmail;
  final LeaveManagementService leaveService;
  final Color primaryColor;
  final VoidCallback onSubmitted;

  const _SubmitLeaveForm({
    required this.branchIds,
    required this.submitterEmail,
    required this.leaveService,
    required this.primaryColor,
    required this.onSubmitted,
  });

  @override
  State<_SubmitLeaveForm> createState() => _SubmitLeaveFormState();
}

class _SubmitLeaveFormState extends State<_SubmitLeaveForm> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  late final Stream<QuerySnapshot> _activeStaffStream;
  LeaveType _leaveType = LeaveType.annual;
  bool _isPaid = true;
  DateTime _startDate = TimeUtils.nowQatar();
  DateTime _endDate = TimeUtils.nowQatar().add(const Duration(days: 1));
  bool _saving = false;
  String? _staffId;

  List<int> _weekendDays = const [DateTime.friday, DateTime.saturday];
  LeaveBalance? _leaveBalance;
  bool _loadingBalance = false;
  int? _lastFetchedYear;
  String? _lastFetchedStaffId;

  @override
  void initState() {
    super.initState();
    _activeStaffStream = _shareAttendanceStream(FirebaseFirestore.instance
        .collection('staff')
        .where('isActive', isEqualTo: true)
        .orderBy('name')
        .snapshots());
    _loadWeekendDays();
  }

  @override
  void didUpdateWidget(covariant _SubmitLeaveForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameBranchScope(oldWidget.branchIds, widget.branchIds)) {
      _loadWeekendDays();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  void _loadWeekendDays() async {
    final configDoc = widget.branchIds.isNotEmpty ? widget.branchIds.first : 'default';
    try {
      var doc = await FirebaseFirestore.instance
          .collection('payroll_config')
          .doc(configDoc)
          .get();
      if (!doc.exists && configDoc != 'default') {
        doc = await FirebaseFirestore.instance
            .collection('payroll_config')
            .doc('default')
            .get();
      }
      if (doc.exists) {
        final data = doc.data();
        if (data != null && data['weekend_days'] is List) {
          if (mounted) {
            setState(() {
              _weekendDays = (data['weekend_days'] as List)
                  .map((e) => (e as num).toInt())
                  .toList();
              _lastFetchedStaffId = null; // force refetch balance
              _lastFetchedYear = null;
              _fetchBalance();
            });
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to load weekend days: $e');
    }
  }

  Future<void> _fetchBalance() async {
    final sid = _staffId;
    final year = _startDate.year;
    if (sid == null) {
      setState(() {
        _leaveBalance = null;
        _loadingBalance = false;
      });
      return;
    }
    if (_lastFetchedStaffId == sid && _lastFetchedYear == year) {
      return; // Already fetched/fetching
    }

    setState(() {
      _loadingBalance = true;
    });
    try {
      final balance = await widget.leaveService.getStaffLeaveBalance(
        sid,
        year,
        weekendDays: _weekendDays,
      );
      if (mounted && _staffId == sid && _startDate.year == year) {
        setState(() {
          _lastFetchedStaffId = sid;
          _lastFetchedYear = year;
          _leaveBalance = balance;
          _loadingBalance = false;
        });
      }
    } catch (e) {
      if (mounted && _staffId == sid && _startDate.year == year) {
        setState(() {
          _lastFetchedStaffId = null;
          _lastFetchedYear = null;
          _loadingBalance = false;
        });
      }
    }
  }

  int get _workingDays {
    int count = 0;
    var current = DateTime(_startDate.year, _startDate.month, _startDate.day);
    final last = DateTime(_endDate.year, _endDate.month, _endDate.day);
    while (!current.isAfter(last)) {
      if (!_weekendDays.contains(current.weekday)) {
        count++;
      }
      current = current.isUtc
          ? DateTime.utc(current.year, current.month, current.day + 1)
          : DateTime(current.year, current.month, current.day + 1);
    }
    return count;
  }

  void _selectStartDate() async {
    final d = await showDatePicker(
        context: context,
        initialDate: _startDate,
        firstDate: DateTime(2024),
        lastDate: TimeUtils.nowQatar().add(const Duration(days: 365)));
    if (d != null) {
      setState(() {
        _startDate = d;
        if (_endDate.isBefore(_startDate)) {
          _endDate = _startDate.add(const Duration(days: 1));
        }
      });
      _fetchBalance();
    }
  }

  void _selectEndDate() async {
    final d = await showDatePicker(
        context: context,
        initialDate: _endDate.isBefore(_startDate) ? _startDate.add(const Duration(days: 1)) : _endDate,
        firstDate: _startDate,
        lastDate: _startDate.add(const Duration(days: 365)));
    if (d != null) {
      setState(() {
        _endDate = d;
      });
    }
  }

  Widget _buildBalancePreview(ThemeData theme) {
    if (_staffId == null) return const SizedBox.shrink();
    if (_loadingBalance) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(widget.primaryColor),
            ),
          ),
        ),
      );
    }
    final bal = _leaveBalance;
    if (bal == null) return const SizedBox.shrink();

    final isDark = theme.brightness == Brightness.dark;

    Widget cell(String title, int count, Color color) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            color: color.withOpacity(0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withOpacity(0.2)),
          ),
          child: Column(
            children: [
              Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  color: color,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$count day${count != 1 ? 's' : ''}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF28292B) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.dividerColor.withOpacity(0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.pie_chart_outline_rounded, size: 16, color: widget.primaryColor),
              const SizedBox(width: 8),
              Text(
                'LEAVE BALANCE SUMMARY (${_startDate.year})',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.0,
                  color: theme.hintColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              cell('Annual', bal.annualUsed, Colors.blue),
              const SizedBox(width: 8),
              cell('Sick', bal.sickUsed, Colors.orange),
              const SizedBox(width: 8),
              cell('Unpaid', bal.unpaidUsed, Colors.red),
              const SizedBox(width: 8),
              cell('Emergency', bal.emergencyUsed, Colors.teal),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Total Approved: ${bal.totalApproved} days',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: theme.hintColor,
                ),
              ),
              if (bal.totalPending > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${bal.totalPending} pending request${bal.totalPending != 1 ? 's' : ''}',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Colors.orange,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDurationIndicator(ThemeData theme) {
    final days = _workingDays;
    final isDark = theme.brightness == Brightness.dark;
    
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: widget.primaryColor.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: widget.primaryColor.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.timelapse_rounded, color: widget.primaryColor, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Calculated Duration: $days working day${days != 1 ? 's' : ''}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Excludes weekend days configured for this branch/default.',
                  style: TextStyle(
                    fontSize: 10,
                    color: theme.hintColor,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    final finalStaffId = _staffId ?? _emailCtrl.text.trim();
    final finalStaffName = _nameCtrl.text.trim();
    final finalStaffEmail = _emailCtrl.text.trim();

    if (finalStaffName.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Staff name is required'),
          backgroundColor: Colors.orange));
      return;
    }
    if (_reasonCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Reason/Notes are required'),
          backgroundColor: Colors.orange));
      return;
    }
    if (_endDate.isBefore(_startDate)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('End date cannot be before start date'),
          backgroundColor: Colors.orange));
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.leaveService.submitLeaveRequest(
        staffId: finalStaffId.isNotEmpty ? finalStaffId : finalStaffName,
        staffName: finalStaffName,
        staffEmail: finalStaffEmail,
        branchIds: widget.branchIds,
        startDate: _startDate,
        endDate: _endDate,
        leaveType: _leaveType,
        reason: _reasonCtrl.text.trim(),
        isPaid: _isPaid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Leave request submitted'),
            backgroundColor: Color(0xFF22C55E)));
        _nameCtrl.clear();
        _emailCtrl.clear();
        _reasonCtrl.clear();
        setState(() {
          _staffId = null;
          _leaveBalance = null;
          _lastFetchedStaffId = null;
          _lastFetchedYear = null;
        });
        widget.onSubmitted();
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
    final isDark = theme.brightness == Brightness.dark;
    final primary = widget.primaryColor;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 0, 32, 48),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF303134) : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.dividerColor),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('SUBMIT LEAVE REQUEST',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: theme.hintColor)),
            const SizedBox(height: 20),

            // Staff lookup
            StreamBuilder<QuerySnapshot>(
              stream: _activeStaffStream,
              builder: (ctx, snap) {
                if (snap.hasError) {
                  debugPrint('Error loading staff dropdown: ${snap.error}');
                  return DropdownButtonFormField<String>(
                    decoration: const InputDecoration(
                      labelText: 'Select Staff Member',
                      border: OutlineInputBorder(),
                    ),
                    items: const [],
                    onChanged: null,
                    hint: Text('Error: ${snap.error}'),
                  );
                }

                if (snap.connectionState == ConnectionState.waiting && snap.data == null) {
                  return DropdownButtonFormField<String>(
                    decoration: const InputDecoration(
                      labelText: 'Select Staff Member',
                      border: OutlineInputBorder(),
                      prefixIcon: SizedBox(
                        width: 20,
                        height: 20,
                        child: Padding(
                          padding: EdgeInsets.all(12.0),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    ),
                    items: const [],
                    onChanged: null,
                    hint: const Text('Loading staff list...'),
                  );
                }

                final staffList = (snap.data?.docs ?? []).where((doc) {
                  final data = doc.data();
                  if (data is! Map<String, dynamic>) return false;
                  final isActive = data['isActive'] as bool? ?? false;
                  if (!isActive) return false;

                  final role = (data['role'] ?? '')
                      .toString()
                      .trim()
                      .toLowerCase()
                      .replaceAll(RegExp(r'[\s\-]+'), '_');
                  if (role == 'dev_admin' || role == 'devadmin') return false;

                  // Branch filtering
                  if (widget.branchIds.isNotEmpty) {
                    final staffBranches = (data['branchIds'] as List? ?? [])
                        .map((id) => id.toString().trim())
                        .where((id) => id.isNotEmpty)
                        .toSet();
                    final hasOverlap = widget.branchIds.any((bid) => staffBranches.contains(bid));
                    if (!hasOverlap) return false;
                  }

                  return true;
                }).toList();

                // If the selected staff is no longer in the filtered list (e.g. branch filter changed), clear the selection.
                if (_staffId != null && !staffList.any((doc) => doc.id == _staffId)) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      setState(() {
                        _staffId = null;
                        _nameCtrl.clear();
                        _emailCtrl.clear();
                      });
                      _fetchBalance();
                    }
                  });
                }

                if (staffList.isEmpty) {
                  return DropdownButtonFormField<String>(
                    decoration: const InputDecoration(
                      labelText: 'Select Staff Member',
                      border: OutlineInputBorder(),
                    ),
                    items: const [],
                    onChanged: null,
                    hint: Text(widget.branchIds.isEmpty 
                        ? 'No active staff found'
                        : 'No active staff in selected branch'),
                  );
                }

                final staffItems = SafeDropdown.uniqueItems(
                  staffList.map((doc) {
                    final d = doc.data() as Map<String, dynamic>;
                    final email = d['email'] != null ? ' (${d['email']})' : '';
                    return DropdownMenuItem<String>(
                      value: doc.id,
                      child: Text('${d['name'] ?? doc.id}$email'),
                    );
                  }),
                );

                return DropdownButtonFormField<String>(
                  decoration: const InputDecoration(
                    labelText: 'Select Staff Member',
                    border: OutlineInputBorder(),
                  ),
                  value: SafeDropdown.value(_staffId, staffItems),
                  items: staffItems,
                  onChanged: (v) {
                    if (v != null) {
                      final selectedDoc = staffList.firstWhere((doc) => doc.id == v);
                      final d = selectedDoc.data() as Map<String, dynamic>;
                      setState(() {
                        _staffId = v;
                        _nameCtrl.text = d['name'] ?? '';
                        _emailCtrl.text = d['email'] ?? '';
                      });
                      _fetchBalance();
                    } else {
                      setState(() {
                        _staffId = null;
                        _nameCtrl.clear();
                        _emailCtrl.clear();
                      });
                      _fetchBalance();
                    }
                  },
                );
              },
            ),
            const SizedBox(height: 16),

            _buildBalancePreview(theme),

            // Leave type & paid/unpaid
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<LeaveType>(
                  value: _leaveType,
                  decoration: const InputDecoration(
                      labelText: 'Leave Type', border: OutlineInputBorder()),
                  items: LeaveType.values
                      .map((t) =>
                          DropdownMenuItem(value: t, child: Text(t.label)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _leaveType = v;
                        _isPaid = v != LeaveType.unpaid;
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 16),
              Column(children: [
                Text('Paid Leave',
                    style: TextStyle(fontSize: 12, color: theme.hintColor)),
                Switch(
                    value: _isPaid,
                    onChanged: (v) => setState(() => _isPaid = v),
                    activeColor: primary),
              ]),
            ]),
            const SizedBox(height: 16),

            // Date range
            Row(children: [
              Expanded(
                child: InkWell(
                  onTap: _selectStartDate,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 14),
                    decoration: BoxDecoration(
                        border: Border.all(color: theme.dividerColor),
                        borderRadius: BorderRadius.circular(8)),
                    child: Row(children: [
                      Icon(Icons.calendar_today, size: 16, color: primary),
                      const SizedBox(width: 8),
                      Text('Start: ${_fmtDate(_startDate)}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: InkWell(
                  onTap: _selectEndDate,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 14),
                    decoration: BoxDecoration(
                        border: Border.all(color: theme.dividerColor),
                        borderRadius: BorderRadius.circular(8)),
                    child: Row(children: [
                      Icon(Icons.calendar_today, size: 16, color: primary),
                      const SizedBox(width: 8),
                      Text('End: ${_fmtDate(_endDate)}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
              ),
            ]),

            _buildDurationIndicator(theme),

            TextField(
              controller: _reasonCtrl,
              decoration: const InputDecoration(
                labelText: 'Reason / Notes (required)',
                border: OutlineInputBorder(),
                hintText: 'e.g. Medical appointment, family emergency',
              ),
              maxLines: 3,
            ),
            const SizedBox(height: 20),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving ? null : _submit,
                style: ElevatedButton.styleFrom(
                    backgroundColor: primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('SUBMIT LEAVE REQUEST',
                        style: TextStyle(fontWeight: FontWeight.w900)),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// LARGE SCREEN TAB STRIP — mirrors PayrollScreen's _PayrollLargeTabStrip
// ─────────────────────────────────────────────────────────────────────────────

class _AttendanceLargeTabStrip extends StatelessWidget {
  const _AttendanceLargeTabStrip({
    required this.controller,
    required this.onHelp,
    required this.horizontalPadding,
    required this.pendingStream,
    required this.filterBranchIds,
    required this.primaryColor,
    required this.onViewPending,
  });

  final TabController controller;
  final VoidCallback onHelp;
  final double horizontalPadding;
  final Stream<QuerySnapshot> pendingStream;
  final List<String> filterBranchIds;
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
          builder: (context, snap) {
            if (snap.hasError || snap.data == null) {
              return const SizedBox.shrink();
            }
            final count =
                _recordsFromSnapshot(snap.data!, filterBranchIds).length;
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
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ATTENDANCE HELP ROW — mirrors PayrollScreen's _HelpRow
// ─────────────────────────────────────────────────────────────────────────────

class _AttendanceHelpRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String desc;

  const _AttendanceHelpRow({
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
