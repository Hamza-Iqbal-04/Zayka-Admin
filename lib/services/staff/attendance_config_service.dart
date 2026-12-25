import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'attendance_action_guard.dart';
import 'hr_safety.dart';

// ═══════════════════════════════════════════════════════════════════════════
// ATTENDANCE CONFIG SERVICE
// ═══════════════════════════════════════════════════════════════════════════
// Reads and caches attendance thresholds from the `attendance_config`
// Firestore document. All clock-in/out logic reads from this service so
// that thresholds can be changed by a manager without a code deploy.
// ═══════════════════════════════════════════════════════════════════════════

class AttendanceConfigService extends ChangeNotifier {
  final FirebaseFirestore? _customDb;
  FirebaseFirestore get _db => _customDb ?? FirebaseFirestore.instance;
  StreamSubscription<DocumentSnapshot>? _subscription;

  AttendanceConfigService({FirebaseFirestore? firestore})
      : _customDb = firestore;

  // ── Thresholds ────────────────────────────────────────────────────────────
  int gracePeriodMinutes = 10;
  int earlyArrivalMinutes = 15;
  int overtimeTriggerMinutes = 10;
  int autoAbsentAfterMinutes = 30;
  int veryLateThresholdMinutes = 60;
  int maxHoursPerDay = 16;
  bool allowUnscheduled = true;
  bool isLoaded = false;
  String? _loadError;
  String? get loadError => _loadError;

  static const String _docPath = 'attendance_config';
  static const String _defaultDocId = 'default';
  String _activeDocId = _defaultDocId;
  String get activeConfigDocId => _activeDocId;
  // ── Lifecycle ─────────────────────────────────────────────────────────────

  /// Call once the user has authenticated. Starts real-time sync with branch
  /// override `attendance_config/{branchId}` (falling back to `default`).
  Future<void> load({String? branchId}) async {
    _loadError = null;
    final cleanBranch = (branchId ?? '').trim();
    _activeDocId = cleanBranch.isNotEmpty ? cleanBranch : _defaultDocId;
    try {
      _subscription?.cancel();
      _subscription = _db.collection(_docPath).doc(_activeDocId).snapshots().listen(
        (snap) async {
          if (!snap.exists && _activeDocId != _defaultDocId) {
            try {
              final defaultSnap = await _db.collection(_docPath).doc(_defaultDocId).get();
              _onSnapshot(defaultSnap);
              return;
            } catch (e) {
              _loadError = e.toString();
              debugPrint('⛔ AttendanceConfigService default fallback error: $e');
              notifyListeners();
              return;
            }
          }
          _onSnapshot(snap);
        },
        onError: (e) {
          _loadError = e.toString();
          debugPrint('⛔ AttendanceConfigService listener error: $e');
          notifyListeners();
        },
      );
    } catch (e) {
      _loadError = e.toString();
      debugPrint('⛔ AttendanceConfigService load error: $e');
      notifyListeners();
    }
  }

  void _onSnapshot(DocumentSnapshot snap) {
    _loadError = null;
    if (!snap.exists) {
      _setDefaultsInMemory();
      isLoaded = true;
      notifyListeners();
      return;
    }
    final d = HrSafety.map(snap.data());
    gracePeriodMinutes =
        HrSafety.integer(d['grace_period_minutes'], fallback: 10);
    earlyArrivalMinutes =
        HrSafety.integer(d['early_arrival_minutes'], fallback: 15);
    overtimeTriggerMinutes =
        HrSafety.integer(d['overtime_trigger_minutes'], fallback: 10);
    autoAbsentAfterMinutes =
        HrSafety.integer(d['auto_absent_after_minutes'], fallback: 30);
    if (autoAbsentAfterMinutes <= 0) autoAbsentAfterMinutes = 30;
    veryLateThresholdMinutes =
        HrSafety.integer(d['very_late_threshold_minutes'], fallback: 60);
    if (veryLateThresholdMinutes <= 0) veryLateThresholdMinutes = 60;
    maxHoursPerDay = HrSafety.integer(d['max_hours_per_day'], fallback: 16).clamp(8, 24);
    allowUnscheduled = d['allow_unscheduled'] is bool
        ? d['allow_unscheduled'] as bool
        : (d['allow_unscheduled_clock_in'] is bool
            ? d['allow_unscheduled_clock_in'] as bool
            : true);

    final validation = AttendanceActionGuard.validateConfig(
      gracePeriodMinutes: gracePeriodMinutes,
      earlyArrivalMinutes: earlyArrivalMinutes,
      overtimeTriggerMinutes: overtimeTriggerMinutes,
      autoAbsentAfterMinutes: autoAbsentAfterMinutes,
      veryLateThresholdMinutes: veryLateThresholdMinutes,
      maxHoursPerDay: maxHoursPerDay,
    );
    if (!validation.allowed) {
      debugPrint('⚠️ Attendance config is malformed: ${validation.message}');
      _setDefaultsInMemory();
    }
    isLoaded = true;
    notifyListeners();
  }

