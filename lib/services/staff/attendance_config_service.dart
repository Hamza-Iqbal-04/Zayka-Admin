import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

// ═══════════════════════════════════════════════════════════════════════════
// ATTENDANCE CONFIG SERVICE
// ═══════════════════════════════════════════════════════════════════════════
// Reads and caches attendance thresholds from the `attendance_config`
// Firestore document. All clock-in/out logic reads from this service so
// that thresholds can be changed by a manager without a code deploy.
// ═══════════════════════════════════════════════════════════════════════════

class AttendanceConfigService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  StreamSubscription<DocumentSnapshot>? _sub;

  // ── Thresholds ──────────────────────────────────────────────────────────
  int gracePeriodMinutes = 10;
  int earlyArrivalMinutes = 15;
  int overtimeTriggerMinutes = 10;
  int autoAbsentAfterMinutes = 30;
  int veryLateThresholdMinutes = 60;
  int maxHoursPerDay = 16;
  bool allowUnscheduled = true;
  bool isLoaded = false;

  static const String _docPath = 'attendance_config';
  static const String _docId = 'default';
  int _listenGeneration = 0;

  // ── Lifecycle ────────────────────────────────────────────────────────────

  /// Call once the user has authenticated. Keeps a live stream open.
  Future<void> startListening() async {
    final generation = ++_listenGeneration;
    await _sub?.cancel();
    _sub = null;

    if (kIsWeb) {
      await Future.delayed(const Duration(milliseconds: 1500));
    }
    if (generation != _listenGeneration) return;

    try {
      final sub = _db
          .collection(_docPath)
          .doc(_docId)
          .snapshots()
          .listen(_onSnapshot, onError: (e) {
        debugPrint('⚠️ AttendanceConfigService error: $e');
      });
      if (generation != _listenGeneration) {
        await sub.cancel();
        return;
      }
      _sub = sub;
    } catch (e) {
      debugPrint('⚠️ Ignored AttendanceConfigService listener error: $e');
    }
  }

  Future<void> stopListening() async {
    _listenGeneration++;
    await _sub?.cancel();
    _sub = null;
  }

  void _onSnapshot(DocumentSnapshot snap) {
    if (!snap.exists) {
      _createDefaults();
      return;
    }
    final d = snap.data() as Map<String, dynamic>;
    gracePeriodMinutes = (d['grace_period_minutes'] as num?)?.toInt() ?? 10;
    earlyArrivalMinutes = (d['early_arrival_minutes'] as num?)?.toInt() ?? 15;
    overtimeTriggerMinutes =
        (d['overtime_trigger_minutes'] as num?)?.toInt() ?? 10;
    autoAbsentAfterMinutes =
        (d['auto_absent_after_minutes'] as num?)?.toInt() ?? 30;
    veryLateThresholdMinutes =
        (d['very_late_threshold_minutes'] as num?)?.toInt() ?? 60;
    maxHoursPerDay = (d['max_hours_per_day'] as num?)?.toInt() ?? 16;
    allowUnscheduled = d['allow_unscheduled'] as bool? ?? true;
    isLoaded = true;
    notifyListeners();
  }

  Future<void> _createDefaults() async {
    await _db.collection(_docPath).doc(_docId).set({
      'grace_period_minutes': 10,
      'early_arrival_minutes': 15,
      'overtime_trigger_minutes': 10,
      'auto_absent_after_minutes': 30,
      'very_late_threshold_minutes': 60,
      'max_hours_per_day': 16,
      'allow_unscheduled': true,
    });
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
  }) async {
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
      updates['max_hours_per_day'] = maxHoursPerDay;
    }
    if (allowUnscheduled != null) {
      updates['allow_unscheduled'] = allowUnscheduled;
    }

    await _db
        .collection(_docPath)
        .doc(_docId)
        .set(updates, SetOptions(merge: true));
  }

  @override
  void dispose() {
    _listenGeneration++;
    _sub?.cancel();
    super.dispose();
  }
}
