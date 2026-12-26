import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart'; // ✅ Added for error handling
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../Widgets/Authorization.dart'; // ✅ Added for auth operations
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AttendanceErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../main.dart';
import '../../services/staff/staff_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';

class StaffManagementScreenLarge extends StatefulWidget {
  const StaffManagementScreenLarge({super.key});
  @override
  State<StaffManagementScreenLarge> createState() =>
      _StaffManagementScreenLargeState();
}

class _StaffManagementScreenLargeState
    extends State<StaffManagementScreenLarge> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  Timer? _dayRolloverTimer;
  String _lastOperatingDayKey = '';

  @override
  void initState() {
    super.initState();
    _lastOperatingDayKey =
        DateFormat('yyyy-MM-dd').format(TimeUtils.nowQatar());
    _dayRolloverTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      final currentDay = DateFormat('yyyy-MM-dd').format(TimeUtils.nowQatar());
      if (currentDay != _lastOperatingDayKey) {
        setState(() {
          _lastOperatingDayKey = currentDay;
          _lastFilterBranchIds = null;
        });
      }
    });
  }

  @override
  void dispose() {
    _dayRolloverTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  // Stable stream references
  Stream<int>? _activeStaffStream;
  Stream<int>? _totalStaffStream;
  Stream<int>? _clockedInTodayStream;
  Stream<int>? _shiftsTodayStream;
  Stream<QuerySnapshot>? _staffStream;
  Stream<QuerySnapshot>? _shiftsStream;
  Stream<QuerySnapshot>? _attendanceStream;
  // Driver streams
  Stream<QuerySnapshot>? _driversStream;
  Stream<int>? _activeDriverStream;
  Stream<int>? _totalDriverStream;

  List<String>? _lastFilterBranchIds;
  String? _lastSelectedBranchId;
  bool? _lastAttendanceEnabled;
  String? _lastUserIdentifier;

  void _updateStreams(List<String> filterBranchIds, String? selectedBranchId,
      StaffService staffService, bool attendanceEnabled, String userIdentifier) {
    final normalizedFilter = _normalizeBranchIds(filterBranchIds);
    final bool branchIdsChanged = _lastFilterBranchIds == null ||
        _lastFilterBranchIds!.length != normalizedFilter.length ||
        !_lastFilterBranchIds!.every((id) => normalizedFilter.contains(id));

    final bool selectionChanged = _lastSelectedBranchId != selectedBranchId;
    final bool attendanceChanged = _lastAttendanceEnabled != attendanceEnabled;
    final bool accountChanged = _lastUserIdentifier != userIdentifier &&
        userIdentifier.isNotEmpty;

    if (branchIdsChanged || selectionChanged || attendanceChanged || accountChanged) {
      _activeStaffStream =
          staffService.getTotalActiveStaffCount(normalizedFilter);
      _totalStaffStream = staffService.getTotalStaffCount(normalizedFilter);
      _staffStream = staffService.getStaffStream(
          branchIds: normalizedFilter, selectedBranchId: selectedBranchId);
      if (attendanceEnabled) {
        _clockedInTodayStream = staffService.getClockedInTodayCount(
            selectedBranchId: selectedBranchId, branchIds: normalizedFilter);
        _shiftsTodayStream = staffService.getTodayShiftCount(
            selectedBranchId: selectedBranchId, branchIds: normalizedFilter);
        _shiftsStream = staffService.getShiftsStream(
            selectedBranchId: selectedBranchId, branchIds: normalizedFilter);
        _attendanceStream = staffService.getTodayAttendanceStream(
            selectedBranchId: selectedBranchId, branchIds: normalizedFilter);
      } else {
        _clockedInTodayStream = null;
        _shiftsTodayStream = null;
        _shiftsStream = null;
        _attendanceStream = null;
      }
      // Driver streams
      _driversStream = staffService.getDriversStream(
          branchIds: normalizedFilter, selectedBranchId: selectedBranchId);
      _activeDriverStream = staffService.getActiveDriverCount(normalizedFilter);
      _totalDriverStream = staffService.getTotalDriverCount(normalizedFilter);

      _lastFilterBranchIds = List.from(normalizedFilter);
      _lastSelectedBranchId = selectedBranchId;
      _lastAttendanceEnabled = attendanceEnabled;
      _lastUserIdentifier = userIdentifier;
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final staffService = context.read<StaffService>();
    final colors = context.appColors;
    final primaryColor = colors.primary;
    final featureGate = context.select<
        AppFeatureService,
        ({
          String signature,
          bool attendanceEnabled,
          bool payrollSalaryEnabled,
        })>((features) {
      final attendanceEnabled = FeatureAccessMatrix.requirementForRouteKey(
        'attendance',
      ).allows(features, isDevAdmin: false);
      final payrollSalaryEnabled = FeatureAccessMatrix.forTab(
        AppTab.payroll,
      ).allows(features, isDevAdmin: false);
      return (
        signature: features.accessSignature,
        attendanceEnabled: attendanceEnabled,
        payrollSalaryEnabled: payrollSalaryEnabled,
      );
    });
    final attendanceEnabled = featureGate.attendanceEnabled;
    final payrollSalaryEnabled = featureGate.payrollSalaryEnabled;
    final showStaffMetrics = attendanceEnabled && payrollSalaryEnabled;
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final hasValidBranchScope = userScope.isSuperAdmin ||
        (filterBranchIds.isNotEmpty &&
            filterBranchIds.every(userScope.branchIds.contains));

    if (!hasValidBranchScope) {
      return const _LargeStateView(
        icon: Icons.account_tree_outlined,
        title: 'No branch scope available',
        message:
            'Assign at least one branch, or reset the branch filter to continue managing staff.',
      );
    }

    // Initialize/Update stable streams
    _updateStreams(filterBranchIds, branchFilter.selectedBranchId, staffService,
        attendanceEnabled, userScope.userIdentifier);

    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final currentSearchQuery =
        searchService.query.isNotEmpty ? searchService.query : _searchQuery;

    // Handle global search sync and AppBar actions
    final needsSearchSync =
        searchService.query.isNotEmpty && _searchController.text != searchService.query;
    final hasAddStaffAction =
        actionService.pendingAction == ScreenAction.addStaff;
    if (needsSearchSync || hasAddStaffAction) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (searchService.query.isNotEmpty &&
            _searchController.text != searchService.query) {
          _searchController.text = searchService.query;
        }
        if (actionService.pendingAction == ScreenAction.addStaff) {
          actionService.clearAction();
          _showAddStaffDialog(context, staffService, userScope);
        }
      });
    }

    return Scaffold(
      backgroundColor:
          Colors.transparent, // ✅ Allow parent Settings screen to show through
      body: LayoutBuilder(
        builder: (context, bodyConstraints) {
          final pagePadding =
              ResponsiveHelper.contentPaddingValue(bodyConstraints.maxWidth);
          return Column(
            children: [
              // ── Scrollable body ──────────────────────────────────────
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(pagePadding),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (showStaffMetrics) ...[
                        _MetricBentoGrid(
                          primaryColor: primaryColor,
                          activeStaffStream: _activeStaffStream!,
                          totalStaffStream: _totalStaffStream!,
                          clockedInTodayStream: _clockedInTodayStream,
                          shiftsTodayStream: _shiftsTodayStream,
                          attendanceEnabled: attendanceEnabled,
                        ),
                        SizedBox(height: bodyConstraints.maxWidth < 960 ? 20 : 32),
                      ],
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 12,
                            child: Column(
                              children: [
                                _StaffDirectoryTable(
                                  userScope: userScope,
                                  branchFilter: branchFilter,
                                  searchQuery: currentSearchQuery,
                                  searchController: _searchController,
                                  primaryColor: primaryColor,
                                  staffService: staffService,
                                  staffStream: _staffStream!,
                                  driversStream: _driversStream!,
                                  attendanceStream: _attendanceStream,
                                  filterBranchIds: filterBranchIds,
                                  activeDriverStream: _activeDriverStream!,
                                  totalDriverStream: _totalDriverStream!,
                                  attendanceEnabled: attendanceEnabled,
                                  payrollSalaryEnabled: payrollSalaryEnabled,
                                  onSearchChanged: (q) =>
                                      setState(() => _searchQuery = q),
                                ),
                                if (attendanceEnabled && _shiftsStream != null) ...[
                                  SizedBox(
                                      height: bodyConstraints.maxWidth < 960
                                          ? 20
                                          : 32),
                                  _ShiftSchedulingSection(
                                      primaryColor: primaryColor,
                                      staffService: staffService,
                                      shiftsStream: _shiftsStream!,
                                      filterBranchIds: filterBranchIds,
                                      userEmail: userScope.userEmail),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showAddStaffDialog(BuildContext context, StaffService staffService,
      UserScopeService userScope) {
    final features = context.read<AppFeatureService>();
    final attendanceEnabled = FeatureAccessMatrix.requirementForRouteKey(
      'attendance',
    ).allows(features, isDevAdmin: false);
    final payrollSalaryEnabled = FeatureAccessMatrix.forTab(
      AppTab.payroll,
    ).allows(features, isDevAdmin: false);
    showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => _StaffFormDialog(
              staffService: staffService,
              currentUserEmail: userScope.userEmail,
              attendanceEnabled: attendanceEnabled,
              payrollSalaryEnabled: payrollSalaryEnabled,
            ));
  }
}

class _LargeStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool showLoader;

  const _LargeStateView({
    required this.icon,
    required this.title,
    required this.message,
    this.showLoader = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(icon, color: colors.primary, size: 38),
              ),
              const SizedBox(height: 20),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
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
                CircularProgressIndicator(color: colors.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// METRIC BENTO GRID — Live from Firestore
// =============================================================================
class _MetricBentoGrid extends StatelessWidget {
  final Color primaryColor;
  final Stream<int> activeStaffStream;
  final Stream<int> totalStaffStream;
  final Stream<int>? clockedInTodayStream;
  final Stream<int>? shiftsTodayStream;
  final bool attendanceEnabled;

  const _MetricBentoGrid({
    required this.primaryColor,
    required this.activeStaffStream,
    required this.totalStaffStream,
    required this.clockedInTodayStream,
    required this.shiftsTodayStream,
    required this.attendanceEnabled,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final appText =
        Theme.of(context).textTheme.bodyLarge?.color ?? colors.textPrimary;
    final appTextVariant = Theme.of(context).hintColor;

    return StreamBuilder<int>(
      stream: activeStaffStream,
      builder: (context, activeSnap) {
        return StreamBuilder<int>(
          stream: totalStaffStream,
          builder: (context, totalSnap) {
            return StreamBuilder<int>(
              stream: clockedInTodayStream,
              builder: (context, clockedSnap) {
                return StreamBuilder<int>(
                  stream: shiftsTodayStream,
                  builder: (context, shiftsSnap) {
                    final activeLoading =
                        !activeSnap.hasData && !activeSnap.hasError;
                    final totalLoading =
                        !totalSnap.hasData && !totalSnap.hasError;
                    final active = activeSnap.data ?? 0;
                    final total = totalSnap.data ?? 0;
                    final clockedIn = clockedSnap.data ?? 0;
                    final shifts = shiftsSnap.data ?? 0;
                    final activeProgress =
                        total > 0 ? active / total : (active > 0 ? 1.0 : 0.0);
                    final effectiveBase = total > 0
                        ? total
                        : (active > 0 ? active : (shifts > 0 ? shifts : 1));
                    final hasSystemError = (clockedSnap.hasError) ||
                        (shiftsSnap.hasError);

                    final metrics = <LargeKpiMetric>[
                      LargeKpiMetric(
                        label: 'Active Staff',
                        value: (activeLoading || totalLoading)
                            ? '...'
                            : '$active / $total',
                        trend: activeSnap.hasError || totalSnap.hasError
                            ? 'Unavailable'
                            : 'Live',
                        icon: Icons.groups,
                        color: primaryColor,
                        progress: activeProgress.clamp(0.0, 1.0).toDouble(),
                      ),
                      if (attendanceEnabled && clockedInTodayStream != null)
                        LargeKpiMetric(
                          label: 'Clocked In Today',
                          value: clockedSnap.hasError
                              ? '--'
                              : (!clockedSnap.hasData ? '...' : '$clockedIn'),
                          trend:
                              clockedSnap.hasError ? 'Unavailable' : 'On shift',
                          icon: Icons.login,
                          color: clockedSnap.hasError
                              ? Colors.grey
                              : Colors.green,
                          progress: (clockedIn / effectiveBase)
                              .clamp(0.0, 1.0)
                              .toDouble(),
                        ),
                      if (attendanceEnabled && shiftsTodayStream != null)
                        LargeKpiMetric(
                          label: 'Shifts Today',
                          value: shiftsSnap.hasError
                              ? '--'
                              : (!shiftsSnap.hasData ? '...' : '$shifts'),
                          trend:
                              shiftsSnap.hasError ? 'Unavailable' : 'Scheduled',
                          icon: Icons.schedule,
                          color:
                              shiftsSnap.hasError ? Colors.grey : Colors.blue,
                          progress: (shifts / effectiveBase)
                              .clamp(0.0, 1.0)
                              .toDouble(),
                        ),
                      if (attendanceEnabled)
                        LargeKpiMetric(
                          label: 'Shift System',
                          value: hasSystemError ? 'Degraded' : 'Active',
                          trend: hasSystemError ? 'Check sync' : 'Operational',
                          icon: hasSystemError
                              ? Icons.warning_amber_rounded
                              : Icons.verified,
                          color: hasSystemError ? Colors.orange : Colors.green,
                          progress: hasSystemError ? 0.5 : 1,
                        ),
                    ];

                    return LargeKpiGrid(
                      cardBg: colors.surface,
                      glassBorder: colors.border,
                      premiumShadow: colors.panelShadow(blur: 32, y: 12),
                      appTextVariant: appTextVariant,
                      appText: appText,
                      metrics: metrics,
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

// =============================================================================
// STAFF DIRECTORY TABLE — Live from Firestore with search, edit, delete
// =============================================================================
class _StaffDirectoryTable extends StatefulWidget {
  final UserScopeService userScope;
  final BranchFilterService branchFilter;
  final String searchQuery;
  final Color primaryColor;
  final StaffService staffService;
  final Stream<QuerySnapshot> staffStream;
  final Stream<QuerySnapshot> driversStream;
  final Stream<QuerySnapshot>? attendanceStream;
  final List<String> filterBranchIds;
  final Stream<int> activeDriverStream;
  final Stream<int> totalDriverStream;
  final bool attendanceEnabled;
  final bool payrollSalaryEnabled;
  final ValueChanged<String> onSearchChanged;
  final TextEditingController searchController;

  const _StaffDirectoryTable(
      {required this.userScope,
      required this.branchFilter,
      required this.searchQuery,
      required this.primaryColor,
      required this.staffService,
      required this.staffStream,
      required this.driversStream,
      required this.attendanceStream,
      required this.filterBranchIds,
      required this.activeDriverStream,
      required this.totalDriverStream,
      required this.attendanceEnabled,
      required this.payrollSalaryEnabled,
      required this.searchController,
      required this.onSearchChanged});

  @override
  State<_StaffDirectoryTable> createState() => _StaffDirectoryTableState();
}

class _StaffDirectoryTableState extends State<_StaffDirectoryTable> {
  int _currentPage = 0;
  static const int _pageSize = 50;
  final Set<String> _actionLocks = <String>{};

  bool _tryLockStaffDirectoryAction(String key) {
    if (_actionLocks.contains(key)) return false;
    _actionLocks.add(key);
    return true;
  }

  void _unlockStaffDirectoryAction(String key) {
    _actionLocks.remove(key);
  }

  @override
  void didUpdateWidget(covariant _StaffDirectoryTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    final branchesChanged =
        oldWidget.filterBranchIds.join(',') != widget.filterBranchIds.join(',');
    if (oldWidget.searchQuery != widget.searchQuery || branchesChanged) {
      _currentPage = 0;
    }
  }

  @override
  void dispose() {
    _actionLocks.clear();
    super.dispose();
  }

  UserScopeService get userScope => widget.userScope;
  BranchFilterService get branchFilter => widget.branchFilter;
  String get searchQuery => widget.searchQuery;
  Color get primaryColor => widget.primaryColor;
  StaffService get staffService => widget.staffService;
  Stream<QuerySnapshot> get staffStream => widget.staffStream;
  Stream<QuerySnapshot> get driversStream => widget.driversStream;
  Stream<QuerySnapshot>? get attendanceStream => widget.attendanceStream;
  List<String> get filterBranchIds => widget.filterBranchIds;
  Stream<int> get activeDriverStream => widget.activeDriverStream;
  Stream<int> get totalDriverStream => widget.totalDriverStream;
  bool get attendanceEnabled => widget.attendanceEnabled;
  bool get payrollSalaryEnabled => widget.payrollSalaryEnabled;
  TextEditingController get searchController => widget.searchController;
  ValueChanged<String> get onSearchChanged => widget.onSearchChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = context.appColors;
    final Color cardBg = colors.surface;
    final Color innerBoxBg = colors.surfaceSubtle;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = colors.panelShadow(blur: 32, y: 12);

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 720;
              final titleCluster = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('TEAM DIRECTORY',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0,
                          color: colors.textPrimary)),
                  const SizedBox(width: 12),
                  StreamBuilder<int>(
                    stream: activeDriverStream,
                    builder: (context, activeSnap) {
                      return StreamBuilder<int>(
                        stream: totalDriverStream,
                        builder: (context, totalSnap) {
                          final active = activeSnap.data ?? 0;
                          final total = totalSnap.data ?? 0;
                          return Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: colors.warning.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.delivery_dining,
                                  color: colors.warning, size: 14),
                              const SizedBox(width: 4),
                              Text(
                                '$active/$total drivers',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: colors.warning),
                              ),
                            ]),
                          );
                        },
                      );
                    },
                  ),
                ],
              );
              final search = SizedBox(
                width: compact
                    ? constraints.maxWidth
                    : constraints.maxWidth.clamp(320.0, 420.0).toDouble(),
                height: 40,
                child: TextField(
                  controller: searchController,
                  onChanged: onSearchChanged,
                  decoration: InputDecoration(
                    hintText: 'Search team...',
                    prefixIcon:
                        Icon(Icons.search, size: 18, color: colors.textMuted),
                    isDense: true,
                    filled: true,
                    fillColor: innerBoxBg,
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none),
                  ),
                  style: TextStyle(fontSize: 13, color: colors.textPrimary),
                ),
              );

              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    titleCluster,
                    const SizedBox(height: 10),
                    search,
                  ],
                );
              }

              return Row(
                children: [
                  titleCluster,
                  const Spacer(),
                  search,
                ],
              );
            },
          ),
        ),
        StreamBuilder<QuerySnapshot>(
          stream: staffStream,
          builder: (context, staffSnapshot) {
            return StreamBuilder<QuerySnapshot>(
              stream: driversStream,
              builder: (context, driverSnapshot) {
                if (staffSnapshot.hasError) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: _LargeStateView(
                      icon: Icons.error_outline,
                      title: 'Unable to load team directory',
                      message:
                          'Staff data is currently unavailable. Check your connection and try again.',
                    ),
                  );
                }
                if (driverSnapshot.hasError) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: _LargeStateView(
                      icon: Icons.error_outline,
                      title: 'Unable to load drivers',
                      message:
                          'Driver records are currently unavailable. Check your connection and try again.',
                    ),
                  );
                }
                if (!staffSnapshot.hasData) {
                  return Padding(
                    padding: EdgeInsets.all(
                      ResponsiveHelper.isCompactWithinLarge(context) ? 20 : 32,
                    ),
                    child: const _LargeStateView(
                      icon: Icons.groups_2_outlined,
                      title: 'Loading team directory',
                      message:
                          'Fetching staff, drivers, and live attendance details.',
                      showLoader: true,
                    ),
                  );
                }

                // Build one unified list and dedupe by staff id.
                final Map<String, _TeamEntry> entriesById = {};

                for (var doc in staffSnapshot.data!.docs) {
                  final data = _safeMap(doc.data());
                  if (_isDevAdminStaff(data)) continue;
                  if (!_hasBranchOverlap(data['branchIds'], filterBranchIds)) {
                    continue;
                  }
                  final isDriver = data['staffType'] == 'driver';
                  entriesById[doc.id] = _TeamEntry(
                    data: data,
                    id: doc.id,
                    isDriver: isDriver,
                  );
                }

                if (driverSnapshot.hasData) {
                  for (var doc in driverSnapshot.data!.docs) {
                    final data = _safeMap(doc.data());
                    if (_isDevAdminStaff(data)) continue;
                    if (!_hasBranchOverlap(
                        data['branchIds'], filterBranchIds)) {
                      continue;
                    }
                    entriesById[doc.id] = _TeamEntry(
                      data: data,
                      id: doc.id,
                      isDriver: true,
                    );
                  }
                }

                final entries = entriesById.values.toList()
                  ..sort((a, b) => (a.data['name'] ?? a.id)
                      .toString()
                      .toLowerCase()
                      .compareTo(
                        (b.data['name'] ?? b.id).toString().toLowerCase(),
                      ));

                // Apply search (name, email, role, phone, QID, branch names/IDs)
                var filtered = entries;
                if (searchQuery.isNotEmpty) {
                  final q = searchQuery.toLowerCase();
                  filtered = entries.where((entry) {
                    final name =
                        (entry.data['name'] ?? '').toString().toLowerCase();
                    final email =
                        (entry.data['email'] ?? '').toString().toLowerCase();
                    final role =
                        (entry.data['role'] ?? '').toString().toLowerCase();
                    final phone =
                        (entry.data['phone'] ?? '').toString().toLowerCase();
                    final qid =
                        (entry.data['qid'] ?? '').toString().toLowerCase();
                    final branchMatch = _branchIdsFrom(entry.data['branchIds'])
                        .any((id) =>
                            id.toLowerCase().contains(q) ||
                            branchFilter
                                .getBranchName(id)
                                .toLowerCase()
                                .contains(q));
                    return name.contains(q) ||
                        email.contains(q) ||
                        role.contains(q) ||
                        phone.contains(q) ||
                        qid.contains(q) ||
                        branchMatch;
                  }).toList();
                }

                if (filtered.isEmpty) {
                  return Padding(
                      padding: EdgeInsets.all(
                        ResponsiveHelper.isCompactWithinLarge(context) ? 20 : 32,
                      ),
                      child: Center(
                          child: Text('No team members found.',
                              style: TextStyle(color: theme.hintColor))));
                }

                if (!attendanceEnabled || attendanceStream == null) {
                  return _buildDirectoryTable(
                    context: context,
                    filtered: filtered,
                    attendanceDataMap: const {},
                    isDark: isDark,
                    glassBorder: glassBorder,
                  );
                }

                return StreamBuilder<QuerySnapshot>(
                    stream: attendanceStream,
                    builder: (context, attendanceSnapshot) {
                      final attendanceUnavailable = attendanceSnapshot.hasError;

                      if (attendanceSnapshot.connectionState ==
                              ConnectionState.waiting &&
                          !attendanceSnapshot.hasData &&
                          !attendanceUnavailable) {
                        return Padding(
                          padding: EdgeInsets.all(
                            ResponsiveHelper.isCompactWithinLarge(context)
                                ? 20
                                : 32,
                          ),
                          child: const _LargeStateView(
                            icon: Icons.badge_outlined,
                            title: 'Loading live attendance',
                            message:
                                'Bringing in the latest clock-in status for your team.',
                            showLoader: true,
                          ),
                        );
                      }

                      final Map<String, Map<String, dynamic>>
                          attendanceDataMap = {};
                      void mergeAttendanceForKey(
                        String rawKey,
                        Map<String, dynamic> data,
                      ) {
                        final key = rawKey.trim().toLowerCase();
                        if (key.isEmpty) return;
                        final existing = attendanceDataMap[key];
                        if (existing == null ||
                            _shouldReplaceAttendanceRecord(existing, data)) {
                          attendanceDataMap[key] = data;
                        }
                      }

                      if (attendanceSnapshot.hasData) {
                        for (var doc in attendanceSnapshot.data!.docs) {
                          final data = _safeMap(doc.data());
                          if (!_hasBranchOverlap(
                              data['branchIds'], filterBranchIds)) {
                            continue;
                          }
                          final staffId =
                              (data['staffId']?.toString() ?? '').trim();
                          final staffEmail =
                              (data['staffEmail']?.toString() ?? '').trim();
                          if (staffId.isNotEmpty) {
                            mergeAttendanceForKey(staffId, data);
                          }
                          if (staffEmail.isNotEmpty) {
                            mergeAttendanceForKey(staffEmail, data);
                          }
                        }
                      }

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (attendanceUnavailable)
                            Container(
                              margin: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.amber.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                    color: Colors.amber.withValues(alpha: 0.4)),
                              ),
                              child: const Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded,
                                      size: 16, color: Colors.amber),
                                  SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Live attendance status is temporarily unavailable. Staff directory actions are still available.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          _buildDirectoryTable(
                            context: context,
                            filtered: filtered,
                            attendanceDataMap: attendanceDataMap,
                            isDark: isDark,
                            glassBorder: glassBorder,
                          ),
                        ],
                      );
                    });
              },
            );
          },
        ),
      ]),
    );
  }

  Widget _buildDirectoryTable({
    required BuildContext context,
    required List<_TeamEntry> filtered,
    required Map<String, Map<String, dynamic>> attendanceDataMap,
    required bool isDark,
    required Color glassBorder,
  }) {
    final totalItems = filtered.length;
    final totalPages = totalItems > 0 ? (totalItems / _pageSize).ceil() : 1;
    final safePage = _currentPage.clamp(0, totalPages - 1);
    final startIndex = safePage * _pageSize;
    final endIndex = (startIndex + _pageSize).clamp(0, totalItems);
    final displayList = totalItems > 0
        ? filtered.sublist(startIndex, endIndex)
        : <_TeamEntry>[];

    Map<String, dynamic>? lookupAttendance(_TeamEntry entry) {
      final candidateKeys = <String>[
        entry.id,
        _safeString(entry.data['email']),
        _safeString(entry.data['uid']),
      ];
      Map<String, dynamic>? best;
      for (final raw in candidateKeys) {
        final key = raw.trim().toLowerCase();
        if (key.isEmpty) continue;
        final candidate = attendanceDataMap[key];
        if (candidate == null) continue;
        if (best == null || _shouldReplaceAttendanceRecord(best, candidate)) {
          best = candidate;
        }
      }
      return best;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, tableConstraints) {
            final minTableWidth = 860.0;
            final tableContent = SizedBox(
              width: tableConstraints.maxWidth < minTableWidth
                  ? minTableWidth
                  : tableConstraints.maxWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTableHeader(context, isDark, glassBorder),
                  ...displayList.map((entry) => _buildTableRow(
                        context,
                        entry.data,
                        entry.id,
                        lookupAttendance(entry),
                        entry.isDriver,
                        glassBorder,
                      )),
                ],
              ),
            );
            if (tableConstraints.maxWidth < minTableWidth) {
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: tableContent,
              );
            }
            return tableContent;
          },
        ),
        if (totalItems > _pageSize)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Showing ${totalItems == 0 ? 0 : startIndex + 1}–$endIndex of $totalItems staff members',
                  style: TextStyle(
                    color: Theme.of(context).hintColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: safePage > 0
                          ? () => setState(() => _currentPage = safePage - 1)
                          : null,
                      icon: const Icon(Icons.chevron_left, size: 16),
                      label: const Text('Previous'),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(fontSize: 11),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'Page ${safePage + 1} of $totalPages',
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: safePage < totalPages - 1
                          ? () => setState(() => _currentPage = safePage + 1)
                          : null,
                      icon: const Icon(Icons.chevron_right, size: 16),
                      label: const Text('Next'),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildTableHeader(
      BuildContext context, bool isDark, Color glassBorder) {
    return Container(
      decoration: BoxDecoration(
        color: context.appColors.surfaceSubtle,
        border: Border(bottom: BorderSide(color: glassBorder)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(flex: 25, child: _buildHeaderCell('Employee', context: context)),
          Expanded(flex: 10, child: _buildHeaderCell('Type', context: context)),
          Expanded(flex: 18, child: _buildHeaderCell('Role & Branch', context: context)),
          if (payrollSalaryEnabled) Expanded(flex: 15, child: _buildHeaderCell('Salary', context: context)),
          if (attendanceEnabled) Expanded(flex: 15, child: _buildHeaderCell('Status', context: context)),
          Expanded(flex: 12, child: _buildHeaderCell('Actions', context: context)),
        ],
      ),
    );
  }

  Widget _buildHeaderCell(String label, {required BuildContext context}) {
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 16),
        child: Text(label.toUpperCase(),
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                color: context.appColors.textMuted,
                letterSpacing: 0)));
  }

  Widget _buildTableRow(
      BuildContext context, Map<String, dynamic> data, String id,
      [Map<String, dynamic>? attData,
      bool isDriver = false,
      Color glassBorder = Colors.transparent]) {
    final role = isDriver
        ? _safeString(data['vehicleType'], fallback: 'Driver')
        : _safeString(data['role'], fallback: 'Staff');
    final branchIds = _branchIdsFrom(data['branchIds']);
    final branches = branchIds.isEmpty
        ? '-'
        : branchIds.map(branchFilter.getBranchName).join(', ');

    final clockIn = _parseDateTime(attData?['clockIn']);
    final clockOut = _parseDateTime(attData?['clockOut']);
    final isClockedIn = attData != null && _isActiveAttendanceSession(attData);
    final rawAttStatus =
        _safeString(attData?['status']).toLowerCase().replaceAll('_', ' ');
    final statusBadgeLabel = isClockedIn
        ? 'CLOCKED IN'
        : (clockOut != null
            ? 'CLOCKED OUT'
            : (rawAttStatus.isNotEmpty
                ? rawAttStatus.toUpperCase()
                : 'NOT IN'));
    final statusColor = isClockedIn
        ? Colors.green
        : (clockOut != null
            ? Theme.of(context).hintColor
            : (rawAttStatus == 'absent'
                ? Colors.redAccent
                : (rawAttStatus == 'on leave'
                    ? Colors.amber.shade700
                    : Theme.of(context).hintColor)));

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color avatarColor = isDriver
        ? Colors.orange
        : (isDark ? Theme.of(context).colorScheme.primary : primaryColor);

    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: glassBorder)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            flex: 25,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: avatarColor.withOpacity(isDark ? 0.2 : 0.1),
                      borderRadius: BorderRadius.circular(12)),
                  child: Center(
                      child: Text(_safeInitial(data['name']),
                          style: TextStyle(
                              color: isDark
                                  ? avatarColor.withOpacity(0.9)
                                  : avatarColor,
                              fontWeight: FontWeight.bold))),
                ),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(_safeString(data['name'], fallback: 'Unknown'),
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                              color:
                                  Theme.of(context).textTheme.bodyLarge?.color),
                          overflow: TextOverflow.ellipsis),
                      Text(_safeString(data['email'], fallback: id),
                          style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.color
                                  ?.withOpacity(0.6)),
                          overflow: TextOverflow.ellipsis),
                    ])),
              ]),
            ),
          ),
          // Type badge column
          Expanded(
            flex: 10,
            child: Container(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isDriver
                      ? Colors.orange.withOpacity(isDark ? 0.2 : 0.1)
                      : (isDark
                              ? Theme.of(context).colorScheme.primary
                              : primaryColor)
                          .withOpacity(isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(isDriver ? Icons.delivery_dining : Icons.person,
                      size: 12,
                      color: isDriver
                          ? (isDark ? Colors.orange[300] : Colors.orange)
                          : (isDark
                              ? Theme.of(context).colorScheme.primary
                              : primaryColor)),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                        isDriver
                            ? 'DRIVER'
                            : _formatRole(
                                    _safeString(data['role'], fallback: 'Staff'))
                                .toUpperCase(),
                        style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            color: isDriver
                                ? (isDark ? Colors.orange[300] : Colors.orange)
                                : (isDark
                                    ? Theme.of(context).colorScheme.primary
                                    : primaryColor)),
                        overflow: TextOverflow.ellipsis),
                  ),
                ]),
              ),
            ),
          ),
          Expanded(
            flex: 18,
            child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child:
                    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_formatRole(role),
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Theme.of(context).textTheme.bodyLarge?.color),
                      overflow: TextOverflow.ellipsis),
                  Text(branches.toUpperCase(),
                      style: TextStyle(
                          fontSize: 9,
                          color: isDark
                              ? Theme.of(context).colorScheme.primary
                              : primaryColor,
                          fontWeight: FontWeight.w900),
                      overflow: TextOverflow.ellipsis),
                ])),
          ),
          if (payrollSalaryEnabled)
            Expanded(flex: 15, child: _SalaryCell(salary: _safeNum(data['salary']))),
          if (attendanceEnabled)
            Expanded(
              flex: 15,
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                  color: statusColor.withValues(
                                      alpha: isClockedIn ? 1.0 : 0.7),
                                  shape: BoxShape.circle)),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(statusBadgeLabel,
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w900,
                                    color: statusColor),
                                overflow: TextOverflow.ellipsis),
                          ),
                        ]),
                        if (clockIn != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'IN: ${_formatTime(clockIn)}',
                            style: TextStyle(
                                fontSize: 9,
                                color: Colors.green[700],
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                        if (clockOut != null) ...[
                          Text(
                            'OUT: ${_formatTime(clockOut)}',
                            style: TextStyle(
                                fontSize: 9,
                                color: Colors.red[700],
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ])),
            ),
          Expanded(
            flex: 12,
            child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child:
                        Row(mainAxisAlignment: MainAxisAlignment.start, children: [
                      if (attendanceEnabled) ...[
                        IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Clock In/Out',
                            icon: Icon(Icons.access_time,
                                size: 18, color: Colors.blue),
                            onPressed: () =>
                                _showManualClockInOutDialog(context, data, id)),
                        IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Regularize Attendance',
                            icon: Icon(Icons.edit_note,
                                size: 18, color: const Color(0xFF14B8A6)),
                            onPressed: () =>
                                _showAttendanceEditDialog(context, data, id)),
                      ],
                      IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Edit Profile',
                          icon: Icon(Icons.edit_square,
                              size: 18, color: Colors.grey[400]),
                          onPressed: () => _showEditDialog(context, data, id)),
                      if (data['role'] != 'super_admin' || userScope.isSuperAdmin)
                        IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Deactivate Staff',
                            icon: Icon(Icons.delete_outline,
                                size: 18, color: Colors.red[300]),
                            onPressed: () => _confirmDelete(
                                context,
                                id,
                                _safeString(data['name'],
                                    fallback: 'this staff member'))),
                    ]))),
          ),
        ],
      ),
    );
  }

  String _formatRole(String role) {
    final r = role.toLowerCase().replaceAll('_', ' ');
    if (r == 'kitchenstaff') return 'Kitchen Staff';
    return r
        .split(' ')
        .map(
            (w) => w.isNotEmpty ? '${w[0].toUpperCase()}${w.substring(1)}' : '')
        .join(' ');
  }

  bool _isDevAdminStaff(Map<String, dynamic> data) {
    final role = (data['role'] ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    return role == 'dev_admin' || role == 'devadmin';
  }

  Future<void> _showEditDialog(
      BuildContext context, Map<String, dynamic> data, String staffId) async {
    final lockKey = 'edit:$staffId';
    if (!_tryLockStaffDirectoryAction(lockKey)) return;
    if (_isDevAdminStaff(data)) {
      _unlockStaffDirectoryAction(lockKey);
      showAppErrorDialog(
        context,
        Exception('Developer administrator accounts cannot be edited here.'),
        title: 'Notice',
      );
      return;
    }
    if ((data['role'] == 'super_admin' || data['role'] == 'Super Admin') &&
        !userScope.isSuperAdmin) {
      _unlockStaffDirectoryAction(lockKey);
      showAppErrorDialog(
        context,
        Exception('Only Super Administrators can edit a Super Admin account.'),
        title: 'Permission Denied',
      );
      return;
    }
    try {
      await showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => _StaffFormDialog(
                staffService: staffService,
                currentUserEmail: userScope.userEmail,
                existingData: data,
                staffId: staffId,
                attendanceEnabled: attendanceEnabled,
                payrollSalaryEnabled: payrollSalaryEnabled,
              ));
    } finally {
      _unlockStaffDirectoryAction(lockKey);
    }
  }

  Future<void> _showAttendanceEditDialog(BuildContext context,
      Map<String, dynamic> staffData, String staffId) async {
    final lockKey = 'regularize:$staffId';
    if (!_tryLockStaffDirectoryAction(lockKey)) return;
    try {
      await showDialog(
        context: context,
        builder: (ctx) => _StaffAttendanceRegularizeDialog(
          staffId: staffId,
          staffEmail: _safeString(staffData['email']),
          staffName: staffData['name'] ?? 'Staff',
          staffService: staffService,
          managerEmail: userScope.userEmail,
        ),
      );
    } finally {
      _unlockStaffDirectoryAction(lockKey);
    }
  }

  Future<void> _confirmDelete(
      BuildContext context, String staffId, String name) async {
    final lockKey = 'delete:$staffId';
    if (!_tryLockStaffDirectoryAction(lockKey)) return;
    try {
      final isSelf = staffId.trim().toLowerCase() ==
              userScope.userEmail.trim().toLowerCase() ||
          (userScope.staffDocumentId.isNotEmpty &&
              staffId.trim() == userScope.staffDocumentId.trim());
      if (isSelf) {
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception('You cannot deactivate your own active account.'),
            title: 'Action Blocked',
          );
        }
        return;
      }
      final staffSnap = await FirebaseFirestore.instance
          .collection('staff')
          .doc(staffId)
          .get();
      final data = staffSnap.data();
      if (data != null && _isDevAdminStaff(data)) {
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception(
                'Developer administrator accounts cannot be deactivated here.'),
            title: 'Notice',
          );
        }
        return;
      }
      if (data != null &&
          (data['role'] == 'super_admin' || data['role'] == 'Super Admin') &&
          !userScope.isSuperAdmin) {
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception(
                'Only Super Administrators can deactivate a Super Admin account.'),
            title: 'Permission Denied',
          );
        }
        return;
      }
      if (!context.mounted) return;
      await showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
                backgroundColor: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
                title: Text('Deactivate Staff'),
                content: Text(
                    'Are you sure you want to deactivate "$name"? They will no longer be able to sign in.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child:
                          Text('Cancel', style: TextStyle(color: Colors.grey))),
                  ElevatedButton(
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      Navigator.pop(ctx);
                      try {
                        await staffService.deactivateStaff(
                            staffId, userScope.userEmail);
                        if (context.mounted) {
                          messenger.showSnackBar(SnackBar(
                              content: Text('✅ $name has been deactivated'),
                              backgroundColor: Colors.green));
                        }
                      } catch (e) {
                        if (context.mounted) {
                          showAppErrorDialog(context, e);
                        }
                      }
                    },
                    style:
                        ElevatedButton.styleFrom(backgroundColor: Colors.red),
                    child: Text('Deactivate'),
                  ),
                ],
              ));
    } finally {
      _unlockStaffDirectoryAction(lockKey);
    }
  }

  Future<void> _showManualClockInOutDialog(BuildContext context,
      Map<String, dynamic> staffData, String staffId) async {
    final lockKey = 'clock:$staffId';
    if (!_tryLockStaffDirectoryAction(lockKey)) return;
    final name = _safeString(staffData['name'], fallback: 'Staff Member');
    final staffEmail = _safeString(staffData['email']);
    final branchIds = _branchIdsFrom(staffData['branchIds']);
    try {
      final attendanceDialogStream = staffService.getTodayAttendanceStream(
        branchIds: branchIds,
        staffId: staffId,
        staffEmail: staffEmail,
      );
      bool isSubmittingAction = false;
      await showDialog(
        context: context,
        builder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setDialogState) => StreamBuilder<QuerySnapshot>(
            stream: attendanceDialogStream,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return AlertDialog(
                  backgroundColor: context.appColors.surface,
                  title: const Text('Attendance Unavailable'),
                  content: const Text(
                    'Could not load today\'s attendance for this staff member. Please try again.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Close'),
                    ),
                  ],
                );
              }
              if (!snapshot.hasData) {
                return AlertDialog(
                  backgroundColor: context.appColors.surface,
                  content: const SizedBox(
                      height: 100,
                      child: Center(child: CircularProgressIndicator())),
                );
              }

              DocumentSnapshot? activeRecord;
              Map<String, dynamic>? activeData;
              for (var doc in snapshot.data!.docs) {
                final data = _safeMap(doc.data());
                if (_isActiveAttendanceSession(data)) {
                  if (activeData == null ||
                      _shouldReplaceAttendanceRecord(activeData, data)) {
                    activeRecord = doc;
                    activeData = data;
                  }
                }
              }

              final isClockedIn = activeRecord != null;
              final theme = Theme.of(context);
              final primaryColor = theme.colorScheme.primary;
              final isDark = theme.brightness == Brightness.dark;

              // Compute session duration using Qatar time
              String elapsedStr = '';
              String clockInTimeStr = '';
              String statusLabel = '';
              Color statusColor = Colors.grey;

              if (isClockedIn && activeData != null) {
                final clockInDt = _parseDateTime(activeData['clockIn']);
                if (clockInDt != null) {
                  clockInTimeStr = _formatTime(clockInDt);
                  final elapsed = TimeUtils.nowQatar()
                      .difference(TimeUtils.getRestaurantTime(clockInDt));
                  final safeElapsed =
                      elapsed.isNegative ? Duration.zero : elapsed;
                  final h = safeElapsed.inHours;
                  final m = safeElapsed.inMinutes % 60;
                  elapsedStr = h > 0 ? '${h}h ${m}m' : '${m}m';
                }
                final st = activeData['status'] as String? ?? '';
                final statusMap = {
                  'present': ('Present', const Color(0xFF22C55E)),
                  'early': ('Early', const Color(0xFF3B82F6)),
                  'late': ('Late', const Color(0xFFF59E0B)),
                  'very_late': ('Very Late', const Color(0xFFEF4444)),
                  'unscheduled_present': (
                    'Unscheduled',
                    const Color(0xFFFCD34D)
                  ),
                  'overtime': ('Overtime', const Color(0xFF8B5CF6)),
                };
                final mapped = statusMap[st];
                if (mapped != null) {
                  statusLabel = mapped.$1;
                  statusColor = mapped.$2;
                } else {
                  statusLabel = st.toUpperCase();
                }
              }

              return AlertDialog(
                backgroundColor:
                    isDark ? const Color(0xFF303134) : Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(24)),
                contentPadding: EdgeInsets.zero,
                titlePadding: EdgeInsets.zero,
                content: SizedBox(
                  width: ResponsiveHelper.dialogConstraints(
                    context,
                    maxWidth: 380,
                    maxHeight: 560,
                  ).maxWidth,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Header strip
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: isClockedIn
                              ? const Color(0xFF22C55E).withOpacity(0.08)
                              : isDark
                                  ? Colors.white.withOpacity(0.03)
                                  : Colors.grey.withOpacity(0.04),
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(24)),
                          border: Border(
                            bottom: BorderSide(
                                color: isClockedIn
                                    ? const Color(0xFF22C55E).withOpacity(0.2)
                                    : theme.dividerColor),
                          ),
                        ),
                        child: Row(children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: isClockedIn
                                  ? const Color(0xFF22C55E).withOpacity(0.15)
                                  : primaryColor.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Center(
                              child: Text(
                                name.isNotEmpty ? name[0].toUpperCase() : '?',
                                style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w900,
                                    color: isClockedIn
                                        ? const Color(0xFF22C55E)
                                        : primaryColor),
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name,
                                    style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 16,
                                        color:
                                            theme.textTheme.bodyLarge?.color),
                                    overflow: TextOverflow.ellipsis),
                                const SizedBox(height: 2),
                                Row(children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: isClockedIn
                                          ? const Color(0xFF22C55E)
                                          : theme.hintColor.withOpacity(0.4),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    isClockedIn
                                        ? 'CLOCKED IN'
                                        : 'NOT CLOCKED IN',
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.5,
                                        color: isClockedIn
                                            ? const Color(0xFF22C55E)
                                            : theme.hintColor),
                                  ),
                                ]),
                              ],
                            ),
                          ),
                          if (isClockedIn && statusLabel.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: statusColor.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: statusColor.withOpacity(0.3)),
                              ),
                              child: Text(statusLabel,
                                  style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w900,
                                      color: statusColor)),
                            ),
                        ]),
                      ),

                      // Body
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: isClockedIn
                            ? Column(children: [
                                // Time details row
                                Row(children: [
                                  Expanded(
                                      child: _clockInfoBox(
                                          context,
                                          Icons.login_rounded,
                                          'Clocked In',
                                          clockInTimeStr,
                                          const Color(0xFF22C55E))),
                                  const SizedBox(width: 12),
                                  Expanded(
                                      child: _clockInfoBox(
                                          context,
                                          Icons.timer_rounded,
                                          'Session Duration',
                                          elapsedStr.isNotEmpty
                                              ? elapsedStr
                                              : '—',
                                          primaryColor)),
                                ]),
                                const SizedBox(height: 16),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: Colors.red.withOpacity(0.06),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                        color: Colors.red.withOpacity(0.2)),
                                  ),
                                  child: Row(children: [
                                    Icon(Icons.logout_rounded,
                                        size: 16, color: Colors.red.shade400),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'Clock out will calculate total hours worked and finalize the attendance record.',
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.red.shade600,
                                            height: 1.4),
                                      ),
                                    ),
                                  ]),
                                ),
                              ])
                            : Column(children: [
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: primaryColor.withOpacity(0.06),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                        color: primaryColor.withOpacity(0.2)),
                                  ),
                                  child: Row(children: [
                                    Icon(Icons.login_rounded,
                                        size: 16, color: primaryColor),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'Clocking in will create an attendance record for today. The status will be calculated based on the assigned shift.',
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: primaryColor,
                                            height: 1.4),
                                      ),
                                    ),
                                  ]),
                                ),
                              ]),
                      ),
                    ],
                  ),
                ),
                actions: [
                  // Delete stale record (only for super admin when unlocked — safety valve per firestore.rules)
                  if (isClockedIn &&
                      userScope.isSuperAdmin &&
                      activeData?['payrollLocked'] != true)
                    TextButton(
                      onPressed: isSubmittingAction
                          ? null
                          : () async {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                            backgroundColor:
                                isDark ? const Color(0xFF303134) : Colors.white,
                            title: const Text('Delete Record?'),
                            content: const Text(
                                'This will permanently delete this attendance record. Use only to clear stuck test data.'),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(c, false),
                                  child: const Text('Cancel')),
                              ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.red),
                                  onPressed: () => Navigator.pop(c, true),
                                  child: const Text('Delete')),
                            ],
                          ),
                        );
                        if (confirm == true && ctx.mounted) {
                          setDialogState(() => isSubmittingAction = true);
                          try {
                            await activeRecord!.reference.delete();
                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (e) {
                            if (ctx.mounted) {
                              setDialogState(() => isSubmittingAction = false);
                              await showAttendanceErrorDialog(ctx, e);
                            }
                          }
                        }
                      },
                      child: Text('Delete Record',
                          style:
                              TextStyle(color: theme.hintColor, fontSize: 11)),
                    ),
                  TextButton(
                    onPressed: isSubmittingAction ? null : () => Navigator.pop(ctx),
                    child: Text('Cancel',
                        style: TextStyle(color: theme.hintColor)),
                  ),
                  ElevatedButton.icon(
                    onPressed: isSubmittingAction
                        ? null
                        : () async {
                      setDialogState(() => isSubmittingAction = true);
                      try {
                        if (isClockedIn) {
                          await staffService.clockOut(activeRecord!.id,
                              notes: 'Manually clocked out by manager');
                        } else {
                          await staffService.clockIn(
                            staffId: staffId,
                            staffEmail: staffEmail,
                            staffName: name,
                            branchIds: branchIds,
                          );
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(isClockedIn
                                  ? '✅ $name clocked out'
                                  : '✅ $name clocked in'),
                              backgroundColor: Colors.green,
                            ),
                          );
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setDialogState(() => isSubmittingAction = false);
                        }
                        if (context.mounted) {
                          await showAttendanceErrorDialog(context, e);
                        }
                      }
                    },
                    icon: isSubmittingAction
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : Icon(
                            isClockedIn
                                ? Icons.logout_rounded
                                : Icons.login_rounded,
                            size: 16),
                    label: Text(isClockedIn ? 'Clock Out' : 'Clock In'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          isClockedIn ? Colors.red : const Color(0xFF22C55E),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ],
              );
            },
          ),
          );
        },
      );
    } finally {
      _unlockStaffDirectoryAction(lockKey);
    }
  }

  Widget _clockInfoBox(BuildContext context, IconData icon, String label,
      String value, Color color) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 5),
          Text(label.toUpperCase(),
              style: TextStyle(
                  fontSize: 8,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: theme.hintColor)),
        ]),
        const SizedBox(height: 5),
        Text(value,
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.w900, color: color)),
      ]),
    );
  }
}

