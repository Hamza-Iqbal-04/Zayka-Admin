import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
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

      await staffService.clockIn(
        staffId: staffId,
        staffEmail: rawStaffEmail,
        staffName: staffName,
        branchIds: List<String>.from(record['branchIds'] as List? ?? []),
        scheduledStart:
            (scheduledStart != null && scheduledStart.isNotEmpty) ? scheduledStart : null,
        scheduledEnd:
            (scheduledEnd != null && scheduledEnd.isNotEmpty) ? scheduledEnd : null,
        shiftId: (shiftId != null && shiftId.isNotEmpty) ? shiftId : null,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✅ $staffName clocked in'),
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
}
