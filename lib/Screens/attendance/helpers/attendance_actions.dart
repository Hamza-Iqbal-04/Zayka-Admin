import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';

/// Centralized helper for common attendance actions (Clock In, Clock Out, Approve).
/// Unifies desktop table and mobile card logic to eliminate DRY violations and
/// ensure identical validation and parameter passing across all viewports.
class AttendanceActions {
  AttendanceActions._();

  /// Validates payload and executes a manual clock-in for a staff member.
  /// Passes all scheduled shift parameters (scheduledStart, scheduledEnd, shiftId)
  /// so that existing scheduled shift records are preserved accurately.
  static Future<bool> manualClockIn({
    required BuildContext context,
    required StaffService staffService,
    required Map<String, dynamic> record,
    required List<String> allowedBranchIds,
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      await HrSafety.requireAttendanceEnabled(
        db,
        action: 'manual clock in',
      );

      final rawStaffId = record['staffId'] as String? ?? '';
      final rawStaffEmail = record['staffEmail'] as String? ?? '';
      final staffId = rawStaffId.isNotEmpty ? rawStaffId : rawStaffEmail;

      if (staffId.isEmpty) {
        throw Exception('Staff ID is missing from this record. Cannot clock in.');
      }

      final recordDate = HrSafety.text(record['date']).trim();
      final nowQatar = TimeUtils.nowQatar();
      final todayStr =
          '${nowQatar.year}-${nowQatar.month.toString().padLeft(2, '0')}-${nowQatar.day.toString().padLeft(2, '0')}';
      if (recordDate.isNotEmpty && recordDate != todayStr) {
        throw Exception(
          'Manual clock-in is only allowed for today ($todayStr). Use Regularize to adjust attendance for $recordDate.',
        );
      }

      final docId = HrSafety.text(record['_docId']);
      if (docId.isNotEmpty) {
        final guard = await AttendanceActionGuard.validateLatestRecord(
          db: db,
          docId: docId,
          actionLabel: 'manual clock in',
          branchIds: allowedBranchIds,
          requireClockInMissing: true,
        );
        guard.throwIfBlocked();
      }

      final scheduledStart = record['scheduledStart'] as String?;
      final scheduledEnd = record['scheduledEnd'] as String?;
      final shiftId = record['shiftId'] as String?;
      final staffName = record['staffName'] as String? ?? 'Staff';
      final hasCompletedShift =
          record['clockIn'] != null && record['clockOut'] != null;

      await staffService.clockIn(
        staffId: staffId,
        staffEmail: rawStaffEmail,
        staffName: staffName,
        branchIds: HrSafety.stringList(record['branchIds']),
        scheduledStart: (scheduledStart != null && scheduledStart.isNotEmpty)
            ? scheduledStart
            : null,
        scheduledEnd: (scheduledEnd != null && scheduledEnd.isNotEmpty)
            ? scheduledEnd
            : null,
        shiftId: (shiftId != null && shiftId.isNotEmpty) ? shiftId : null,
      );

      if (context.mounted) {
        final msg = hasCompletedShift
            ? '✅ $staffName clocked in for next shift (split shift)'
            : '✅ $staffName clocked in';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: const Color(0xFF22C55E),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }

  /// Starts an active break (meal, rest, prayer) for a staff member.
  static Future<bool> startBreak({
    required BuildContext context,
    required StaffService staffService,
    required String docId,
    required String staffName,
    required List<String> allowedBranchIds,
    String breakType = 'meal',
    String? note,
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: db,
        docId: docId,
        actionLabel: 'start break',
        branchIds: allowedBranchIds,
        requireOpenSession: true,
      );
      guard.throwIfBlocked();

      await staffService.startBreak(docId, breakType: breakType, note: note);

      if (context.mounted) {
        final label = breakType == 'meal'
            ? 'Meal Break'
            : breakType == 'prayer'
                ? 'Prayer Break'
                : 'Rest Break';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('☕ $staffName started $label'),
            backgroundColor: const Color(0xFFF59E0B),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }

  /// Ends an active break for a staff member.
  static Future<bool> endBreak({
    required BuildContext context,
    required StaffService staffService,
    required String docId,
    required String staffName,
    required List<String> allowedBranchIds,
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: db,
        docId: docId,
        actionLabel: 'end break',
        branchIds: allowedBranchIds,
        requireOpenSession: true,
      );
      guard.throwIfBlocked();

      await staffService.endBreak(docId);

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ $staffName ended break'),
            backgroundColor: const Color(0xFF22C55E),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }

  /// Manually clocks out an active, open session with validation.
  static Future<bool> manualClockOut({
    required BuildContext context,
    required StaffService staffService,
    required String docId,
    required String staffName,
    required List<String> allowedBranchIds,
    String notes = 'Manually clocked out by manager',
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: db,
        docId: docId,
        actionLabel: 'manual clock out',
        branchIds: allowedBranchIds,
        requireOpenSession: true,
      );
      guard.throwIfBlocked();

      await staffService.clockOut(docId, notes: notes);

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ $staffName clocked out'),
            backgroundColor: const Color(0xFF22C55E),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }

  /// Approves a record flagged as suspicious or auto-closed.
  static Future<bool> approveSuspicious({
    required BuildContext context,
    required StaffService staffService,
    required String docId,
    required String managerEmail,
    required List<String> allowedBranchIds,
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: db,
        docId: docId,
        actionLabel: 'approve suspicious attendance',
        branchIds: allowedBranchIds,
        allowedStatuses: const {'suspicious', 'auto_closed'},
      );
      guard.throwIfBlocked();

      await staffService.approveAttendanceRecord(
        docId,
        approvedBy: managerEmail,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Record approved'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }

  /// Approves an unscheduled clock-in record.
  static Future<bool> approveUnscheduled({
    required BuildContext context,
    required StaffService staffService,
    required String docId,
    required String managerEmail,
    required List<String> allowedBranchIds,
    String? note,
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: db,
        docId: docId,
        actionLabel: 'approve unscheduled attendance',
        branchIds: allowedBranchIds,
        allowedStatuses: const {'unscheduled_present'},
      );
      guard.throwIfBlocked();

      await staffService.approveUnscheduledArrival(
        docId,
        managerEmail,
        note: note,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Clock-in approved'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }

  /// Rejects an unscheduled clock-in record.
  static Future<bool> rejectUnscheduled({
    required BuildContext context,
    required StaffService staffService,
    required String docId,
    required String managerEmail,
    required List<String> allowedBranchIds,
    String? note,
    FirebaseFirestore? firestore,
  }) async {
    final db = firestore ?? FirebaseFirestore.instance;

    try {
      final guard = await AttendanceActionGuard.validateLatestRecord(
        db: db,
        docId: docId,
        actionLabel: 'reject unscheduled attendance',
        branchIds: allowedBranchIds,
        allowedStatuses: const {'unscheduled_present'},
      );
      guard.throwIfBlocked();

      await staffService.rejectUnscheduledArrival(
        docId,
        managerEmail,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Clock-in rejected'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
      return false;
    }
  }
}