// =============================================================================
// SHIFT SCHEDULING — Live from Firestore
// =============================================================================
class _ShiftSchedulingSection extends StatelessWidget {
  final Color primaryColor;
  final StaffService staffService;
  final Stream<QuerySnapshot> shiftsStream;
  final List<String> filterBranchIds;
  final String userEmail;
  const _ShiftSchedulingSection(
      {required this.primaryColor,
      required this.staffService,
      required this.shiftsStream,
      required this.filterBranchIds,
      required this.userEmail});

  static const _days = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.all(24),
          child:
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('SHIFT SCHEDULING',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.5,
                    color: Theme.of(context).textTheme.bodyLarge?.color)),
            Row(children: [
              _legendItem(context, 'Scheduled', primaryColor),
              const SizedBox(width: 16),
              _legendItem(context, 'Day Off', Theme.of(context).hintColor),
              const SizedBox(width: 24),
              TextButton.icon(
                onPressed: () => _showAddShiftDialog(context),
                icon: Icon(Icons.add, size: 16),
                label: Text('ADD SHIFT'),
                style: TextButton.styleFrom(
                    foregroundColor: primaryColor,
                    textStyle:
                        TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
              ),
            ]),
          ]),
        ),
        Divider(height: 1, color: glassBorder),
        StreamBuilder<QuerySnapshot>(
          stream: shiftsStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: _LargeStateView(
                  icon: Icons.error_outline,
                  title: 'Unable to load shifts',
                  message:
                      'Shift scheduling is currently unavailable. Check your connection and try again.',
                ),
              );
            }
            if (!snapshot.hasData) {
              return Padding(
                  padding: EdgeInsets.all(
                    ResponsiveHelper.isCompactWithinLarge(context) ? 20 : 32,
                  ),
                  child: const Center(child: CircularProgressIndicator()));
            }

            final shifts = snapshot.data!.docs.where((doc) {
              final data = doc.data() as Map<String, dynamic>;
              return _hasBranchOverlap(data['branchIds'], filterBranchIds);
            }).toList();
            if (shifts.isEmpty) {
              return Padding(
                  padding: EdgeInsets.all(
                    ResponsiveHelper.isCompactWithinLarge(context) ? 20 : 32,
                  ),
                  child: Center(
                      child: Text('No shifts scheduled for these branches.',
                          style:
                              TextStyle(color: Theme.of(context).hintColor))));
            }

            // Resolve email <-> staffId aliases first so one employee never splits into 2 rows,
            // and keep a list of shifts per day so multiple shifts on the same day are visible.
            final Map<String, String> idToEmail = {};
            for (final doc in shifts) {
              final data = _safeMap(doc.data());
              final email =
                  (data['staffEmail']?.toString() ?? '').trim().toLowerCase();
              final rawStaffId =
                  (data['staffId']?.toString() ?? '').trim().toLowerCase();
              if (email.isNotEmpty && rawStaffId.isNotEmpty) {
                idToEmail[rawStaffId] = email;
              }
            }

            final Map<String, Map<int, List<Map<String, dynamic>>>> grouped = {};
            final Map<String, String> staffNames = {};
            final Map<String, String> staffEmails = {};
            final Map<String, String> staffIds = {};
            final Map<String, Set<String>> staffBranches = {};
            for (final doc in shifts) {
              final data = _safeMap(doc.data());
              final email =
                  (data['staffEmail']?.toString() ?? '').trim().toLowerCase();
              final rawStaffId = (data['staffId']?.toString() ?? '').trim();
              final resolvedEmail =
                  email.isNotEmpty ? email : (idToEmail[rawStaffId.toLowerCase()] ?? '');
              final groupKey = resolvedEmail.isNotEmpty
                  ? resolvedEmail
                  : (rawStaffId.isNotEmpty ? rawStaffId.toLowerCase() : 'unknown');

              final day = ((data['dayOfWeek'] as num?)?.toInt() ?? 1).clamp(1, 7);
              final name = (data['staffName']?.toString() ?? '').trim();

              if (name.isNotEmpty &&
                  (staffNames[groupKey] == null ||
                      staffNames[groupKey] == resolvedEmail ||
                      staffNames[groupKey] == rawStaffId)) {
                staffNames[groupKey] = name;
              } else if (staffNames[groupKey] == null) {
                staffNames[groupKey] = resolvedEmail.isNotEmpty
                    ? resolvedEmail
                    : (rawStaffId.isNotEmpty ? rawStaffId : 'Staff');
              }

              if (resolvedEmail.isNotEmpty) {
                staffEmails[groupKey] = resolvedEmail;
              }
              if (rawStaffId.isNotEmpty && staffIds[groupKey] == null) {
                staffIds[groupKey] = rawStaffId;
              }

              staffBranches.putIfAbsent(groupKey, () => <String>{});
              staffBranches[groupKey]!.addAll(_branchIdsFrom(data['branchIds']));

              grouped.putIfAbsent(groupKey, () => {});
              grouped[groupKey]!
                  .putIfAbsent(day, () => [])
                  .add({...data, '_docId': doc.id});
            }

            return LayoutBuilder(
              builder: (context, constraints) {
                const minWidth = 780.0;
                final table = SizedBox(
                  width: constraints.maxWidth < minWidth
                      ? minWidth
                      : constraints.maxWidth,
                  child: Table(children: [
              TableRow(
                decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: glassBorder))),
                children: [
                  Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 16),
                      child: Text('STAFF',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: Theme.of(context).hintColor))),
                  ...List.generate(
                      7,
                      (i) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Center(
                                child: Text(_days[i],
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                        color: (i + 1) ==
                                                TimeUtils.nowQatar().weekday
                                            ? primaryColor
                                            : Theme.of(context).hintColor))),
                          )),
                ],
              ),
              ...grouped.entries.map((entry) => TableRow(
                    decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: glassBorder))),
                    children: [
                      Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 24, vertical: 20),
                          child: Text(staffNames[entry.key] ?? entry.key,
                              style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color))),
                      ...List.generate(7, (i) {
                        final dayShifts = entry.value[i + 1] ?? const [];
                        final dayData =
                            dayShifts.isNotEmpty ? dayShifts.first : null;
                        return _shiftCell(
                            context,
                            dayData,
                            staffIds[entry.key] ?? entry.key,
                            staffNames[entry.key] ?? '',
                            staffEmails[entry.key] ?? '',
                            staffBranches[entry.key]?.toList() ?? [],
                            i + 1,
                            glassBorder,
                            extraCount:
                                dayShifts.length > 1 ? dayShifts.length - 1 : 0);
                      }),
                    ],
                  )),
            ]),
                );
                if (constraints.maxWidth < minWidth) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: table,
                  );
                }
                return table;
              },
            );
          },
        ),
      ]),
    );
  }

  Widget _legendItem(BuildContext context, String label, Color color) {
    return Row(children: [
      Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 8),
      Text(label.toUpperCase(),
          style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              color: Theme.of(context).hintColor)),
    ]);
  }

  Widget _shiftCell(
      BuildContext context,
      Map<String, dynamic>? data,
      String staffId,
      String staffName,
      String staffEmail,
      List<String> staffBranches,
      int dayOfWeek,
      Color glassBorder,
      {int extraCount = 0}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final vibrantPrimary =
        isDark ? Theme.of(context).colorScheme.primary : primaryColor;
    final isOff = data?['isOff'] == true;
    final hasShift = data != null;
    final baseLabel = !hasShift
        ? '—'
        : isOff
            ? 'OFF'
            : '${data['startTime'] ?? ''} - ${data['endTime'] ?? ''}';
    final label = extraCount > 0 ? '$baseLabel (+$extraCount)' : baseLabel;

    // ✅ Clean Inner Colors
    final cellColor = !hasShift
        ? Colors.transparent
        : isOff
            ? (isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB))
            : vibrantPrimary.withOpacity(isDark ? 0.18 : 0.1);
    final borderColor = !hasShift
        ? Colors.transparent
        : isOff
            ? glassBorder
            : vibrantPrimary.withOpacity(isDark ? 0.3 : 0.2);
    final textColor = !hasShift
        ? Theme.of(context).hintColor.withOpacity(isDark ? 0.4 : 0.3)
        : isOff
            ? Theme.of(context).hintColor.withOpacity(0.6)
            : vibrantPrimary;

    return Padding(
        padding: const EdgeInsets.all(4),
        child: InkWell(
          onTap: () {
            if (hasShift) {
              _showEditShiftDialog(
                  context, data, data['_docId'], staffService, userEmail);
            } else {
              _showAddShiftDialogForCell(context, staffId, staffEmail,
                  staffName, staffBranches, dayOfWeek);
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
            decoration: BoxDecoration(
                color: cellColor,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: borderColor)),
            child: Center(
                child: Text(label,
                    style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: textColor))),
          ),
        ));
  }

  void _showAddShiftDialog(BuildContext context) {
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    showDialog(
        context: context,
        builder: (ctx) => _ShiftFormDialog(
            staffService: staffService,
            branchIds: filterBranchIds,
            userEmail: userEmail));
  }

  void _showAddShiftDialogForCell(
      BuildContext context,
      String staffId,
      String staffEmail,
      String staffName,
      List<String> staffBranches,
      int dayOfWeek) {
    final scopedBranches = _normalizeBranchIds(staffBranches)
        .where((id) => filterBranchIds.isEmpty || filterBranchIds.contains(id))
        .toList();
    showDialog(
        context: context,
        builder: (ctx) => _ShiftFormDialog(
              staffService: staffService,
              branchIds:
                  scopedBranches.isEmpty ? staffBranches : scopedBranches,
              userEmail: userEmail,
              staffId: staffId,
              prefilledEmail: staffEmail,
              prefilledName: staffName,
              prefilledDay: dayOfWeek,
            ));
  }

  void _showEditShiftDialog(BuildContext context, Map<String, dynamic> data,
      String docId, StaffService staffService, String userEmail) {
    final shiftBranchIds = _branchIdsFrom(data['branchIds']);
    final editableBranchScope = filterBranchIds.isEmpty
        ? <String>[]
        : _normalizeBranchIds([...filterBranchIds, ...shiftBranchIds]);
    showDialog(
        context: context,
        builder: (ctx) => _ShiftFormDialog(
              staffService: staffService,
              branchIds: editableBranchScope,
              userEmail: userEmail,
              staffId: _safeString(data[
                  'staffId']), // Ensure staffId was stored in the shift doc
              existingShift: data, shiftDocId: docId,
            ));
  }
}

