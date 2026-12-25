import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import '../../Widgets/TimeUtils.dart';
import '../core/branch_query_snapshot_helper.dart';
import '../core/safe_change_notifier.dart';
import 'attendance_config_service.dart';
import 'hr_safety.dart';
import 'staff_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// ATTENDANCE AUTO-ABSENT SERVICE  (hardened v2)
// ═══════════════════════════════════════════════════════════════════════════
// Runs a Timer.periodic every 3 minutes. For every active shift where
// now > shiftStart + autoAbsentAfterMinutes and no clock-in record exists,
// automatically creates an 'absent' attendance record.
//
// Additionally, every run calls StaffService.autoForceClockOutStaleSessions()
// to resolve any sessions that have been open for > 24 hours without a
// clock-out (e.g. staff forgot to clock out).
//
// All absent-record creation is delegated to StaffService.markAbsent() to
// prevent duplicate writes from racing timers.
//
// This runs in-app. For production, also add a Firebase Cloud Function cron.
// ═══════════════════════════════════════════════════════════════════════════

class AttendanceAutoAbsentService extends ChangeNotifier
    with WidgetsBindingObserver {
  final FirebaseFirestore? _dbInstance;
  FirebaseFirestore get _db => _dbInstance ?? FirebaseFirestore.instance;

  /// Inject StaffService so we can delegate to its single-source-of-truth
  /// methods rather than duplicating Firestore write logic here.
  final StaffService? _staffServiceInstance;
  StaffService get _staffService => _staffServiceInstance ?? StaffService();

  Timer? _timer;
  bool _running = false;
  bool _isCycleRunning = false; // EC-7: mutex to prevent concurrent cycles
  bool _disposed = false; // EC-8: guard notifyListeners after dispose
  bool _configLoadRequested = false;
  DateTime? _lastProcessedCycleAt;
  List<String> _currentBranchIds = [];
  AttendanceConfigService? _lastConfig;
  final SafeChangeNotifierDispatch _notifyDispatch =
      SafeChangeNotifierDispatch();

  AttendanceAutoAbsentService({StaffService? staffService, FirebaseFirestore? db})
      : _staffServiceInstance = staffService,
        _dbInstance = db {
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _running &&
        !_disposed &&
        _lastConfig != null) {
      debugPrint('🔄 [AutoAbsent] App resumed from background; running check.');
      unawaited(_runCycle(branchIds: _currentBranchIds, config: _lastConfig!));
    }
  }

  bool get isRunning => _running;
  bool get isMonitoring => _running;
  List<String> get currentBranchIds => List.unmodifiable(_currentBranchIds);
  void stopMonitoring() => stop();

  // ── Public API ───────────────────────────────────────────────────────────

  DateTime? get lastProcessedCycleAt => _lastProcessedCycleAt;

  /// Start monitoring. Safe to call repeatedly; cancels any previous timer.
  void startMonitoring({
    required List<String> branchIds,
    AttendanceConfigService? config,
  }) {
    if (_disposed) return; // EC-8: ignore if already disposed
    if (config != null && !identical(config, _lastConfig)) {
      _lastConfig = config;
      _configLoadRequested = false;
    } else if (config != null) {
      _lastConfig = config;
    }
    final effectiveConfig = _lastConfig ?? AttendanceConfigService();
    final normalizedBranchIds = _normalizeBranchIds(branchIds);

    final bool branchIdsChanged =
        _currentBranchIds.length != normalizedBranchIds.length ||
            !_currentBranchIds.every((id) => normalizedBranchIds.contains(id));

    if (_running && !branchIdsChanged && _timer != null) {
      return; // Already monitoring these branches, avoid restarting timer.
    }

    _currentBranchIds = List.from(normalizedBranchIds);
    _timer?.cancel();
    _running = true;

    _scheduleInitialCycle(branchIds: _currentBranchIds, config: effectiveConfig);
    _timer = Timer.periodic(const Duration(minutes: 3), (_) {
      // Fix BE-07: Read live state fields rather than closure-captured branch IDs
      final activeBranches = List<String>.from(_currentBranchIds);
      final activeConfig = _lastConfig ?? effectiveConfig;
      if (activeBranches.isNotEmpty) {
        unawaited(_runCycle(branchIds: activeBranches, config: activeConfig));
      }
    });
    _safeNotify();
  }

  void stop() {
    if (_disposed) return;
    final hadState = _running ||
        _timer != null ||
        _isCycleRunning ||
        _currentBranchIds.isNotEmpty;
    if (!hadState) return;

    _timer?.cancel();
    _timer = null;
    _running = false;
    _isCycleRunning = false;
    _currentBranchIds = [];
    _safeNotify();
  }

  /// Safe wrapper — never calls notifyListeners during a widget build.
  void _safeNotify() {
    _notifyDispatch.notify(
      isDisposed: () => _disposed,
      hasListeners: () => hasListeners,
      notifyListeners: notifyListeners,
    );
  }

  void _scheduleInitialCycle({
    required List<String> branchIds,
    required AttendanceConfigService config,
  }) {
    void run() {
      if (_disposed || !_running) return;
      if (!_sameBranchIds(_currentBranchIds, branchIds)) return;
      unawaited(_runCycle(branchIds: branchIds, config: config));
    }

    Future<void>.microtask(run);
  }

  // ── Internal ─────────────────────────────────────────────────────────────

  Future<void> _runCycle({
    required List<String> branchIds,
    required AttendanceConfigService config,
  }) async {
    if (_disposed) return;
    if (!config.isLoaded) {
      if (config.loadError == null && !_configLoadRequested) {
        _configLoadRequested = true;
        try {
          await config.load();
        } catch (e) {
          debugPrint('⚠️ [AutoAbsent] Failed to load attendance config: $e');
        }
      }
      if (!config.isLoaded) return;
    }
    // EC-7: prevent concurrent cycle execution (e.g., slow Firestore + fast timer)
    if (_isCycleRunning) {
      debugPrint('⏭️ [AutoAbsent] Cycle already running, skipping this tick.');
      return;
    }
    _isCycleRunning = true;
    try {
      try {
        await HrSafety.requireAttendanceEnabled(
          _db,
          action: 'run automatic attendance checks',
        );
      } on HrFeatureDisabledException catch (e) {
        if (e.reason == 'attendance_feature_disabled') {
          debugPrint('⏸️ [AutoAbsent] Attendance disabled; stopping monitor.');
          stop();
          return;
        }
        rethrow;
      }
      // Run both checks concurrently.
      await Future.wait([
        _checkAndMarkAbsent(branchIds: branchIds, config: config),
        _forceCloseStaleSessionsIfNeeded(branchIds: branchIds),
      ]);
      _lastProcessedCycleAt = TimeUtils.nowQatar();
      _safeNotify();
    } catch (e, stack) {
      debugPrint('⚠️ [AutoAbsent] Cycle failed: $e\n$stack');
    } finally {
      _isCycleRunning = false;
    }
  }

  // ── Auto-Absent ───────────────────────────────────────────────────────────

  Future<void> _checkAndMarkAbsent({
    required List<String> branchIds,
    required AttendanceConfigService config,
  }) async {
    final now = TimeUtils.nowQatar();
    final todayDow = now.weekday; // 1=Mon, 7=Sun
    final previousDow = todayDow == 1 ? 7 : todayDow - 1;
    final normalizedBranchIds = _normalizeBranchIds(branchIds);

    try {
      // Fetch today's shifts and yesterday's overnight shifts. That prevents
      // night-shift staff from being missed after midnight.
      final query = _db.collection('shifts').where('dayOfWeek',
          whereIn: [todayDow, previousDow]).where('isOff', isEqualTo: false);

      final shiftDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: query,
        branchIds: normalizedBranchIds,
        isSuperAdmin: false,
        operation: 'AttendanceAutoAbsentService._checkAndMarkAbsent',
      );

      for (final shiftDoc in shiftDocs) {
        final sd = shiftDoc.data();
        if (normalizedBranchIds.isNotEmpty &&
            !_hasBranchOverlap(sd['branchIds'], normalizedBranchIds)) {
          continue;
        }

        // ── Safety guards ────────────────────────────────────────────────
        // Guard: null or missing isOff — treat as OFF to avoid false absences.
        final isOff = sd['isOff'];
        if (isOff == null || isOff == true) continue;

        final staffId =
            sd['staffId'] as String? ?? sd['staffEmail'] as String? ?? '';
        final startTimeStr = sd['startTime'] as String? ?? '';
        final endTimeStr = sd['endTime'] as String? ?? '';
        final shiftDow = (sd['dayOfWeek'] as num?)?.toInt() ?? todayDow;

        if (staffId.isEmpty || startTimeStr.isEmpty || endTimeStr.isEmpty) {
          continue;
        }
        if (shiftDow == previousDow &&
            !StaffService.isOvernightShift(startTimeStr, endTimeStr)) {
          continue;
        }

        // ── Parse shift start time ───────────────────────────────────────
        final shiftDate = _dateForWeekdayOnOrBefore(now, shiftDow);
        final shiftStart = _timeOnDate(shiftDate, startTimeStr);
        if (shiftStart == null) continue;
        final absentThreshold =
            shiftStart.add(Duration(minutes: config.autoAbsentAfterMinutes));

        // Not yet time to mark absent.
        if (now.isBefore(absentThreshold)) continue;

        final shiftBranchIds = _normalizeBranchIds(
            (sd['branchIds'] as List? ?? []).map((id) => id.toString()));
        if (shiftBranchIds.isEmpty) continue;

        // ── Delegate to StaffService (single source of truth) ────────────
        // markAbsent() is idempotent — it checks for existing records first.
        try {
          final marked = await _staffService.markAbsent(
            staffId: staffId,
            staffEmail: sd['staffEmail'] as String? ?? staffId,
            staffName: sd['staffName'] as String? ?? '',
            branchIds: shiftBranchIds,
            scheduledStart: startTimeStr,
            scheduledEnd: endTimeStr,
            shiftId: shiftDoc.id,
            autoAbsentAfterMinutes: config.autoAbsentAfterMinutes,
            attendanceDate: shiftDate,
          );
          if (marked) {
            debugPrint('🔴 [AutoAbsent] Marked $staffId absent for '
                '${_dateString(shiftDate)} '
                '(shift start: $startTimeStr)');
          }
        } catch (e) {
          debugPrint('⚠️ [AutoAbsent] Failed to mark $staffId absent: $e');
        }
      }
    } catch (e) {
      debugPrint('⚠️ [AutoAbsent] Scan error: $e');
    }
  }

  // ── Auto Force-Clockout ───────────────────────────────────────────────────

  /// Delegates to StaffService.autoForceClockOutStaleSessions() which finds
  /// sessions older than 24 h with no clockOut and gracefully closes them.
  Future<void> _forceCloseStaleSessionsIfNeeded({
    required List<String> branchIds,
  }) async {
    try {
      final count = await _staffService.autoForceClockOutStaleSessions(
        maxOpenHours: 24,
        branchIds: branchIds.isNotEmpty ? branchIds : null,
      );
      if (count > 0) {
        debugPrint('🔒 [AutoClose] Force-closed $count stale session(s).');
      }
    } catch (e) {
      debugPrint('⚠️ [AutoClose] Error in stale-session scan: $e');
    }
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  String _dateString(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static DateTime _dateForWeekdayOnOrBefore(DateTime reference, int weekday) {
    var diff = reference.weekday - weekday;
    if (diff < 0) diff += 7;
    return DateTime(reference.year, reference.month, reference.day)
        .subtract(Duration(days: diff));
  }

  static DateTime? _timeOnDate(DateTime date, String time) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(time.trim());
    if (match == null) return null;
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    if (hour == null || minute == null) return null;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return DateTime(date.year, date.month, date.day, hour, minute);
  }

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static bool _sameBranchIds(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _hasBranchOverlap(dynamic rawBranchIds, List<String> filter) {
    if (filter.isEmpty || rawBranchIds is! List) return filter.isEmpty;
    final docBranches =
        _normalizeBranchIds(rawBranchIds.map((id) => id.toString()));
    return docBranches.any(filter.contains);
  }

  @override
  void dispose() {
    _disposed = true; // EC-8: mark disposed before cancelling timer
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _timer?.cancel();
    super.dispose();
  }
}