  void _setDefaultsInMemory() {
    gracePeriodMinutes = 10;
    earlyArrivalMinutes = 15;
    overtimeTriggerMinutes = 10;
    autoAbsentAfterMinutes = 30;
    veryLateThresholdMinutes = 60;
    maxHoursPerDay = 16;
    allowUnscheduled = true;
  }


  // ── Public Write ─────────────────────────────────────────────────────────

  Future<void> updateConfig({
    int? gracePeriodMinutes,
    int? earlyArrivalMinutes,
    int? overtimeTriggerMinutes,
    int? autoAbsentAfterMinutes,
    int? veryLateThresholdMinutes,
    int? maxHoursPerDay,
    bool? allowUnscheduled,
    String? branchId,
  }) async {
    final nextGrace = gracePeriodMinutes ?? this.gracePeriodMinutes;
    final nextEarly = earlyArrivalMinutes ?? this.earlyArrivalMinutes;
    final nextOvertime = overtimeTriggerMinutes ?? this.overtimeTriggerMinutes;
    final nextAutoAbsent =
        autoAbsentAfterMinutes ?? this.autoAbsentAfterMinutes;
    final nextVeryLate =
        veryLateThresholdMinutes ?? this.veryLateThresholdMinutes;
    final nextMaxHours = (maxHoursPerDay ?? this.maxHoursPerDay).clamp(8, 24);
    AttendanceActionGuard.validateConfig(
      gracePeriodMinutes: nextGrace,
      earlyArrivalMinutes: nextEarly,
      overtimeTriggerMinutes: nextOvertime,
      autoAbsentAfterMinutes: nextAutoAbsent,
      veryLateThresholdMinutes: nextVeryLate,
      maxHoursPerDay: nextMaxHours,
    ).throwIfBlocked();

    final updates = <String, dynamic>{};
    if (gracePeriodMinutes != null) {
      updates['grace_period_minutes'] = gracePeriodMinutes;
    }
    if (earlyArrivalMinutes != null) {
      updates['early_arrival_minutes'] = earlyArrivalMinutes;
    }
    if (overtimeTriggerMinutes != null) {
      updates['overtime_trigger_minutes'] = overtimeTriggerMinutes;
    }
    if (autoAbsentAfterMinutes != null) {
      updates['auto_absent_after_minutes'] = autoAbsentAfterMinutes;
    }
    if (veryLateThresholdMinutes != null) {
      updates['very_late_threshold_minutes'] = veryLateThresholdMinutes;
    }
    if (maxHoursPerDay != null) {
      updates['max_hours_per_day'] = nextMaxHours;
    }
    if (allowUnscheduled != null) {
      updates['allow_unscheduled'] = allowUnscheduled;
    }
    updates['updatedAt'] = FieldValue.serverTimestamp();

    final targetDocId = (branchId != null && branchId.trim().isNotEmpty)
        ? branchId.trim()
        : _activeDocId;
    await _db
        .collection(_docPath)
        .doc(targetDocId)
        .set(updates, SetOptions(merge: true));
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }
}