// =============================================================================
// TEAM ENTRY — Data class for unified Staff + Driver directory
// =============================================================================
class _TeamEntry {
  final Map<String, dynamic> data;
  final String id;
  final bool isDriver;

  const _TeamEntry(
      {required this.data, required this.id, required this.isDriver});
}


String _formatTime(DateTime dt) {
  final qat = TimeUtils.getRestaurantTime(dt);
  final h = qat.hour > 12 ? qat.hour - 12 : (qat.hour == 0 ? 12 : qat.hour);
  final m = qat.minute.toString().padLeft(2, '0');
  final ampm = qat.hour >= 12 ? 'PM' : 'AM';
  return '$h:$m $ampm';
}

DateTime? _parseDateTime(dynamic value) {
  if (value == null) return null;
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value.trim());
  return null;
}

bool _isActiveAttendanceSession(Map<String, dynamic> data) {
  final ci = _parseDateTime(data['clockIn']);
  final co = _parseDateTime(data['clockOut']);
  return ci != null && co == null;
}

bool _shouldReplaceAttendanceRecord(
  Map<String, dynamic> existing,
  Map<String, dynamic> candidate,
) {
  int rank(Map<String, dynamic> m) {
    final ci = _parseDateTime(m['clockIn']);
    final co = _parseDateTime(m['clockOut']);
    if (ci != null && co == null) return 3; // Active clocked-in session
    if (ci != null && co != null) return 2; // Real completed session
    return 1; // Non-punch status doc (absent/leave/holiday)
  }

  final existingRank = rank(existing);
  final candidateRank = rank(candidate);
  if (candidateRank != existingRank) return candidateRank > existingRank;

  final existingCi = _parseDateTime(existing['clockIn']);
  final candidateCi = _parseDateTime(candidate['clockIn']);
  if (candidateCi != null &&
      (existingCi == null || candidateCi.isAfter(existingCi))) {
    return true;
  }
  if (candidateCi != null && existingCi != null && candidateCi.isBefore(existingCi)) {
    return false;
  }

  final existingCo = _parseDateTime(existing['clockOut']);
  final candidateCo = _parseDateTime(candidate['clockOut']);
  if (candidateCo != null &&
      (existingCo == null || candidateCo.isAfter(existingCo))) {
    return true;
  }

  final existingUpd = _parseDateTime(existing['lastUpdated'] ?? existing['updatedAt']);
  final candidateUpd = _parseDateTime(candidate['lastUpdated'] ?? candidate['updatedAt']);
  if (candidateUpd != null &&
      (existingUpd == null || candidateUpd.isAfter(existingUpd))) {
    return true;
  }
  return false;
}

