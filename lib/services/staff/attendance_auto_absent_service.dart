import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'attendance_config_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// ATTENDANCE AUTO-ABSENT SERVICE
// ═══════════════════════════════════════════════════════════════════════════
// Runs a Timer.periodic every 3 minutes. For every active shift where
// now > shiftStart + autoAbsentAfterMinutes and no clock-in record exists,
// automatically creates an 'absent' attendance record.
//
// This runs in-app. For production, add a Firebase Cloud Function cron.
// ═══════════════════════════════════════════════════════════════════════════

class AttendanceAutoAbsentService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  Timer? _timer;
  bool _running = false;

  bool get isRunning => _running;

  // ── Public API ───────────────────────────────────────────────────────────

  /// Start monitoring. Safe to call repeatedly; cancels any previous timer.
  void startMonitoring({
    required List<String> branchIds,
    required AttendanceConfigService config,
  }) {
    _timer?.cancel();
    _running = true;

    // Run immediately then repeat every 3 minutes.
    _checkAndMarkAbsent(branchIds: branchIds, config: config);
    _timer = Timer.periodic(const Duration(minutes: 3), (_) {
      _checkAndMarkAbsent(branchIds: branchIds, config: config);
    });
    notifyListeners();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _running = false;
    notifyListeners();
  }

  // ── Internal ─────────────────────────────────────────────────────────────

  Future<void> _checkAndMarkAbsent({
    required List<String> branchIds,
    required AttendanceConfigService config,
  }) async {
    if (!config.isLoaded) return;

    final now = DateTime.now();
    final today = _dateString(now);
    final todayDow = now.weekday; // 1=Mon, 7=Sun

    try {
      // Fetch today's scheduled shifts
      Query query = _db
          .collection('shifts')
          .where('dayOfWeek', isEqualTo: todayDow)
          .where('isOff', isEqualTo: false);

      if (branchIds.isNotEmpty && branchIds.length <= 10) {
        query = query.where('branchIds', arrayContainsAny: branchIds.take(10).toList());
      }

      final shiftsSnap = await query.get();

      for (final shiftDoc in shiftsSnap.docs) {
        final sd = shiftDoc.data() as Map<String, dynamic>;
        final staffId =
            sd['staffId'] as String? ?? sd['staffEmail'] as String? ?? '';
        final startTimeStr = sd['startTime'] as String? ?? '';

        if (staffId.isEmpty || startTimeStr.isEmpty) continue;

        // Parse shift start time
        final parts = startTimeStr.split(':');
        if (parts.length < 2) continue;
        final shiftH = int.tryParse(parts[0]) ?? 0;
        final shiftM = int.tryParse(parts[1]) ?? 0;
        final shiftStart = DateTime(now.year, now.month, now.day, shiftH, shiftM);
        final absentThreshold =
            shiftStart.add(Duration(minutes: config.autoAbsentAfterMinutes));

        // Not yet time to mark absent
        if (now.isBefore(absentThreshold)) continue;

        // Check if an attendance record already exists for this staff today
        final existing = await _db
            .collection('attendance')
            .where('staffId', isEqualTo: staffId)
            .where('date', isEqualTo: today)
            .limit(1)
            .get();

        if (existing.docs.isNotEmpty) continue; // Already has a record

        // Create absent record
        await _db.collection('attendance').add({
          'staffId': staffId,
          'staffEmail': sd['staffEmail'] ?? staffId,
          'staffName': sd['staffName'] ?? '',
          'branchIds': sd['branchIds'] ?? [],
          'date': today,
          'clockIn': null,
          'clockOut': null,
          'status': 'absent',
          'lateMinutes': 0,
          'earlyLeaveMinutes': 0,
          'overtimeMinutes': 0,
          'totalHoursWorked': 0.0,
          'scheduledStart': startTimeStr,
          'scheduledEnd': sd['endTime'] ?? '',
          'shiftId': shiftDoc.id,
          'isApproved': true,
          'approvedBy': 'system_auto',
          'note':
              'Auto-marked absent: no clock-in detected after ${config.autoAbsentAfterMinutes} min from shift start.',
          'createdAt': FieldValue.serverTimestamp(),
          'isAutoAbsent': true,
        });

        debugPrint(
            '🔴 [AutoAbsent] Marked $staffId absent for $today (shift start: $startTimeStr)');
      }
    } catch (e) {
      debugPrint('⚠️ [AutoAbsent] Error: $e');
    }
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  String _dateString(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
