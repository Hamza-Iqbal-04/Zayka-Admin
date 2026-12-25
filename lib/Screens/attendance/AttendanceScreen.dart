import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import '../../Widgets/AttendanceErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/staff/hr_safety.dart';
import '../../services/staff/staff_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import 'components/attendance_large_tab_strip.dart';
import 'components/attendance_state_view.dart';
import 'components/offline_attendance_banner.dart';
import 'helpers/attendance_helpers.dart';
import 'tabs/config_tab.dart';
import 'tabs/history_tab.dart';
import 'tabs/leave_tab.dart';
import 'tabs/today_tab.dart';

// ─────────────────────────────────────────────────────────────────────────────
// MAIN ATTENDANCE COORDINATOR SCREEN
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

  static DateTime _historyYesterday() {
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    return today.subtract(const Duration(days: 1));
  }

  // Date range for History tab (strictly up to yesterday — today's live ops are on Today tab)
  late DateTime _historyStart;
  late DateTime _historyEnd;
  String? _historyStatusFilter;

  // ── Stable broadcast / replay stream controllers ──────────────────────────
  // These controllers live for the lifetime of this State to prevent listener
  // churn and memory leaks while underlying Firestore subscriptions are recycled.
  final _todayCtrl = BehaviorSubject<QuerySnapshot>();
  final _pendingCtrl = BehaviorSubject<QuerySnapshot>();
  final _staleCtrl = BehaviorSubject<List<Map<String, dynamic>>>();
  final _historyCtrl = BehaviorSubject<QuerySnapshot>();

  // Active Firestore subscriptions (one per logical stream slot)
  StreamSubscription<QuerySnapshot>? _todaySub;
  StreamSubscription<QuerySnapshot>? _pendingSub;
  StreamSubscription<List<Map<String, dynamic>>>? _staleSub;
  StreamSubscription<QuerySnapshot>? _historySub;

  QuerySnapshot? _lastTodaySnapshot;
  QuerySnapshot? _lastPendingSnapshot;
  List<Map<String, dynamic>>? _lastStaleSnapshot;
  QuerySnapshot? _lastHistorySnapshot;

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
    _historyEnd = _historyYesterday();
    _historyStart = _historyEnd.subtract(const Duration(days: 6));
    _tabs = TabController(length: 4, vsync: this);
    _tabControllerActive = true;
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging && _tabs.index != 1) {
        // [PERF-01] Free up large history QuerySnapshot when switching away from history tab
        _lastHistorySnapshot = null;
      }
    });
  }

  @override
  void dispose() {
    _tabControllerActive = false;
    _tabs.dispose();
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
    final yesterday = _historyYesterday();
    if (end.isAfter(yesterday)) {
      end = yesterday;
    }
    if (start.isAfter(end)) {
      start = end;
    }

    if (end.difference(start).inDays > 90) {
      showAttendanceErrorDialog(
        context,
        Exception(
            'Maximum date range is 90 days. Please narrow your selection.'),
      );
      return;
    }

    setState(() {
      _historyStart = start;
      _historyEnd = end;
      if (_tabs.index == 1) {
        _lastHistorySnapshot = null;
      }
    });
  }

  void _updateStreams(List<String> filterBranchIds, String? selectedBranchId,
      StaffService svc) {
    final scopedBranchIds = normalizeBranchIds(filterBranchIds);
    final scopedSelectedBranchId = normalizeSelectedBranchId(selectedBranchId);
    final serviceChanged = !identical(_lastStreamService, svc);

    final realtimeChanged = serviceChanged ||
        _todaySub == null ||
        _lastRealtimeSelectedBranchId != scopedSelectedBranchId ||
        !sameBranchScope(_lastRealtimeBranchIds, scopedBranchIds);

    if (realtimeChanged) {
      _todaySub?.cancel();
      _todaySub = svc
          .getTodayAttendanceStream(
              selectedBranchId: scopedSelectedBranchId,
              branchIds: scopedBranchIds)
          .listen((data) {
            if (_todayCtrl.isClosed) return;
            _lastTodaySnapshot = data;
            _todayCtrl.add(data);
          }, onError: (Object err, StackTrace st) {
            if (!_todayCtrl.isClosed) _todayCtrl.addError(err, st);
          }, cancelOnError: false);

      _pendingSub?.cancel();
      _pendingSub = svc
          .getPendingApprovalsStream(
              selectedBranchId: scopedSelectedBranchId,
              branchIds: scopedBranchIds)
          .listen((data) {
            if (_pendingCtrl.isClosed) return;
            _lastPendingSnapshot = data;
            _pendingCtrl.add(data);
          }, onError: (Object err, StackTrace st) {
            if (!_pendingCtrl.isClosed) _pendingCtrl.addError(err, st);
          }, cancelOnError: false);

      _staleSub?.cancel();
      _staleSub = svc
          .getStaleClockedInStream(
              selectedBranchId: scopedSelectedBranchId,
              branchIds: scopedBranchIds)
          .listen((data) {
            if (_staleCtrl.isClosed) return;
            _lastStaleSnapshot = data;
            _staleCtrl.add(data);
          }, onError: (Object err, StackTrace st) {
            if (!_staleCtrl.isClosed) _staleCtrl.addError(err, st);
          }, cancelOnError: false);

      _lastRealtimeBranchIds = List<String>.from(scopedBranchIds);
      _lastRealtimeSelectedBranchId = scopedSelectedBranchId;
    }

    final historyChanged = serviceChanged ||
        _historySub == null ||
        _lastHistorySelectedBranchId != scopedSelectedBranchId ||
        !sameBranchScope(_lastHistoryBranchIds, scopedBranchIds) ||
        !sameCalendarDay(_lastHistoryStart, _historyStart) ||
        !sameCalendarDay(_lastHistoryEnd, _historyEnd);

    if (historyChanged) {
      _historySub?.cancel();
      if (_tabs.index == 1) {
        _lastHistorySnapshot = null;
      }
      _historySub = svc
          .getAttendanceByDateRange(
            _historyStart,
            _historyEnd,
            selectedBranchId: scopedSelectedBranchId,
            branchIds: scopedBranchIds,
          )
          .listen((data) {
            if (_historyCtrl.isClosed) return;
            _lastHistorySnapshot = data;
            _historyCtrl.add(data);
          }, onError: (Object err, StackTrace st) {
            if (!_historyCtrl.isClosed) _historyCtrl.addError(err, st);
          }, cancelOnError: false);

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
      return const AttendanceStateView(
        icon: Icons.lock_clock_outlined,
        title: 'Attendance is unavailable',
        message:
            'Attendance is disabled for the current tier or configuration. Enable it in App Control to use this workspace.',
      );
    }

    if (!hasValidBranchScope) {
      return const AttendanceStateView(
        icon: Icons.account_tree_outlined,
        title: 'No branch scope available',
        message:
            'Assign at least one branch, or reset the branch filter to continue reviewing attendance.',
      );
    }

    _updateStreams(
        filterBranchIds, branchFilter.selectedBranchId, staffService);

    final colors = context.appColors;
    final screenWidth = ResponsiveHelper.viewportSizeOf(context).width;
    final isCompact = screenWidth < 1100;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    final largeWorkspace = ResponsiveHelper.isLargeWorkspace(context);

    return Container(
      color: colors.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Offline banner notification
          OfflineAttendanceBanner(horizontalPadding: horizontalPadding),

          // Large screen: tab strip header
          if (largeWorkspace)
            AttendanceLargeTabStrip(
              controller: _tabs,
              onHelp: () => _showAttendanceHelp(context),
              horizontalPadding: horizontalPadding,
              pendingStream: _pendingCtrl.stream,
              initialPendingSnapshot: _lastPendingSnapshot,
              staleStream: _staleCtrl.stream,
              initialStaleSnapshot: _lastStaleSnapshot,
              filterBranchIds: filterBranchIds,
              isSuperAdmin: userScope.isSuperAdmin,
              primaryColor: primaryColor,
              onViewPending: () => _safeAnimateToTab(0),
            )
          else ...[
            PendingBanner(
              pendingStream: _pendingCtrl.stream,
              initialPendingSnapshot: _lastPendingSnapshot,
              filterBranchIds: filterBranchIds,
              isSuperAdmin: userScope.isSuperAdmin,
              primaryColor: primaryColor,
              onViewPending: () => _safeAnimateToTab(0),
              horizontalPadding: horizontalPadding,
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

          // Tab Views
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                TodayTab(
                  todayStream: _todayCtrl.stream,
                  pendingStream: _pendingCtrl.stream,
                  staleStream: _staleCtrl.stream,
                  initialTodaySnapshot: _lastTodaySnapshot,
                  initialPendingSnapshot: _lastPendingSnapshot,
                  initialStaleSnapshot: _lastStaleSnapshot,
                  filterBranchIds: filterBranchIds,
                  isSuperAdmin: userScope.isSuperAdmin,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  userEmail: userScope.userEmail,
                  horizontalPadding: horizontalPadding,
                ),
                HistoryTab(
                  historyStream: _historyCtrl.stream,
                  initialHistorySnapshot: _lastHistorySnapshot,
                  primaryColor: primaryColor,
                  staffService: staffService,
                  userEmail: userScope.userEmail,
                  startDate: _historyStart,
                  endDate: _historyEnd,
                  statusFilter: _historyStatusFilter,
                  branchIds: filterBranchIds,
                  isSuperAdmin: userScope.isSuperAdmin,
                  horizontalPadding: horizontalPadding,
                  onDatesChanged: (start, end) {
                    setState(() => _historyStatusFilter = null);
                    _handleHistoryDatesChanged(
                      start,
                      end,
                      filterBranchIds,
                      branchFilter.selectedBranchId,
                      staffService,
                    );
                  },
                  onStatusFilterChanged: (s) =>
                      setState(() => _historyStatusFilter = s),
                ),
                LeaveTab(
                  primaryColor: primaryColor,
                  branchIds: filterBranchIds,
                  managerEmail: userScope.userEmail,
                  isSuperAdmin: userScope.isSuperAdmin,
                  horizontalPadding: horizontalPadding,
                ),
                ConfigTab(
                  primaryColor: primaryColor,
                  horizontalPadding: horizontalPadding,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllBranchesAlert(BuildContext context) {
    final screenWidth = ResponsiveHelper.viewportSizeOf(context).width;
    final isCompact = screenWidth < 1100;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
    return Container(
      width: double.infinity,
      margin: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded,
              color: Color(0xFFD97706), size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'All Branches Selected. Operations and modifications are restricted; select a specific branch to make changes.',
              style: TextStyle(
                color: textColor,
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
            AttendanceHelpRow(
                icon: Icons.today_rounded,
                color: colors.primary,
                title: 'Today',
                desc:
                    'Live attendance dashboard — view clock-ins, approve unscheduled arrivals, and resolve stale sessions.'),
            const SizedBox(height: 12),
            AttendanceHelpRow(
                icon: Icons.history_rounded,
                color: colors.info,
                title: 'History',
                desc:
                    'Browse past attendance records by date range, filter by employee or status, and export CSV or PDF reports.'),
            const SizedBox(height: 12),
            AttendanceHelpRow(
                icon: Icons.event_note_rounded,
                color: colors.success,
                title: 'Leaves',
                desc:
                    'Review and approve leave requests, configure leave types, and track balances per employee.'),
            const SizedBox(height: 12),
            AttendanceHelpRow(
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