Map<String, dynamic> _safeMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return {
      for (final entry in value.entries)
        if (entry.key != null) entry.key.toString(): entry.value,
    };
  }
  return <String, dynamic>{};
}

String _safeString(dynamic value, {String fallback = ''}) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? fallback : text;
}

String _safeInitial(dynamic value) {
  final text = _safeString(value, fallback: 'U');
  return text.characters.first.toUpperCase();
}

num _safeNum(dynamic value) {
  if (value is num && value.isFinite) return value;
  return num.tryParse(value?.toString() ?? '') ?? 0;
}

TimeOfDay _safeTimeOfDay(dynamic value, TimeOfDay fallback) {
  final text = value?.toString().trim() ?? '';
  if (!_isValidClockTime(text)) return fallback;
  final parts = text.split(':');
  return TimeOfDay(
    hour: int.tryParse(parts[0]) ?? fallback.hour,
    minute: int.tryParse(parts[1]) ?? fallback.minute,
  );
}

List<String> _normalizeBranchIds(Iterable<dynamic> branchIds) {
  return branchIds
      .map((id) => id.toString().trim())
      .where((id) {
        if (id.isEmpty) return false;
        final lower = id.toLowerCase();
        return lower != 'all' &&
            lower != '*' &&
            lower != '__all_branches__';
      })
      .toSet()
      .toList()
    ..sort();
}

List<String> _branchIdsFrom(dynamic rawBranchIds) {
  if (rawBranchIds is Map) {
    return _normalizeBranchIds([
      ..._branchIdsFrom(rawBranchIds['branchIds']),
      ..._branchIdsFrom(rawBranchIds['assignedBranchIds']),
      ..._branchIdsFrom(rawBranchIds['branchId']),
    ]);
  }
  if (rawBranchIds is Iterable) return _normalizeBranchIds(rawBranchIds);
  if (rawBranchIds is String) {
    return _normalizeBranchIds(rawBranchIds.split(','));
  }
  return <String>[];
}

bool _hasBranchOverlap(dynamic rawBranchIds, List<String> filterBranchIds) {
  final filter = _normalizeBranchIds(filterBranchIds);
  if (filter.isEmpty) return true;
  final recordBranchIds = _branchIdsFrom(rawBranchIds);
  return recordBranchIds.any(filter.contains);
}

bool _isValidClockTime(String? value) {
  final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch((value ?? '').trim());
  if (match == null) return false;
  final hour = int.tryParse(match.group(1)!);
  final minute = int.tryParse(match.group(2)!);
  if (hour == null || minute == null) return false;
  return hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59;
}

// =============================================================================
// STAFF FORM DIALOG — Add / Edit (shared)
// =============================================================================
class _StaffFormDialog extends StatefulWidget {
  final StaffService staffService;
  final String currentUserEmail;
  final Map<String, dynamic>? existingData;
  final String? staffId;
  final bool attendanceEnabled;
  final bool payrollSalaryEnabled;

  const _StaffFormDialog(
      {required this.staffService,
      required this.currentUserEmail,
      required this.attendanceEnabled,
      required this.payrollSalaryEnabled,
      this.existingData,
      this.staffId});

  @override
  State<_StaffFormDialog> createState() => _StaffFormDialogState();
}

class _StaffFormDialogState extends State<_StaffFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameC = TextEditingController();
  final _emailC = TextEditingController();
  final _phoneC = TextEditingController();
  final _qidC = TextEditingController();
  final _passportC = TextEditingController();
  final _salaryC = TextEditingController();
  // Driver-specific controllers
  final _licenseC = TextEditingController();
  final _vehiclePlateC = TextEditingController();
  final _passwordC = TextEditingController(); // ✅ Added for auth
  final _posPinC = TextEditingController();
  bool _obscurePassword = true; // ✅ For sensitive field visibility
  bool _obscurePosPin = true;
  String _vehicleType = 'car';
  String _role = 'branch_admin';
  bool _isActive = true;
  List<String> _selectedBranches = [];
  bool _saving = false;
  DateTime _joiningDate = DateTime.now();

  // Working Hours Fields
  TimeOfDay _shiftStart = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _shiftEnd = const TimeOfDay(hour: 17, minute: 0);
  List<int> _workingDays = [1, 2, 3, 4, 5, 6];
  String _employmentType = 'full_time';
  final Map<String, bool> _screenPermissions = {};
  late final Stream<QuerySnapshot> _branchesStream =
      FirebaseFirestore.instance.collection('Branch').snapshots();

  // Per-day schedule — key = dayOfWeek (1=Mon … 7=Sun)
  // Each entry: {'isOff': bool, 'start': TimeOfDay, 'end': TimeOfDay}
  late Map<int, Map<String, dynamic>> _daySchedule;

  static const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  final List<Map<String, String>> _availablePermissions = [
    {'key': Permissions.canViewDashboard, 'label': 'Dashboard Analytics'},
    {'key': Permissions.canManagePOS, 'label': 'POS System'},
    {
      'key': Permissions.canViewKitchenDisplay,
      'label': 'Kitchen Display (KDS)',
    },
    {'key': Permissions.canManageOrders, 'label': 'Orders & Bills'},
    {'key': Permissions.canManageRiders, 'label': 'Riders'},
    {
      'key': Permissions.canManageManualAssignment,
      'label': 'Manual Assignment',
    },
    {'key': Permissions.canManageInventory, 'label': 'Inventory'},
    {'key': Permissions.canManageIngredients, 'label': 'Ingredients'},
    {
      'key': Permissions.canManagePurchases,
      'label': 'Procurement & Suppliers',
    },
    {
      'key': Permissions.canMakePurchaseOrder,
      'label': 'Can Make Purchase Order',
    },
    {'key': Permissions.canManageWaste, 'label': 'Waste Management'},
    {'key': Permissions.canManageExpenses, 'label': 'Expense Management'},
    {'key': Permissions.canManageWallet, 'label': 'Wallet Management'},
    {'key': Permissions.canManageStaff, 'label': 'Staff Management'},
    {'key': Permissions.canManageAttendance, 'label': 'Attendance Management'},
    {'key': Permissions.canManagePayroll, 'label': 'Payroll Management'},
    {'key': Permissions.canManageSettings, 'label': 'System Settings'},
    {'key': Permissions.canManageCoupons, 'label': 'Coupons'},
    {'key': Permissions.canManagePromotions, 'label': 'Promotions'},
    {'key': Permissions.canManageCustomerOutreach, 'label': 'Customer Outreach'},
    {'key': Permissions.canManageCentralKitchen, 'label': 'Central Kitchen'},
    {'key': Permissions.canManageAnalytics, 'label': 'Analytics & Reports'},
  ];

  bool get isEditing => widget.existingData != null;

  // Whether per-day shift times have been loaded from Firestore
  bool _shiftsLoaded = false;

  @override
  void initState() {
    super.initState();
    if (isEditing) {
      final d = widget.existingData!;
      _joiningDate = d['joiningDate'] is Timestamp
          ? (d['joiningDate'] as Timestamp).toDate()
          : (d['createdAt'] is Timestamp
              ? (d['createdAt'] as Timestamp).toDate()
              : DateTime.now());
      _nameC.text = _safeString(d['name']);
      _emailC.text = _safeString(d['email'], fallback: widget.staffId ?? '');
      _phoneC.text = _safeString(d['phone']);
      _qidC.text = _safeString(d['qid']);
      _passportC.text = _safeString(d['passportNumber']);
      final sal = d['salary'];
      _salaryC.text = (sal != null && sal != 0) ? sal.toString() : '';
      String rawRole = (d['role'] ??
              d['roleNormalized'] ??
              d['staffType'] ??
              'branch_admin')
          .toString();
      rawRole =
          rawRole.trim().toLowerCase().replaceAll(RegExp(r'[\s\-/]+'), '_');
      if (rawRole == 'superadmin') rawRole = 'super_admin';
      if (rawRole == 'branchadmin' || rawRole == 'branch_manager') {
        rawRole = 'branch_admin';
      }
      if (rawRole == 'store_manager') rawRole = 'manager';
      if (rawRole == 'store_supervisor' || rawRole == 'trainee_supervisor') {
        rawRole = 'supervisor';
      }
      if (rawRole == 'teamleader') rawRole = 'team_leader';
      if (rawRole == 'pos_user' ||
          rawRole == 'pos_operator' ||
          rawRole == 'pos_cashier' ||
          rawRole == 'waiter_cashier') {
        rawRole = 'cashier';
      }
      if (rawRole == 'kitchenhelper') rawRole = 'kitchen_helper';
      if (rawRole == 'kitchen' ||
          rawRole == 'kitchen_staff' ||
          rawRole == 'kitchenstaff') {
        rawRole = 'chef';
      }
      _role = rawRole;
      _isActive = d['isActive'] is bool ? d['isActive'] as bool : true;
      _selectedBranches = _branchIdsFrom(d);
      _employmentType = _safeString(d['employmentType'], fallback: 'full_time');
      if (d['workingDays'] is Iterable) {
        _workingDays = (d['workingDays'] as Iterable)
            .map((day) => day is num ? day.toInt() : int.tryParse('$day'))
            .whereType<int>()
            .where((day) => day >= 1 && day <= 7)
            .toSet()
            .toList()
          ..sort();
      }
      _shiftStart = _safeTimeOfDay(d['shiftStart'], _shiftStart);
      _shiftEnd = _safeTimeOfDay(d['shiftEnd'], _shiftEnd);
      final perms = _safeMap(d['permissions']);
      if (perms.isNotEmpty) {
        for (var key in perms.keys) {
          _screenPermissions[key] = perms[key] == true;
        }
      }
      // Load role-specific fields
      final rf = _safeMap(d['roleFields']);
      if (_role == 'driver') {
        _licenseC.text = _safeString(rf['licenseNumber']);
        _vehicleType = _safeString(rf['vehicleType'], fallback: 'car');
        _vehiclePlateC.text = _safeString(rf['vehiclePlateNumber']);
      }
      // Init with global defaults first, then overwrite from Firestore shift docs
      _initDaySchedule();
      if (widget.attendanceEnabled) {
        _loadShiftTimes(widget.staffId ?? _emailC.text.trim().toLowerCase());
      } else {
        _shiftsLoaded = true;
      }
    } else {
      _joiningDate = TimeUtils.nowQatar();
      _initDaySchedule();
      _applyRolePreset(_role, triggerSetState: false);
      _shiftsLoaded = true;
    }
  }

  void _applyRolePreset(String role, {bool triggerSetState = true}) {
    void apply() {
      _role = role;
      if (role == 'super_admin') {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) _screenPermissions[k] = true;
        }
      } else if (role == 'branch_admin') {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) {
            _screenPermissions[k] = k != Permissions.canManageSettings &&
                k != Permissions.canManagePayroll;
          }
        }
      } else if (role == 'manager') {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) _screenPermissions[k] = false;
        }
        _screenPermissions[Permissions.canViewDashboard] = true;
        _screenPermissions[Permissions.canManagePOS] = true;
        _screenPermissions[Permissions.canViewKitchenDisplay] = true;
        _screenPermissions[Permissions.canManageOrders] = true;
        _screenPermissions[Permissions.canManageInventory] = true;
        _screenPermissions[Permissions.canManagePurchases] = true;
        _screenPermissions[Permissions.canManageRiders] = true;
        _screenPermissions[Permissions.canManageAttendance] = true;
      } else if (role == 'supervisor' || role == 'team_leader') {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) _screenPermissions[k] = false;
        }
        _screenPermissions[Permissions.canViewDashboard] = true;
        _screenPermissions[Permissions.canManagePOS] = true;
        _screenPermissions[Permissions.canViewKitchenDisplay] = true;
        _screenPermissions[Permissions.canManageOrders] = true;
        _screenPermissions[Permissions.canManageAttendance] = true;
      } else if (role == 'cashier') {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) _screenPermissions[k] = false;
        }
        _screenPermissions[Permissions.canManagePOS] = true;
      } else if (role == 'chef' ||
          role == 'cook' ||
          role == 'kitchen_helper') {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) _screenPermissions[k] = false;
        }
        _screenPermissions[Permissions.canViewKitchenDisplay] = true;
      } else {
        for (final perm in _availablePermissions) {
          final k = perm['key'];
          if (k != null) _screenPermissions[k] = false;
        }
      }
    }

    if (triggerSetState) {
      setState(apply);
    } else {
      apply();
    }
  }

  /// Fetches per-day shift documents from Firestore and updates _daySchedule
  /// so the 7-day grid reflects the REAL stored times, not the global defaults.
  Future<void> _loadShiftTimes(String staffId) async {
    final email = _emailC.text.trim().toLowerCase();
    if (staffId.isEmpty && email.isEmpty) {
      if (mounted) setState(() => _shiftsLoaded = true);
      return;
    }
    try {
      var snap = await FirebaseFirestore.instance
          .collection('shifts')
          .where('staffEmail', isEqualTo: email)
          .get();
      if (snap.docs.isEmpty && staffId.isNotEmpty) {
        snap = await FirebaseFirestore.instance
            .collection('shifts')
            .where('staffId', isEqualTo: staffId)
            .get();
      }
      if (!mounted) return;
      setState(() {
        for (final doc in snap.docs) {
          final data = doc.data();
          final dow = (data['dayOfWeek'] as num?)?.toInt();
          if (dow == null || dow < 1 || dow > 7) continue;
          final startStr = data['startTime'] as String? ?? '';
          final endStr = data['endTime'] as String? ?? '';
          final isOff = data['isOff'] as bool? ?? false;
          TimeOfDay? start, end;
          if (startStr.contains(':')) {
            final pts = startStr.split(':');
            start = TimeOfDay(
                hour: int.tryParse(pts[0]) ?? 9,
                minute: int.tryParse(pts[1]) ?? 0);
          }
          if (endStr.contains(':')) {
            final pts = endStr.split(':');
            end = TimeOfDay(
                hour: int.tryParse(pts[0]) ?? 17,
                minute: int.tryParse(pts[1]) ?? 0);
          }
          _daySchedule[dow] = {
            'isOff': isOff,
            'start': start ?? _shiftStart,
            'end': end ?? _shiftEnd,
            'shiftType': (data['shiftType']?.toString().trim().isNotEmpty == true)
                ? data['shiftType'].toString().trim()
                : 'morning',
          };
        }
        _shiftsLoaded = true;
      });
    } catch (e) {
      debugPrint('[StaffFormDialog] Failed to load shift times for $staffId: $e');
      if (mounted) setState(() => _shiftsLoaded = true);
    }
  }

  void _initDaySchedule() {
    _daySchedule = {};
    for (int d = 1; d <= 7; d++) {
      final isOff = !_workingDays.contains(d);
      _daySchedule[d] = {
        'isOff': isOff,
        'start': _shiftStart,
        'end': _shiftEnd,
      };
    }
  }

  @override
  void dispose() {
    _nameC.dispose();
    _emailC.dispose();
    _phoneC.dispose();
    _qidC.dispose();
    _passportC.dispose();
    _salaryC.dispose();
    _licenseC.dispose();
    _vehiclePlateC.dispose();
    _passwordC.dispose(); // ✅ Clean up
    _posPinC.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final featureService = context.watch<AppFeatureService>();
    final effectiveAttendanceEnabled = FeatureAccessMatrix.forTab(
      AppTab.attendance,
    ).allowsOperational(featureService);
    final effectivePayrollSalaryEnabled = FeatureAccessMatrix.forTab(
      AppTab.payroll,
    ).allowsOperational(featureService);

    // Show a loader while shift times are being fetched from Firestore
    if (!_shiftsLoaded) {
      return AlertDialog(
        backgroundColor: cardBg,
        content: const SizedBox(
          height: 120,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(isEditing ? 'Edit Staff Member' : 'Add New Staff',
          style: const TextStyle(fontWeight: FontWeight.w800)),
      content: SizedBox(
          width: ResponsiveHelper.dialogConstraints(
            context,
            maxWidth: 680,
            maxHeight: 680,
          ).maxWidth,
          child: SingleChildScrollView(
              child: Form(
                  key: _formKey,
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // --- Basic Info ---
                        Row(children: [
                          Expanded(
                              child: TextFormField(
                                  controller: _nameC,
                                  decoration: _dec('Full Name', Icons.badge),
                                  validator: (v) =>
                                      v!.isEmpty ? 'Required' : null)),
                          const SizedBox(width: 16),
                          Expanded(
                              child: TextFormField(
                                  controller: _emailC,
                                  decoration: _dec('Email', Icons.email),
                                  enabled: !isEditing,
                                  validator: (v) => v!.isEmpty
                                      ? 'Required'
                                      : !v.contains('@')
                                          ? 'Invalid'
                                          : null)),
                        ]),
                        if (!isEditing) ...[
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _passwordC,
                            obscureText: _obscurePassword,
                            decoration: _dec(
                              (_role == 'cashier' || _role == 'chef')
                                  ? 'Password (optional if POS PIN set)'
                                  : 'Password',
                              Icons.lock,
                            ).copyWith(
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                  size: 20,
                                ),
                                onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword),
                              ),
                            ),
                            validator: (v) {
                              final clean = (v ?? '').trim();
                              if ((_role == 'cashier' || _role == 'chef') &&
                                  clean.isEmpty &&
                                  _posPinC.text.trim().isNotEmpty) {
                                return null;
                              }
                              return clean.length < 6
                                  ? 'Password must be at least 6 characters'
                                  : null;
                            },
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(children: [
                          Expanded(
                            child: TextFormField(
                              controller: _phoneC,
                              decoration: _dec('Phone', Icons.phone),
                              keyboardType: TextInputType.phone,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: TextFormField(
                              controller: _posPinC,
                              obscureText: _obscurePosPin,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(6),
                              ],
                              decoration: _dec(
                                isEditing &&
                                        (widget.existingData?['hasPosPin'] ==
                                            true)
                                    ? 'Reset POS PIN (4-6 digits)'
                                    : 'POS Login PIN (4-6 digits)',
                                Icons.pin_outlined,
                              ).copyWith(
                                helperText: isEditing &&
                                        (widget.existingData?['hasPosPin'] ==
                                            true)
                                    ? 'PIN set — leave blank to keep'
                                    : 'For fast keyboardless POS login',
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePosPin
                                        ? Icons.visibility_off
                                        : Icons.visibility,
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                      () => _obscurePosPin = !_obscurePosPin),
                                ),
                              ),
                              validator: (v) {
                                final clean = (v ?? '').trim();
                                if (clean.isEmpty) return null;
                                if (!RegExp(r'^\d{4,6}$').hasMatch(clean)) {
                                  return 'Must be 4 to 6 digits';
                                }
                                return null;
                              },
                            ),
                          ),
                        ]),
                        const SizedBox(height: 16),
                        // --- Identity & Compensation ---
                        Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(
                                effectivePayrollSalaryEnabled
                                    ? 'Identity & Compensation'
                                    : 'Identity',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary))),
                        Row(children: [
                          Expanded(
                              child: TextFormField(
                                  controller: _qidC,
                                  decoration: _dec('QID', Icons.credit_card))),
                          const SizedBox(width: 16),
                          Expanded(
                              child: TextFormField(
                                  controller: _passportC,
                                  decoration:
                                      _dec('Passport Number', Icons.book))),
                        ]),
                        const SizedBox(height: 16),
                        Row(children: [
                          if (effectivePayrollSalaryEnabled) ...[
                            if (context.watch<UserScopeService>().isSuperAdmin) ...[
                              Expanded(
                                child: TextFormField(
                                  controller: _salaryC,
                                  decoration: _dec(
                                    'Salary (${CurrencyFormatter.defaultSymbol.trim().isEmpty ? 'QAR' : CurrencyFormatter.defaultSymbol.trim()})',
                                    Icons.payments,
                                  ),
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                ),
                              ),
                              const SizedBox(width: 16),
                            ] else if (isEditing) ...[
                              Expanded(
                                child: InputDecorator(
                                  decoration: _dec(
                                    'Salary (${CurrencyFormatter.defaultSymbol.trim().isEmpty ? 'QAR' : CurrencyFormatter.defaultSymbol.trim()})',
                                    Icons.payments,
                                  ),
                                  child: Text('••••••',
                                      style: TextStyle(color: Theme.of(context).hintColor)),
                                ),
                              ),
                              const SizedBox(width: 16),
                            ],
                          ],
                          Expanded(
                            child: InkWell(
                              onTap: () async {
                                final picked = await showDatePicker(
                                  context: context,
                                  initialDate: _joiningDate,
                                  firstDate: DateTime(2020),
                                  lastDate: TimeUtils.nowQatar()
                                      .add(const Duration(days: 365 * 10)),
                                );
                                if (picked != null) {
                                  setState(() {
                                    _joiningDate = picked;
                                  });
                                }
                              },
                              child: InputDecorator(
                                decoration: _dec('Joining Date', Icons.calendar_month),
                                child: Text(
                                  DateFormat('yyyy-MM-dd').format(_joiningDate),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Theme.of(context).brightness == Brightness.dark
                                        ? Colors.white
                                        : Colors.black,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ]),
                        const SizedBox(height: 16),
                        // --- Role ---
                        Builder(builder: (ctx) {
                          final isSuperAdminUser = ctx.watch<UserScopeService>().isSuperAdmin;
                          final roleOptions = <DropdownMenuItem<String>>[
                            if (isSuperAdminUser)
                              const DropdownMenuItem(
                                  value: 'super_admin',
                                  child: Text('Super Admin')),
                            const DropdownMenuItem(
                                value: 'branch_admin',
                                child: Text('Branch Admin')),
                            const DropdownMenuItem(
                                value: 'manager', child: Text('Manager')),
                            const DropdownMenuItem(
                                value: 'supervisor', child: Text('Supervisor')),
                            const DropdownMenuItem(
                                value: 'team_leader',
                                child: Text('Team Leader')),
                            const DropdownMenuItem(
                                value: 'cashier',
                                child: Text('Cashier (POS Only)')),
                            const DropdownMenuItem(
                                value: 'chef',
                                child: Text('Chef (KDS Only)')),
                            const DropdownMenuItem(
                                value: 'cook',
                                child: Text('Cook (KDS Only)')),
                            const DropdownMenuItem(
                                value: 'kitchen_helper',
                                child: Text('Kitchen Helper')),
                            const DropdownMenuItem(
                                value: 'waiter', child: Text('Waiter')),
                            const DropdownMenuItem(
                                value: 'server', child: Text('Server')),
                            const DropdownMenuItem(
                                value: 'driver', child: Text('Driver')),
                          ];
                          final fallbackRole = isSuperAdminUser && _role == 'super_admin'
                              ? 'super_admin'
                              : (_role == 'super_admin' ? 'branch_admin' : _role);
                          return DropdownButtonFormField<String>(
                            value: SafeDropdown.value(
                              fallbackRole,
                              SafeDropdown.uniqueItems(roleOptions),
                              fallback: 'server',
                            ),
                            decoration: _dec('Role', Icons.work),
                            items: SafeDropdown.uniqueItems(roleOptions),
                            onChanged: (v) {
                              if (v != null) _applyRolePreset(v);
                            },
                          );
                        }),
                        if (_role == 'cashier' ||
                            _role == 'chef' ||
                            _role == 'cook' ||
                            _role == 'kitchen_helper') ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981)
                                  .withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: const Color(0xFF10B981)
                                    .withValues(alpha: 0.35),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.verified_user_outlined,
                                    size: 18, color: Color(0xFF059669)),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _role == 'cashier'
                                        ? 'POS Ordering Only — No Admin Access. Opens directly into full-screen POS.'
                                        : 'Kitchen Display (KDS) Only — No Admin Access. Opens directly into full-screen KDS.',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF065F46),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        // --- Driver-specific fields ---
                        if (_role == 'driver') ...[
                          const SizedBox(height: 16),
                          const Padding(
                              padding: EdgeInsets.only(bottom: 8),
                              child: Text('Driver Details',
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: Colors.orange))),
                          Row(children: [
                            Expanded(
                                child: TextFormField(
                                    controller: _licenseC,
                                    decoration: _dec(
                                        'License Number', Icons.directions_car),
                                    validator: (v) => v!.isEmpty
                                        ? 'Required for drivers'
                                        : null)),
                            const SizedBox(width: 16),
                            Expanded(
                                child: DropdownButtonFormField<String>(
                                    value: SafeDropdown.value(
                                      _vehicleType,
                                      SafeDropdown.uniqueItems(
                                        const <DropdownMenuItem<String>>[
                                          DropdownMenuItem(
                                              value: 'car', child: Text('Car')),
                                          DropdownMenuItem(
                                              value: 'bike',
                                              child: Text('Bike')),
                                          DropdownMenuItem(
                                              value: 'van', child: Text('Van')),
                                        ],
                                      ),
                                      fallback: 'bike',
                                    ),
                                    decoration: _dec(
                                        'Vehicle Type', Icons.local_shipping),
                                    items: SafeDropdown.uniqueItems(
                                      const <DropdownMenuItem<String>>[
                                        DropdownMenuItem(
                                            value: 'car', child: Text('Car')),
                                        DropdownMenuItem(
                                            value: 'bike', child: Text('Bike')),
                                        DropdownMenuItem(
                                            value: 'van', child: Text('Van')),
                                      ],
                                    ),
                                    onChanged: (v) =>
                                        setState(() => _vehicleType = v!))),
                          ]),
                          const SizedBox(height: 16),
                          TextFormField(
                              controller: _vehiclePlateC,
                              decoration: _dec('Vehicle Plate Number',
                                  Icons.confirmation_number),
                              validator: (v) =>
                                  v!.isEmpty ? 'Required for drivers' : null),
                        ],
                        const SizedBox(height: 16),
                        // --- Work Schedule & Employment (7-day grid) ---
                        if (effectiveAttendanceEnabled)
                          _buildScheduleSection(context),

                        if (isEditing) ...[
                          const SizedBox(height: 8),
                          SwitchListTile(
                              title: Text('Active'),
                              value: _isActive,
                              thumbColor: WidgetStateProperty.resolveWith((s) =>
                                  s.contains(WidgetState.selected)
                                      ? Theme.of(context).colorScheme.primary
                                      : null),
                              contentPadding: EdgeInsets.zero,
                              onChanged: (v) => setState(() => _isActive = v)),
                        ],
                        const SizedBox(height: 16),
                        Text('Branch Assignment',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Theme.of(context).colorScheme.primary)),
                        const SizedBox(height: 8),
                        Container(
                          height: 150,
                          decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF202124)
                                  : Colors.grey[50],
                              border: Border.all(
                                  color: Theme.of(context).dividerColor),
                              borderRadius: BorderRadius.circular(12)),
                          child: StreamBuilder<QuerySnapshot>(
                            stream: _branchesStream,
                            builder: (context, snapshot) {
                              if (snapshot.hasError) {
                                return Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(
                                      'Branches could not be loaded right now.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: theme.hintColor),
                                    ),
                                  ),
                                );
                              }
                              if (!snapshot.hasData) {
                                return Center(
                                    child: CircularProgressIndicator());
                              }
                              final userScope = context.watch<UserScopeService>();
                              final allDocs = snapshot.data!.docs;
                              final allowedDocs = userScope.isSuperAdmin
                                  ? allDocs
                                  : allDocs
                                      .where((doc) => userScope
                                          .branchIds
                                          .contains(doc.id))
                                      .toList();
                              return ListView(
                                  children: allowedDocs.map((doc) {
                                final branchData = _safeMap(doc.data());
                                final name = _safeString(branchData['name'],
                                    fallback: doc.id);
                                final id = doc.id;
                                return CheckboxListTile(
                                    title: Text(name),
                                    value: _selectedBranches.contains(id),
                                    activeColor:
                                        Theme.of(context).colorScheme.primary,
                                    dense: true,
                                    onChanged: (v) {
                                      setState(() {
                                        if (v == true) {
                                          _selectedBranches.add(id);
                                        } else {
                                          _selectedBranches.remove(id);
                                        }
                                      });
                                    });
                              }).toList());
                            },
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text('Screen Access / Permissions',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Theme.of(context).colorScheme.primary)),
                        const SizedBox(height: 8),
                        Container(
                          height: 200,
                          decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF202124)
                                  : Colors.grey[50],
                              border: Border.all(
                                  color: Theme.of(context).dividerColor),
                              borderRadius: BorderRadius.circular(12)),
                          child: ListView(
                            children: _availablePermissions
                                .where((permission) =>
                                    _permissionAllowedForTier(
                                        permission, featureService))
                                .map((perm) {
                              final isLockedPreset =
                                  _role == 'cashier' || _role == 'chef';
                              return CheckboxListTile(
                                title: Text(perm['label']!),
                                value:
                                    _screenPermissions[perm['key']!] ?? false,
                                activeColor:
                                    Theme.of(context).colorScheme.primary,
                                dense: true,
                                onChanged: isLockedPreset
                                    ? null
                                    : (v) {
                                        setState(() {
                                          _screenPermissions[perm['key']!] =
                                              v ?? false;
                                        });
                                      },
                              );
                            }).toList(),
                          ),
                        ),
                      ])))),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel', style: TextStyle(color: Colors.grey))),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
              padding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 12)),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : Text(isEditing ? 'Update' : 'Add Staff'),
        ),
      ],
    ),
    );
  }

  InputDecoration _dec(String label, IconData icon) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, size: 20, color: Theme.of(context).hintColor),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        filled: true,
        fillColor: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF202124)
            : Colors.grey[50],
        isDense: true,
      );

  bool _permissionAllowedForTier(
    Map<String, String> permission,
    AppFeatureService featureService,
  ) {
    final key = permission['key'];
    if (key == null) return false;
    return FeatureAccessMatrix.canAssignStaffPermission(
      featureService,
      key,
      isDevAdmin: false,
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedBranches.isEmpty) {
      showAppErrorDialog(context, Exception('Select at least one branch'));
      return;
    }
    setState(() => _saving = true);
    bool authCreated = false;
    bool firestoreCreated = false;
    final String email = _emailC.text.trim().toLowerCase();
    String password = _passwordC.text.trim();
    if (!isEditing && password.isEmpty && _posPinC.text.trim().isNotEmpty) {
      const chars =
          'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#\$%';
      final rng = Random.secure();
      password = List.generate(
        20,
        (_) => chars[rng.nextInt(chars.length)],
      ).join();
    }
    final authService = context.read<AuthService>();
    final userScope = context.read<UserScopeService>();
    final canEditSalary = userScope.isSuperAdmin;

    try {
      final featureService = context.read<AppFeatureService>();
      final effectiveAttendanceEnabled = FeatureAccessMatrix.forTab(
        AppTab.attendance,
      ).allowsOperational(featureService);
      final effectivePayrollSalaryEnabled = FeatureAccessMatrix.forTab(
        AppTab.payroll,
      ).allowsOperational(featureService);
      final permissions = Map<String, bool>.from(_screenPermissions);
      for (final permission in _availablePermissions) {
        final key = permission['key'];
        if (key == null) continue;
        if (!FeatureAccessMatrix.canAssignStaffPermission(
          featureService,
          key,
          isDevAdmin: false,
        )) {
          permissions[key] = false;
        }
      }

      final Map<String, dynamic> data = {
        'name': _nameC.text.trim(),
        'email': email,
        'phone': _phoneC.text.trim(),
        'role': _role,
        'qid': _qidC.text.trim(),
        'passportNumber': _passportC.text.trim(),
        if (effectivePayrollSalaryEnabled && canEditSalary)
          'salary': double.tryParse(_salaryC.text.trim()) ?? 0,
        'roleFields': {
          if (_role == 'driver') ...{
            'licenseNumber': _licenseC.text.trim(),
            'vehicleType': _vehicleType,
            'vehiclePlateNumber': _vehiclePlateC.text.trim(),
          },
        },
        'isActive': _isActive,
        'branchIds': _selectedBranches,
        'permissions': permissions,
        'joiningDate': Timestamp.fromDate(_joiningDate),
        if (effectiveAttendanceEnabled) ...{
          'employmentType': _employmentType,
          'workingDays': _daySchedule.entries
              .where((e) => !(e.value['isOff'] as bool))
              .map((e) => e.key)
              .toList(),
          'shiftStart':
              '${_shiftStart.hour.toString().padLeft(2, '0')}:${_shiftStart.minute.toString().padLeft(2, '0')}',
          'shiftEnd':
              '${_shiftEnd.hour.toString().padLeft(2, '0')}:${_shiftEnd.minute.toString().padLeft(2, '0')}',
        },
      };

      if (isEditing) {
        await widget.staffService
            .updateStaff(widget.staffId!, data, widget.currentUserEmail);
      } else {
        // ✅ ATOMIC STEP 1: Create Firebase Auth account
        final createdUser = await authService.createStaffAuth(email, password);
        authCreated = true;
        if (createdUser?.uid != null && createdUser!.uid.isNotEmpty) {
          data['uid'] = createdUser.uid;
        }

        // ✅ ATOMIC STEP 2: Create Firestore record
        await widget.staffService.addStaff(data, widget.currentUserEmail);
        firestoreCreated = true;
      }

      // ✅ ATOMIC STEP 3: Write shift documents only when Attendance is enabled.
      if (effectiveAttendanceEnabled) {
        final effectiveStaffId = widget.staffId ?? email;
        await _saveShifts(effectiveStaffId, email, _nameC.text.trim(), _selectedBranches);
      }

      // ✅ STEP 4: Save POS Login PIN server-side when provided.
      final posPin = _posPinC.text.trim();
      if (posPin.isNotEmpty) {
        await authService.setStaffPosPin(
          staffId: widget.staffId ?? email,
          pin: posPin,
        );
      }

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(isEditing ? '✅ Staff updated' : '✅ Staff added'),
            backgroundColor: Colors.green));
      }
    } catch (e) {
      // 🔄 ROLLBACK: If Firestore/Shift save fails after Auth succeeded, delete Auth account
      if (authCreated && !isEditing) {
        debugPrint(
            '⚠️ Firestore save failed, rolling back Auth account for $email');
        try {
          await authService.deleteStaffAuth(email, password);
        } catch (rollbackError) {
          debugPrint('❌ Critical: Auth Rollback failed: $rollbackError');
        }
      }
      if (firestoreCreated && !isEditing) {
        debugPrint(
            '⚠️ Shift save failed, rolling back Firestore staff document for $email');
        try {
          await FirebaseFirestore.instance.collection('staff').doc(email).delete();
        } catch (rollbackError) {
          debugPrint('❌ Critical: Firestore Rollback failed: $rollbackError');
        }
      }

      String errorMsg = e.toString();
      if (e is FirebaseAuthException) {
        switch (e.code) {
          case 'email-already-in-use':
            errorMsg = 'This email is already registered in Authentication.';
            break;
          case 'weak-password':
            errorMsg = 'The password is too weak.';
            break;
          case 'invalid-email':
            errorMsg = 'The email address is invalid.';
            break;
          case 'operation-not-allowed':
            errorMsg = 'Email/Password sign-in is not enabled in Firebase.';
            break;
        }
      }

      if (mounted) {
        showAppErrorDialog(context, Exception(errorMsg));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ── Writes / updates shift documents in the `shifts` collection atomically ──────────
  Future<void> _saveShifts(String staffId, String staffEmail, String staffName,
      List<String> branchIds) async {
    final db = FirebaseFirestore.instance;

    // Single query for all existing shifts for this staff member (by email or staffId)
    var existingSnap = await db
        .collection('shifts')
        .where('staffEmail', isEqualTo: staffEmail)
        .get();
    if (existingSnap.docs.isEmpty && staffId != staffEmail) {
      existingSnap = await db
          .collection('shifts')
          .where('staffId', isEqualTo: staffId)
          .get();
    }

    final Map<int, DocumentReference> existingByDow = {};
    for (final doc in existingSnap.docs) {
      final dow = (doc.data()['dayOfWeek'] as num?)?.toInt();
      if (dow != null) existingByDow[dow] = doc.reference;
    }

    final batch = db.batch();
    for (int dow = 1; dow <= 7; dow++) {
      final entry = _daySchedule[dow]!;
      final isOff = entry['isOff'] as bool;
      final start = entry['start'] as TimeOfDay;
      final end = entry['end'] as TimeOfDay;
      final startStr =
          '${start.hour.toString().padLeft(2, '0')}:${start.minute.toString().padLeft(2, '0')}';
      final endStr =
          '${end.hour.toString().padLeft(2, '0')}:${end.minute.toString().padLeft(2, '0')}';

      final existingRef = existingByDow[dow];
      final preservedShiftType =
          (entry['shiftType']?.toString().trim().isNotEmpty == true)
              ? entry['shiftType'].toString().trim()
              : 'morning';
      if (existingRef != null) {
        batch.update(existingRef, {
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'isOff': isOff,
          'startTime': startStr,
          'endTime': endStr,
          'branchIds': branchIds,
          'shiftType': preservedShiftType,
          'employmentType': _employmentType,
          'lastUpdated': FieldValue.serverTimestamp(),
        });
      } else {
        final newDoc = db.collection('shifts').doc();
        batch.set(newDoc, {
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'branchIds': branchIds,
          'dayOfWeek': dow,
          'startTime': startStr,
          'endTime': endStr,
          'shiftType': preservedShiftType,
          'employmentType': _employmentType,
          'isOff': isOff,
          'createdAt': FieldValue.serverTimestamp(),
          'createdBy': widget.currentUserEmail,
        });
      }
    }
    await batch.commit();

    // Sync today's schedule immediately if they are actively clocked in or have a record for today
    final todayDow = TimeUtils.nowQatar().weekday;
    final todayEntry = _daySchedule[todayDow]!;
    final todayStart = todayEntry['start'] as TimeOfDay;
    final todayEnd = todayEntry['end'] as TimeOfDay;
    final startStr =
        '${todayStart.hour.toString().padLeft(2, '0')}:${todayStart.minute.toString().padLeft(2, '0')}';
    final endStr =
        '${todayEnd.hour.toString().padLeft(2, '0')}:${todayEnd.minute.toString().padLeft(2, '0')}';

    await widget.staffService.syncShiftToTodayAttendance(
      staffId: staffId,
      dayOfWeek: todayDow,
      newStart: startStr,
      newEnd: endStr,
      branchIds: branchIds,
      updatedBy: widget.currentUserEmail,
    );
  }

  // ── 7-day schedule grid widget ───────────────────────────────────────────
  Widget _buildScheduleSection(BuildContext context) {
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section header + employment type inline
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Work Schedule & Employment',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.primary)),
                  const SizedBox(height: 2),
                  Text(
                      'Set working hours for each day. Toggle OFF to mark a day off.',
                      style: TextStyle(fontSize: 11, color: theme.hintColor)),
                ],
              ),
            ),
            const SizedBox(width: 16),
            SizedBox(
              width: 170,
              child: DropdownButtonFormField<String>(
                value: SafeDropdown.value(
                  _employmentType,
                  SafeDropdown.uniqueItems(
                    const <DropdownMenuItem<String>>[
                      DropdownMenuItem(
                          value: 'full_time', child: Text('Full-Time')),
                      DropdownMenuItem(
                          value: 'part_time', child: Text('Part-Time')),
                      DropdownMenuItem(
                          value: 'contract', child: Text('Contract')),
                    ],
                  ),
                  fallback: 'full_time',
                ),
                decoration: _dec('Type', Icons.work_outline),
                items: SafeDropdown.uniqueItems(
                  const <DropdownMenuItem<String>>[
                    DropdownMenuItem(
                        value: 'full_time', child: Text('Full-Time')),
                    DropdownMenuItem(
                        value: 'part_time', child: Text('Part-Time')),
                    DropdownMenuItem(
                        value: 'contract', child: Text('Contract')),
                  ],
                ),
                onChanged: (v) => setState(() => _employmentType = v!),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Apply-to-all quick action
        Row(
          children: [
            Text('Quick Apply: ',
                style: TextStyle(fontSize: 11, color: theme.hintColor)),
            _quickApplyChip(context, 'Mon–Fri', [1, 2, 3, 4, 5], [6, 7]),
            const SizedBox(width: 6),
            _quickApplyChip(context, 'Mon–Sat', [1, 2, 3, 4, 5, 6], [7]),
            const SizedBox(width: 6),
            _quickApplyChip(context, 'All 7', [1, 2, 3, 4, 5, 6, 7], []),
          ],
        ),
        const SizedBox(height: 12),

        // Grid header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withOpacity(0.04)
                : Colors.grey.withOpacity(0.07),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
          ),
          child: Row(
            children: [
              const SizedBox(width: 40),
              const Expanded(
                  flex: 1,
                  child: Text('DAY',
                      style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                          color: Colors.grey))),
              Expanded(
                  flex: 2,
                  child: Text('START',
                      style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                          color: Colors.grey))),
              Expanded(
                  flex: 2,
                  child: Text('END',
                      style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                          color: Colors.grey))),
              const SizedBox(width: 60),
            ],
          ),
        ),

        // Day rows
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: theme.dividerColor),
            borderRadius:
                const BorderRadius.vertical(bottom: Radius.circular(12)),
          ),
          child: Column(
            children: List.generate(7, (i) {
              final dow = i + 1;
              final entry = _daySchedule[dow]!;
              final isOff = entry['isOff'] as bool;
              final start = entry['start'] as TimeOfDay;
              final end = entry['end'] as TimeOfDay;
              final isLast = dow == 7;

              return Container(
                decoration: BoxDecoration(
                  border: isLast
                      ? null
                      : Border(bottom: BorderSide(color: theme.dividerColor)),
                  color: isOff
                      ? (isDark
                          ? Colors.white.withOpacity(0.02)
                          : Colors.grey.withOpacity(0.03))
                      : Colors.transparent,
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    // On/Off switch
                    SizedBox(
                      width: 40,
                      child: Transform.scale(
                        scale: 0.8,
                        child: Switch(
                          value: !isOff,
                          thumbColor: WidgetStateProperty.resolveWith((s) =>
                              s.contains(WidgetState.selected)
                                  ? Theme.of(context).colorScheme.primary
                                  : null),
                          onChanged: (v) => setState(() {
                            _daySchedule[dow]!['isOff'] = !v;
                          }),
                        ),
                      ),
                    ),

                    // Day name
                    Expanded(
                      flex: 1,
                      child: Text(
                        _dayNames[i],
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: isOff
                                ? theme.hintColor
                                : theme.textTheme.bodyLarge?.color),
                      ),
                    ),

                    // Start time
                    Expanded(
                      flex: 2,
                      child: isOff
                          ? Text('Day Off',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: theme.hintColor.withOpacity(0.5),
                                  fontStyle: FontStyle.italic))
                          : InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                final t = await showTimePicker(
                                    context: context, initialTime: start);
                                if (t != null) {
                                  setState(() {
                                    _daySchedule[dow]!['start'] = t;
                                  });
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                                margin: const EdgeInsets.only(right: 8),
                                decoration: BoxDecoration(
                                  color: primaryColor.withOpacity(0.06),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: primaryColor.withOpacity(0.2)),
                                ),
                                child: Row(children: [
                                  Icon(Icons.access_time,
                                      size: 13, color: primaryColor),
                                  const SizedBox(width: 5),
                                  Text(start.format(context),
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: theme
                                              .textTheme.bodyLarge?.color)),
                                ]),
                              ),
                            ),
                    ),

                    // End time
                    Expanded(
                      flex: 2,
                      child: isOff
                          ? const SizedBox.shrink()
                          : InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                final t = await showTimePicker(
                                    context: context, initialTime: end);
                                if (t != null) {
                                  setState(() {
                                    _daySchedule[dow]!['end'] = t;
                                  });
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                                margin: const EdgeInsets.only(right: 8),
                                decoration: BoxDecoration(
                                  color: Colors.red.withOpacity(0.05),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: Colors.red.withOpacity(0.2)),
                                ),
                                child: Row(children: [
                                  Icon(Icons.access_time_filled,
                                      size: 13, color: Colors.red.shade400),
                                  const SizedBox(width: 5),
                                  Text(end.format(context),
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: theme
                                              .textTheme.bodyLarge?.color)),
                                ]),
                              ),
                            ),
                    ),

                    // Hours badge
                    SizedBox(
                      width: 60,
                      child: isOff
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                  color: theme.hintColor.withOpacity(0.08),
                                  borderRadius: BorderRadius.circular(6)),
                              child: const Text('OFF',
                                  style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w900,
                                      color: Colors.grey)))
                          : Builder(builder: (_) {
                              final startMins = start.hour * 60 + start.minute;
                              final endMins = end.hour * 60 + end.minute;
                              var diff = endMins - startMins;
                              if (diff < 0) diff += 24 * 60;
                              final hrs = diff ~/ 60;
                              final mins = diff % 60;
                              final label = diff > 0
                                  ? (mins > 0 ? '${hrs}h ${mins}m' : '${hrs}h')
                                  : '—';
                              return Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 3),
                                  decoration: BoxDecoration(
                                      color: primaryColor.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(6)),
                                  child: Text(label,
                                      style: TextStyle(
                                          fontSize: 9,
                                          fontWeight: FontWeight.w900,
                                          color: primaryColor)));
                            }),
                    ),
                  ],
                ),
              );
            }),
          ),
        ),
      ],
    );
  }

  Widget _quickApplyChip(BuildContext context, String label, List<int> workDays,
      List<int> offDays) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () {
        setState(() {
          for (final d in workDays) {
            _daySchedule[d]!['isOff'] = false;
          }
          for (final d in offDays) {
            _daySchedule[d]!['isOff'] = true;
          }
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
            border: Border.all(color: primaryColor.withOpacity(0.3)),
            borderRadius: BorderRadius.circular(20)),
        child: Text(label,
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: primaryColor)),
      ),
    );
  }
}

// =============================================================================
// SHIFT FORM DIALOG
// =============================================================================
class _ShiftFormDialog extends StatefulWidget {
  final StaffService staffService;
  final List<String> branchIds;
  final String userEmail;
  final String? staffId; // The staff identifier (doc ID)
  final String? prefilledEmail;
  final String? prefilledName;
  final int? prefilledDay;
  final Map<String, dynamic>? existingShift;
  final String? shiftDocId;

  const _ShiftFormDialog({
    required this.staffService,
    required this.branchIds,
    required this.userEmail,
    this.staffId,
    this.prefilledEmail,
    this.prefilledName,
    this.prefilledDay,
    this.existingShift,
    this.shiftDocId,
  });

  @override
  State<_ShiftFormDialog> createState() => _ShiftFormDialogState();
}

class _ShiftFormDialogState extends State<_ShiftFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _emailC = TextEditingController();
  final _nameC = TextEditingController();
  String? _selectedStaffId;
  int _dayOfWeek = 1;
  String _startTime = '08:00';
  String _endTime = '16:00';
  String _shiftType = 'morning';
  bool _isOff = false;
  bool _saving = false;
  List<String> _selectedBranches = [];
  late final Stream<QuerySnapshot> _staffListStream;
  late final Stream<QuerySnapshot> _shiftBranchesStream =
      FirebaseFirestore.instance.collection('Branch').snapshots();

  bool get isEditing => widget.existingShift != null;

  static const _dayNames = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday'
  ];
  static const _shiftTypes = [
    'morning',
    'afternoon',
    'evening',
    'night',
    'split'
  ];

  @override
  void initState() {
    super.initState();
    if (isEditing) {
      final d = widget.existingShift!;
      _selectedStaffId = d['staffId'];
      _emailC.text = d['staffEmail'] ?? '';
      _nameC.text = d['staffName'] ?? '';
      _dayOfWeek = d['dayOfWeek'] ?? 1;
      _startTime = d['startTime'] ?? '08:00';
      _endTime = d['endTime'] ?? '16:00';
      _shiftType = d['shiftType'] ?? 'morning';
      if (!_shiftTypes.contains(_shiftType)) {
        _shiftType = 'morning';
      }
      _isOff = d['isOff'] ?? false;
      _selectedBranches = List<String>.from(d['branchIds'] ?? []);
    } else {
      _selectedStaffId = widget.staffId;
      _emailC.text = widget.prefilledEmail ?? '';
      _nameC.text = widget.prefilledName ?? '';
      _dayOfWeek = widget.prefilledDay ?? 1;
      _selectedBranches = List<String>.from(widget.branchIds);
    }
    _staffListStream =
        widget.staffService.getStaffStream(branchIds: widget.branchIds);
  }

  @override
  void dispose() {
    _emailC.dispose();
    _nameC.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;

    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(isEditing ? 'Edit Shift' : 'Add Shift'),
      content: SizedBox(
          width: ResponsiveHelper.dialogConstraints(
            context,
            maxWidth: 400,
            maxHeight: 560,
          ).maxWidth,
          child: SingleChildScrollView(
              child: Form(
                  key: _formKey,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (!isEditing && widget.prefilledEmail == null) ...[
                      StreamBuilder<QuerySnapshot>(
                        stream: _staffListStream,
                        builder: (context, snapshot) {
                          if (snapshot.hasError) {
                            return Text(
                              'Could not load staff list.',
                              style: TextStyle(color: Theme.of(context).colorScheme.error),
                            );
                          }
                          if (!snapshot.hasData) {
                            return const Padding(
                                padding: EdgeInsets.all(8),
                                child: CircularProgressIndicator());
                          }
                          final staffList = snapshot.data!.docs
                              .map((doc) {
                                final data = _safeMap(doc.data());
                                return {...data, 'id': doc.id};
                              })
                              .where((staff) => _hasBranchOverlap(
                                  staff['branchIds'], widget.branchIds))
                              .toList();
                          final staffItems = SafeDropdown.uniqueItems(
                            staffList.map(
                              (s) => DropdownMenuItem<String>(
                                value: _safeString(s['id']),
                                child: Text(
                                  '${_safeString(s['name'], fallback: 'Staff')} (${_safeString(s['email'], fallback: _safeString(s['id']))})',
                                ),
                              ),
                            ),
                          );
                          return DropdownButtonFormField<String>(
                            decoration: const InputDecoration(
                                labelText: 'Select Staff Member',
                                isDense: true),
                            value: SafeDropdown.value(
                                _selectedStaffId, staffItems),
                            items: staffItems,
                            onChanged: (val) {
                              if (val != null) {
                                final selected = staffList.cast<Map<String, dynamic>?>().firstWhere(
                                      (s) => s?['id'] == val,
                                      orElse: () => null,
                                    );
                                if (selected == null) return;
                                setState(() {
                                  _selectedStaffId = val;
                                  _emailC.text = _safeString(selected['email']);
                                  _nameC.text = _safeString(selected['name'],
                                      fallback: 'Unknown');
                                });
                              }
                            },
                            validator: (v) =>
                                v == null || v.isEmpty ? 'Required' : null,
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                    ],
                    DropdownButtonFormField<int>(
                      value: SafeDropdown.value(
                        _dayOfWeek,
                        SafeDropdown.uniqueItems(
                          List.generate(
                            7,
                            (i) => DropdownMenuItem<int>(
                                value: i + 1, child: Text(_dayNames[i])),
                          ),
                        ),
                        fallback: 1,
                      ),
                      decoration: const InputDecoration(
                          labelText: 'Day of Week', isDense: true),
                      items: SafeDropdown.uniqueItems(
                        List.generate(
                          7,
                          (i) => DropdownMenuItem<int>(
                              value: i + 1, child: Text(_dayNames[i])),
                        ),
                      ),
                      onChanged: isEditing
                          ? null
                          : (v) => setState(() => _dayOfWeek = v!),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                        title: Text('Day Off'),
                        value: _isOff,
                        thumbColor: WidgetStateProperty.resolveWith((s) =>
                            s.contains(WidgetState.selected)
                                ? Theme.of(context).colorScheme.primary
                                : null),
                        contentPadding: EdgeInsets.zero,
                        onChanged: (v) => setState(() => _isOff = v)),
                    if (!_isOff) ...[
                      const SizedBox(height: 12),
                      Row(children: [
                        Expanded(
                            child: TextFormField(
                                initialValue: _startTime,
                                decoration: const InputDecoration(
                                    labelText: 'Start (HH:MM)', isDense: true),
                                onChanged: (v) => _startTime = v,
                                validator: (v) {
                                  if ((v ?? '').trim().isEmpty) {
                                    return 'Required';
                                  }
                                  return _isValidClockTime(v!)
                                      ? null
                                      : 'Use HH:MM';
                                })),
                        const SizedBox(width: 12),
                        Expanded(
                            child: TextFormField(
                                initialValue: _endTime,
                                decoration: const InputDecoration(
                                    labelText: 'End (HH:MM)', isDense: true),
                                onChanged: (v) => _endTime = v,
                                validator: (v) {
                                  if ((v ?? '').trim().isEmpty) {
                                    return 'Required';
                                  }
                                  return _isValidClockTime(v!)
                                      ? null
                                      : 'Use HH:MM';
                                })),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                          value: SafeDropdown.value(
                            _shiftType,
                            SafeDropdown.uniqueItems(
                              _shiftTypes.map(
                                (t) => DropdownMenuItem<String>(
                                  value: t,
                                  child:
                                      Text(t[0].toUpperCase() + t.substring(1)),
                                ),
                              ),
                            ),
                            fallback: _shiftTypes.isNotEmpty
                                ? _shiftTypes.first
                                : null,
                          ),
                          decoration: const InputDecoration(
                              labelText: 'Shift Type', isDense: true),
                          items: SafeDropdown.uniqueItems(
                            _shiftTypes.map(
                              (t) => DropdownMenuItem<String>(
                                value: t,
                                child:
                                    Text(t[0].toUpperCase() + t.substring(1)),
                              ),
                            ),
                          ),
                          onChanged: (v) => setState(() => _shiftType = v!)),
                    ],
                    const SizedBox(height: 16),
                    Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Shift Branch',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: Theme.of(context).colorScheme.primary))),
                    const SizedBox(height: 8),
                    Container(
                      height: 150,
                      decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF202124)
                              : Colors.grey[50],
                          border:
                              Border.all(color: Theme.of(context).dividerColor),
                          borderRadius: BorderRadius.circular(12)),
                      child: StreamBuilder<QuerySnapshot>(
                        stream: _shiftBranchesStream,
                        builder: (context, snapshot) {
                          if (snapshot.hasError) {
                            return Center(
                              child: Text(
                                'Branches could not load.',
                                style: TextStyle(color: Theme.of(context).hintColor),
                              ),
                            );
                          }
                          if (!snapshot.hasData) {
                            return const Center(child: CircularProgressIndicator());
                          }
                          final branches = snapshot.data!.docs.where((doc) {
                            return widget.branchIds.isEmpty ||
                                widget.branchIds.contains(doc.id);
                          }).toList();
                          return ListView(
                              children: branches.map((doc) {
                            final branchData = _safeMap(doc.data());
                            final name =
                                _safeString(branchData['name'], fallback: doc.id);
                            final id = doc.id;
                            return CheckboxListTile(
                                title: Text(name),
                                value: _selectedBranches.contains(id),
                                activeColor:
                                    Theme.of(context).colorScheme.primary,
                                dense: true,
                                onChanged: (v) {
                                  setState(() {
                                    if (v == true) {
                                      _selectedBranches.add(id);
                                    } else {
                                      _selectedBranches.remove(id);
                                    }
                                  });
                                });
                          }).toList());
                        },
                      ),
                    ),
                  ])))),
      actions: [
        if (isEditing)
          TextButton(
              onPressed: _saving
                  ? null
                  : () async {
                final messenger = ScaffoldMessenger.of(context);
                final nav = Navigator.of(context);
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Delete Shift?'),
                    content: const Text(
                        'Are you sure you want to delete this scheduled shift? This action cannot be undone.'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(c, false),
                        child: const Text('Cancel'),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red),
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('Delete',
                            style: TextStyle(color: Colors.white)),
                      ),
                    ],
                  ),
                );
                if (confirm != true || !mounted) return;
                try {
                  await widget.staffService.deleteShift(widget.shiftDocId!);
                  nav.pop();
                  messenger.showSnackBar(const SnackBar(
                      content: Text('Shift deleted'),
                      backgroundColor: Colors.orange));
                } catch (e) {
                  if (context.mounted) {
                    await showAttendanceErrorDialog(context, e,
                        title: 'Delete Failed');
                  }
                }
              },
              child: const Text('Delete', style: TextStyle(color: Colors.red))),
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel', style: TextStyle(color: Colors.grey))),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.primary,
            foregroundColor: Theme.of(context).colorScheme.onPrimary,
          ),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : Text(isEditing ? 'Update' : 'Add'),
        ),
      ],
    ),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    if (!_formKey.currentState!.validate()) return;
    final normalizedBranches = _normalizeBranchIds(_selectedBranches);
    if (normalizedBranches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Select at least one branch for this shift')));
      return;
    }
    if (!_isOff &&
        (!_isValidClockTime(_startTime) || !_isValidClockTime(_endTime))) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Shift times must use valid 24-hour HH:MM format'),
          backgroundColor: Colors.orange));
      return;
    }
    String padClock(String raw) {
      final parts = raw.trim().split(':');
      if (parts.length != 2) return raw.trim();
      final h = (int.tryParse(parts[0]) ?? 0).clamp(0, 23);
      final m = (int.tryParse(parts[1]) ?? 0).clamp(0, 59);
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
    }

    setState(() => _saving = true);
    try {
      final paddedStart = padClock(_startTime);
      final paddedEnd = padClock(_endTime);
      if (isEditing) {
        await widget.staffService.updateShift(widget.shiftDocId!, {
          'startTime': paddedStart,
          'endTime': paddedEnd,
          'shiftType': _shiftType,
          'isOff': _isOff,
          'branchIds': normalizedBranches,
        });
      } else {
        final cleanEmail = _emailC.text.trim().toLowerCase();
        final effectiveStaffId =
            (_selectedStaffId != null && _selectedStaffId!.isNotEmpty)
                ? _selectedStaffId!
                : cleanEmail;
        await widget.staffService.addShift(
          staffId: effectiveStaffId,
          staffEmail: cleanEmail,
          staffName: _nameC.text.trim(),
          branchIds: normalizedBranches,
          dayOfWeek: _dayOfWeek,
          startTime: paddedStart,
          endTime: paddedEnd,
          shiftType: _shiftType,
          isOff: _isOff,
          createdBy: widget.userEmail,
        );
      }
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(isEditing ? '✅ Shift updated' : '✅ Shift added'),
            backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

// ✅ Fix: _SalaryCell — salary masked by default, revealed on tap, gated on isSuperAdmin
class _SalaryCell extends StatefulWidget {
  final num salary;
  const _SalaryCell({required this.salary});

  @override
  State<_SalaryCell> createState() => _SalaryCellState();
}

class _SalaryCellState extends State<_SalaryCell> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final isSuperAdmin = context.watch<UserScopeService>().isSuperAdmin;
    if (!isSuperAdmin || widget.salary <= 0) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Text('—', style: TextStyle(fontSize: 12, color: Colors.grey)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: GestureDetector(
        onTap: () => setState(() => _revealed = !_revealed),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _revealed
                  ? CurrencyFormatter.format(widget.salary.toDouble(), null, 0)
                  : '••••',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _revealed
                    ? Colors.green.shade700
                    : Theme.of(context).hintColor,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              _revealed ? Icons.visibility_off : Icons.visibility,
              size: 12,
              color: Theme.of(context).hintColor,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Attendance Regularization Dialog — Staff Management Screen
// ─────────────────────────────────────────────────────────────────────────────

class _StaffAttendanceRegularizeDialog extends StatefulWidget {
  final String staffId;
  final String staffEmail;
  final String staffName;
  final StaffService staffService;
  final String managerEmail;

  const _StaffAttendanceRegularizeDialog({
    required this.staffId,
    this.staffEmail = '',
    required this.staffName,
    required this.staffService,
    required this.managerEmail,
  });

  @override
  State<_StaffAttendanceRegularizeDialog> createState() =>
      _StaffAttendanceRegularizeDialogState();
}

class _StaffAttendanceRegularizeDialogState
    extends State<_StaffAttendanceRegularizeDialog> {
  bool _loading = true;
  String? _loadError;
  List<Map<String, dynamic>> _records = [];
  Map<String, dynamic>? _selectedRecord;
  String? _selectedDocId;

  final _reasonCtrl = TextEditingController();
  TimeOfDay? _newClockIn;
  TimeOfDay? _newClockOut;
  String _newStatus = 'regularized';
  bool _saving = false;

  static const _statuses = [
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
    _loadRecentRecords();
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRecentRecords() async {
    try {
      var snap = await FirebaseFirestore.instance
          .collection('attendance')
          .where('staffId', isEqualTo: widget.staffId)
          .orderBy('date', descending: true)
          .limit(14)
          .get();
      final cleanEmail = widget.staffEmail.trim().toLowerCase();
      if (snap.docs.isEmpty &&
          cleanEmail.isNotEmpty &&
          cleanEmail != widget.staffId.trim().toLowerCase()) {
        snap = await FirebaseFirestore.instance
            .collection('attendance')
            .where('staffEmail', isEqualTo: cleanEmail)
            .orderBy('date', descending: true)
            .limit(14)
            .get();
      }
      if (!mounted) return;
      setState(() {
        _loadError = null;
        _records =
            snap.docs.map((d) => {...(d.data()), '_docId': d.id}).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError =
            'Could not load attendance history right now. Please check permissions or try again.';
        _loading = false;
      });
    }
  }

  String _recordDateLabel(Map<String, dynamic> rec) {
    final raw = rec['date'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    final dt = _parseDateTime(raw);
    if (dt != null) {
      final qat = TimeUtils.getRestaurantTime(dt);
      return DateFormat('yyyy-MM-dd').format(qat);
    }
    return '';
  }

  void _selectRecord(Map<String, dynamic> rec) {
    setState(() {
      _selectedRecord = rec;
      _selectedDocId = rec['_docId'] as String?;
      _newStatus = rec['status']?.toString() ?? 'regularized';
      final ci = _parseDateTime(rec['clockIn']);
      final co = _parseDateTime(rec['clockOut']);
      _newClockIn =
          ci != null ? TimeOfDay.fromDateTime(TimeUtils.getRestaurantTime(ci)) : null;
      _newClockOut =
          co != null ? TimeOfDay.fromDateTime(TimeUtils.getRestaurantTime(co)) : null;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_selectedDocId == null) return;
    if (_selectedRecord?['payrollLocked'] == true) {
      showAppErrorDialog(
          context,
          Exception(
              'This attendance record is payroll-locked and cannot be modified.'));
      return;
    }
    if (_reasonCtrl.text.trim().isEmpty) {
      showAppErrorDialog(context, Exception('Reason is required'));
      return;
    }
    setState(() => _saving = true);
    try {
      DateTime baseDate;
      final ciDt = _parseDateTime(_selectedRecord!['clockIn']);
      if (ciDt != null) {
        baseDate = TimeUtils.getRestaurantTime(ciDt);
      } else {
        final dateStr = _recordDateLabel(_selectedRecord!);
        final createdAtDt = _parseDateTime(_selectedRecord!['createdAt']);
        if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateStr)) {
          final parts = dateStr.split('-');
          baseDate = TimeUtils.restaurantDateTime(
            int.parse(parts[0]),
            int.parse(parts[1]),
            int.parse(parts[2]),
          );
        } else if (createdAtDt != null) {
          baseDate = TimeUtils.getRestaurantTime(createdAtDt);
        } else {
          baseDate = TimeUtils.nowQatar();
        }
      }

      DateTime? newCi;
      DateTime? newCo;
      if (_newClockIn != null) {
        newCi = TimeUtils.restaurantDateTime(baseDate.year, baseDate.month,
            baseDate.day, _newClockIn!.hour, _newClockIn!.minute);
      }
      if (_newClockOut != null) {
        newCo = TimeUtils.restaurantDateTime(baseDate.year, baseDate.month,
            baseDate.day, _newClockOut!.hour, _newClockOut!.minute);
        // Fix overnight shift: if clock-out is before clock-in, add 1 day
        if (newCi != null && newCo.isBefore(newCi)) {
          newCo = newCo.add(const Duration(days: 1));
        }
      }
      await widget.staffService.regularizeRecord(
        docId: _selectedDocId!,
        managerId: widget.managerEmail,
        reason: _reasonCtrl.text.trim(),
        newClockIn: newCi,
        newClockOut: newCo,
        newStatus: _newStatus,
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Attendance record updated'),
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

  String _fmtTs(dynamic rawTs) {
    final parsed = _parseDateTime(rawTs);
    if (parsed == null) return '—';
    final dt = TimeUtils.getRestaurantTime(parsed);
    final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
    final m = dt.minute.toString().padLeft(2, '0');
    return '${dt.day}/${dt.month} $h:$m ${dt.hour >= 12 ? 'PM' : 'AM'}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    const teal = Color(0xFF14B8A6);

    final statusColors = <String, Color>{
      'present': const Color(0xFF22C55E),
      'late': const Color(0xFFF59E0B),
      'very_late': const Color(0xFFEF4444),
      'absent': Colors.grey,
      'regularized': teal,
      'overtime': const Color(0xFF8B5CF6),
      'early_leave': const Color(0xFFF97316),
    };

    return AlertDialog(
      backgroundColor: isDark ? const Color(0xFF303134) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(children: [
        const Icon(Icons.edit_note, color: teal),
        const SizedBox(width: 8),
        Expanded(
          child: Text('Regularize — ${widget.staffName}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              overflow: TextOverflow.ellipsis),
        ),
      ]),
      content: SizedBox(
        width: ResponsiveHelper.dialogConstraints(
          context,
          maxWidth: 560,
          maxHeight: 620,
        ).maxWidth,
        child: _loading
            ? const SizedBox(
                height: 120, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('SELECT DATE TO EDIT',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.2,
                            color: theme.hintColor)),
                    const SizedBox(height: 8),
                    if (_loadError != null)
                      Text(
                        _loadError!,
                        style: TextStyle(
                          color: theme.colorScheme.error,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    else if (_records.isEmpty)
                      const Text(
                          'No attendance records found in the last 14 days.')
                    else
                      Container(
                        height: 190,
                        decoration: BoxDecoration(
                          border: Border.all(color: theme.dividerColor),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: ListView.builder(
                          itemCount: _records.length,
                          itemBuilder: (_, i) {
                            final rec = _records[i];
                            final isSelected = _selectedDocId == rec['_docId'];
                            final status = rec['status'] as String? ?? '';
                            final isLocked = rec['payrollLocked'] == true;
                            return ListTile(
                              dense: true,
                              selected: isSelected,
                              selectedTileColor: teal.withOpacity(0.08),
                              leading: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: statusColors[status] ?? Colors.grey,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              title: Row(
                                children: [
                                  Text(_recordDateLabel(rec),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13)),
                                  if (isLocked) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.amber.withOpacity(0.15),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                            color:
                                                Colors.amber.withOpacity(0.4)),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.lock,
                                              size: 10, color: Colors.amber),
                                          SizedBox(width: 3),
                                          Text('LOCKED',
                                              style: TextStyle(
                                                  fontSize: 8,
                                                  fontWeight: FontWeight.w900,
                                                  color: Colors.amber)),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: Text(
                                  '${_fmtTs(rec['clockIn'])} → ${_fmtTs(rec['clockOut'])}',
                                  style: TextStyle(
                                      fontSize: 11, color: theme.hintColor)),
                              trailing: Text(
                                  status.toUpperCase().replaceAll('_', ' '),
                                  style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w900,
                                      color:
                                          statusColors[status] ?? Colors.grey)),
                              onTap: () => _selectRecord(rec),
                            );
                          },
                        ),
                      ),
                    if (_selectedRecord != null) ...[
                      const SizedBox(height: 20),
                      const Divider(),
                      const SizedBox(height: 12),
                      if (_selectedRecord!['payrollLocked'] == true) ...[
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.amber.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: Colors.amber.withOpacity(0.3)),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.lock, size: 16, color: Colors.amber),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'This record is payroll-locked and cannot be modified.',
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.amber),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Text('EDITING: ${_recordDateLabel(_selectedRecord!)}',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2,
                              color: teal)),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        value: SafeDropdown.value(
                          _newStatus,
                          SafeDropdown.uniqueItems(
                            _statuses.map(
                              (s) => DropdownMenuItem<String>(
                                  value: s,
                                  child: Text(
                                      s.toUpperCase().replaceAll('_', ' '))),
                            ),
                          ),
                          fallback: 'regularized',
                        ),
                        decoration: const InputDecoration(
                            labelText: 'Status', border: OutlineInputBorder()),
                        items: SafeDropdown.uniqueItems(
                          _statuses.map(
                            (s) => DropdownMenuItem<String>(
                                value: s,
                                child:
                                    Text(s.toUpperCase().replaceAll('_', ' '))),
                          ),
                        ),
                        onChanged: _selectedRecord!['payrollLocked'] == true
                            ? null
                            : (v) => setState(() => _newStatus = v!),
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        Expanded(
                            child: _AttTimePicker(
                          label: 'Clock In',
                          time: _newClockIn,
                          onPick: _selectedRecord!['payrollLocked'] == true
                              ? (_) {}
                              : (t) => setState(() => _newClockIn = t),
                        )),
                        const SizedBox(width: 12),
                        Expanded(
                            child: _AttTimePicker(
                          label: 'Clock Out',
                          time: _newClockOut,
                          onPick: _selectedRecord!['payrollLocked'] == true
                              ? (_) {}
                              : (t) => setState(() => _newClockOut = t),
                        )),
                      ]),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _reasonCtrl,
                        enabled: _selectedRecord!['payrollLocked'] != true,
                        decoration: const InputDecoration(
                          labelText: 'Reason for edit (required)',
                          border: OutlineInputBorder(),
                          hintText: 'e.g. Missed clock-out, system error',
                        ),
                        maxLines: 2,
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey))),
        if (_selectedRecord != null)
          ElevatedButton(
            onPressed: (_saving || _selectedRecord!['payrollLocked'] == true)
                ? null
                : _save,
            style: ElevatedButton.styleFrom(
                backgroundColor: teal, foregroundColor: Colors.white),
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
}

class _AttTimePicker extends StatelessWidget {
  final String label;
  final TimeOfDay? time;
  final ValueChanged<TimeOfDay> onPick;
  const _AttTimePicker(
      {required this.label, required this.time, required this.onPick});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        final t = await showTimePicker(
            context: context,
            initialTime:
                time ?? TimeOfDay.fromDateTime(TimeUtils.nowQatar()));
        if (t != null) onPick(t);
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).dividerColor),
            borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          Icon(label == 'Clock In' ? Icons.login_rounded : Icons.logout_rounded,
              size: 16, color: label == 'Clock In' ? Colors.green : Colors.red),
          const SizedBox(width: 8),
          Text(time?.format(context) ?? 'Set $label',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                  color: time != null
                      ? Theme.of(context).textTheme.bodyLarge?.color
                      : Theme.of(context).hintColor)),
        ]),
      ),
    );
  }
}
