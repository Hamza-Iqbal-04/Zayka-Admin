// lib/services/staff/leave_management_service.dart
// Industry-grade Leave Management: request → approve/reject → attendance sync

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../core/branch_query_snapshot_helper.dart';
import '../../Widgets/TimeUtils.dart';
import 'attendance_action_guard.dart';
import 'hr_safety.dart';

Stream<T> _shareStream<T>(Stream<T> stream) {
  return stream.isBroadcast ? stream : stream.asBroadcastStream();
}

// ─── Model ──────────────────────────────────────────────────────────────────

enum LeaveType {
  annual('annual', 'Annual Leave'),
  sick('sick', 'Sick Leave'),
  emergency('emergency', 'Emergency Leave'),
  unpaid('unpaid', 'Unpaid Leave'),
  maternity('maternity', 'Maternity Leave'),
  other('other', 'Other');

  final String key;
  final String label;
  const LeaveType(this.key, this.label);

  static LeaveType fromKey(String key) => LeaveType.values
      .firstWhere((t) => t.key == key, orElse: () => LeaveType.other);
}

enum LeaveStatus {
  pending('pending'),
  approved('approved'),
  rejected('rejected'),
  cancelled('cancelled');

  final String key;
  const LeaveStatus(this.key);

  static LeaveStatus fromKey(String key) => LeaveStatus.values
      .firstWhere((s) => s.key == key, orElse: () => LeaveStatus.cancelled);
}

class LeaveRequest {
  final String id;
  final String staffId;
  final String staffName;
  final String staffEmail;
  final List<String> branchIds;
  final DateTime startDate;
  final DateTime endDate;
  final LeaveType leaveType;
  final String reason;
  final LeaveStatus status;
  final DateTime requestedAt;
  final String? reviewedBy;
  final DateTime? reviewedAt;
  final String? reviewNote;
  final int totalDays;
  // Whether approved leave days are paid (no salary deduction)
  final bool isPaid;

  LeaveRequest({
    required this.id,
    required this.staffId,
    required this.staffName,
    required this.staffEmail,
    required this.branchIds,
    required this.startDate,
    required this.endDate,
    required this.leaveType,
    required this.reason,
    required this.status,
    required this.requestedAt,
    this.reviewedBy,
    this.reviewedAt,
    this.reviewNote,
    required this.totalDays,
    this.isPaid = true,
  });

  Map<String, dynamic> toMap() {
    final startNoonUtc = DateTime.utc(startDate.year, startDate.month, startDate.day, 12, 0, 0);
    final endNoonUtc = DateTime.utc(endDate.year, endDate.month, endDate.day, 12, 0, 0);
    return {
      'staffId': staffId,
      'staffName': staffName,
      'staffEmail': staffEmail,
      'branchIds': branchIds,
      'startDate': _dateStr(startDate),
      'endDate': _dateStr(endDate),
      'startDateTimestamp': Timestamp.fromDate(startNoonUtc),
      'endDateTimestamp': Timestamp.fromDate(endNoonUtc),
      'startTimestamp': Timestamp.fromDate(startNoonUtc),
      'endTimestamp': Timestamp.fromDate(endNoonUtc),
      'leaveType': leaveType.key,
      'reason': reason,
      'status': status.key,
      'requestedAt': Timestamp.fromDate(requestedAt),
      'reviewedBy': reviewedBy,
      'reviewedAt':
          reviewedAt != null ? Timestamp.fromDate(reviewedAt!) : null,
      'reviewNote': reviewNote,
      'totalDays': totalDays,
      'isPaid': isPaid,
    };
  }

  factory LeaveRequest.fromFirestore(DocumentSnapshot doc) {
    final parsed = tryFromFirestore(doc);
    if (parsed == null) {
      throw FormatException('Leave request ${doc.id} is malformed.');
    }
    return parsed;
  }

  static LeaveRequest? tryFromFirestore(DocumentSnapshot doc) {
    return tryFromMap(id: doc.id, data: doc.data(), source: 'leave request');
  }

  static LeaveRequest? tryFromMap({
    required String id,
    required dynamic data,
    String source = 'leave request',
  }) {
    try {
      final d = HrSafety.map(data);
      if (d.isEmpty) {
        debugPrint('Skipped malformed $source $id: empty data');
        return null;
      }
      final staffId = HrSafety.text(d['staffId']).trim();
      final staffName = HrSafety.text(d['staffName']).trim();
      final staffEmail = HrSafety.text(d['staffEmail']).trim();
      final startDate = _parseNullableDate(d['startDateTimestamp'] ?? d['startTimestamp'] ?? d['startDate']);
      final endDate = _parseNullableDate(d['endDateTimestamp'] ?? d['endTimestamp'] ?? d['endDate']);
      if (id.trim().isEmpty ||
          staffId.isEmpty ||
          startDate == null ||
          endDate == null ||
          endDate.isBefore(startDate)) {
        debugPrint('Skipped malformed $source $id: invalid identity/date');
        return null;
      }

      final totalDays = HrSafety.integer(d['totalDays'], fallback: 1);
      final requestedAt = _parseNullableDate(d['requestedAt']);
      final leaveType = LeaveType.fromKey(
          HrSafety.text(d['leaveType'], fallback: LeaveType.other.key));
      final rawIsPaid = d['isPaid'] is bool ? d['isPaid'] as bool : true;
      final effectiveIsPaid = leaveType == LeaveType.unpaid ? false : rawIsPaid;

      return LeaveRequest(
        id: id,
        staffId: staffId,
        staffName: staffName.isNotEmpty ? staffName : staffId,
        staffEmail: staffEmail,
        branchIds: _parseBranchIds(d),
        startDate: startDate,
        endDate: endDate,
        leaveType: leaveType,
        reason: HrSafety.text(d['reason']),
        status: LeaveStatus.fromKey(HrSafety.normalizeStatus(d['status'],
            fallback: LeaveStatus.pending.key)),
        requestedAt: requestedAt ?? TimeUtils.nowQatar(),
        reviewedBy: _optionalText(d['reviewedBy']),
        reviewedAt: _parseNullableDate(d['reviewedAt']),
        reviewNote: _optionalText(d['reviewNote']),
        totalDays: totalDays <= 0 ? 1 : totalDays,
        isPaid: effectiveIsPaid,
      );
    } catch (e, stack) {
      debugPrint('Skipped malformed $source $id: $e\n$stack');
      return null;
    }
  }

  static String? _optionalText(dynamic value) {
    final text = HrSafety.text(value).trim();
    return text.isEmpty ? null : text;
  }

  static String _dateStr(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static DateTime? _parseNullableDate(dynamic value) {
    final parsed = HrSafety.date(value);
    if (parsed != null) return DateTime(parsed.year, parsed.month, parsed.day);
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final parsedStr = DateTime.tryParse(trimmed);
      if (parsedStr != null) return DateTime(parsedStr.year, parsedStr.month, parsedStr.day);
      final p = trimmed.split('-');
      if (p.length >= 3) {
        final year = int.tryParse(p[0]);
        final month = int.tryParse(p[1]);
        final day = int.tryParse(p[2]);
        if (year != null && month != null && day != null) {
          return DateTime(year, month, day);
        }
      }
    }
    return null;
  }

  static List<String> _parseBranchIds(Map<String, dynamic> data) {
    final ids = <String>{};
    ids.addAll(HrSafety.stringList(data['branchIds']));
    return ids.toList()..sort();
  }
}

/// Summary of leave balance for one staff member.
class LeaveBalance {
  final String staffId;
  final int annualUsed;
  final int sickUsed;
  final int unpaidUsed;
  final int emergencyUsed;
  final int totalApproved;
  final int totalPending;
  final int pendingAnnual;
  final int pendingSick;
  final int pendingUnpaid;
  final int pendingEmergency;
  final int annualQuota;
  final int sickQuota;

  int get annualRemaining => (annualQuota - annualUsed - pendingAnnual).clamp(0, annualQuota);
  int get sickRemaining => (sickQuota - sickUsed - pendingSick).clamp(0, sickQuota);

  const LeaveBalance({
    required this.staffId,
    required this.annualUsed,
    required this.sickUsed,
    required this.unpaidUsed,
    required this.emergencyUsed,
    required this.totalApproved,
    required this.totalPending,
    this.pendingAnnual = 0,
    this.pendingSick = 0,
    this.pendingUnpaid = 0,
    this.pendingEmergency = 0,
    this.annualQuota = 30,
    this.sickQuota = 14,
  });
}

// ─── Service ────────────────────────────────────────────────────────────────

class LeaveManagementService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final ValueNotifier<int> malformedRowCount = ValueNotifier<int>(0);

  static const String _col = 'leave_requests';
  static const String _attendance = 'attendance';

  // ── Submit ─────────────────────────────────────────────────────────────────

  Future<String> submitLeaveRequest({
    required String staffId,
    required String staffName,
    required String staffEmail,
    required List<String> branchIds,
    required DateTime startDate,
    required DateTime endDate,
    required LeaveType leaveType,
    required String reason,
    bool isPaid = true,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'submit leave requests');
    final effectiveIsPaid = leaveType == LeaveType.unpaid ? false : isPaid;

    // ── 0. Normalise dates to midnight so time-of-day cannot skew overlap checks ─
    final start = DateTime(startDate.year, startDate.month, startDate.day);
    final end = DateTime(endDate.year, endDate.month, endDate.day);

    if (end.isBefore(start)) {
      throw Exception('End date cannot be before start date.');
    }

    // ── 1. Hard cap: prevent absurdly long single-request spans ─────────────────
    // (365 calendar days ~= a sabbatical year; more than that is a data-entry error)
    if (end.difference(start).inDays > 365) {
      throw Exception(
          'A single leave request cannot span more than 365 calendar days. '
          'Split into multiple requests if needed.');
    }

    // ── 2. Fetch payroll config (pre-flight, outside transaction) ────────────────
    // Config is stable / rarely changes so a non-transactional read is safe here.
    Map<String, dynamic> config = {};
    try {
      final configDocId = branchIds.isNotEmpty ? branchIds.first : 'default';
      final configRef = _db.collection('payroll_config').doc(configDocId);
      var configSnap = await configRef.get();
      if (!configSnap.exists) {
        configSnap = await _db.collection('payroll_config').doc('default').get();
      }
      if (configSnap.exists) {
        config = configSnap.data() as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('⚠️ [Leave] Config fetch failed, using defaults: $e');
    }

    final weekendDays = (config['weekend_days'] as List?)
            ?.map((e) => (e as num).toInt())
            .toList() ??
        [DateTime.friday, DateTime.saturday];
    final annualQuota = (config['annual_leave_quota'] as num?)?.toInt() ?? 30;
    final sickQuota = (config['sick_leave_quota'] as num?)?.toInt() ?? 14;

    // ── 3. Working-day count ─────────────────────────────────────────────────────
    final totalDays = _countWorkingDays(start, end, weekendDays);
    if (totalDays <= 0) {
      throw Exception(
          'The selected leave period contains only weekend days or public holidays. '
          'Please choose a period that includes at least one working day.');
    }

    // ── 4. Overlap check (best-effort pre-check, outside transaction) ────────────
    // Firestore transactions only guarantee isolation for transaction.get(docRef).
    // Arbitrary .where() queries inside a transaction body do NOT provide
    // transactional isolation. Moving this outside gives the same effective
    // protection for leave requests (which are low-frequency, human-driven
    // operations) without false safety guarantees.
    final overlapSnap = await _db
        .collection(_col)
        .where('staffId', isEqualTo: staffId)
        .where('status', whereIn: ['pending', 'approved']).get();

    for (final doc in overlapSnap.docs) {
      final req = LeaveRequest.tryFromFirestore(doc);
      if (req == null) continue;
      // Normalise existing request dates for a consistent comparison
      final reqStart =
          DateTime(req.startDate.year, req.startDate.month, req.startDate.day);
      final reqEnd =
          DateTime(req.endDate.year, req.endDate.month, req.endDate.day);
      final overlaps = !reqEnd.isBefore(start) && !reqStart.isAfter(end);
      if (overlaps) {
        throw Exception(
          'This leave overlaps with an existing ${req.status.key} request '
          '(${_dateStr(req.startDate)} → ${_dateStr(req.endDate)}). '
          'Please cancel the existing request first or choose different dates.',
        );
      }
    }

    // ── 5. Quota enforcement (best-effort pre-check, outside transaction) ────────
    if (effectiveIsPaid) {
      final years = <int>{start.year, end.year};
      for (final y in years) {
        final yearStart = start.year == y ? start : DateTime(y, 1, 1);
        final yearEnd = end.year == y ? end : DateTime(y, 12, 31);
        final yearDays = _countWorkingDays(yearStart, yearEnd, weekendDays);
        if (yearDays <= 0) continue;

        final balance = await getStaffLeaveBalance(
          staffId,
          y,
          weekendDays: weekendDays,
          annualQuota: annualQuota,
          sickQuota: sickQuota,
        );

        if (leaveType == LeaveType.annual &&
            (balance.annualUsed + balance.pendingAnnual + yearDays) > annualQuota) {
          final remaining = (annualQuota - balance.annualUsed - balance.pendingAnnual).clamp(0, annualQuota);
          throw Exception(
              'Annual Leave quota exceeded for $y ($annualQuota days/year). '
              'Requested for $y: $yearDays day(s), Used: ${balance.annualUsed} day(s), Pending: ${balance.pendingAnnual} day(s). '
              'Remaining in $y: $remaining day(s).');
        }
        if (leaveType == LeaveType.sick &&
            (balance.sickUsed + balance.pendingSick + yearDays) > sickQuota) {
          final remaining = (sickQuota - balance.sickUsed - balance.pendingSick).clamp(0, sickQuota);
          throw Exception(
              'Sick Leave quota exceeded for $y ($sickQuota days/year). '
              'Requested for $y: $yearDays day(s), Used: ${balance.sickUsed} day(s), Pending: ${balance.pendingSick} day(s). '
              'Remaining in $y: $remaining day(s).');
        }
      }
    }

    // ── 6. Transactional write ───────────────────────────────────────────────────
    // Only the staff-doc read + leave-doc write are inside the transaction.
    // The staff-doc read acts as a serialisation lock: two concurrent requests
    // for the same staff member will be serialised by Firestore, so one will
    // always complete before the other reads the staff doc.
    final staffRef = _db.collection('staff').doc(staffId);
    final ref = _db.collection(_col).doc();

    await _db.runTransaction((transaction) async {
      final staffSnap = await transaction.get(staffRef);
      if (!staffSnap.exists) {
        throw Exception('Staff member not found. Please refresh and try again.');
      }

      final request = LeaveRequest(
        id: ref.id,
        staffId: staffId,
        staffName: staffName,
        staffEmail: staffEmail,
        branchIds: branchIds,
        startDate: start,
        endDate: end,
        leaveType: leaveType,
        reason: reason,
        status: LeaveStatus.pending,
        requestedAt: TimeUtils.nowQatar(),
        totalDays: totalDays,
        isPaid: effectiveIsPaid,
      );

      transaction.set(ref, request.toMap());
      transaction.update(staffRef, {
        'lastLeaveSubmittedAt': FieldValue.serverTimestamp(),
      });
    });

    debugPrint(
        '✅ [Leave] Request submitted: ${ref.id} for $staffName '
        '($start → $end, $totalDays working day(s), ${leaveType.label})');
    return ref.id;
  }


  Future<void> _assertLeaveNotCoveredByLockedPayroll({
    required DateTime startDate,
    required DateTime endDate,
    required List<String> branchIds,
    required String action,
  }) async {
    final normalizedBranches = _normalizeBranchIds(branchIds);
    if (normalizedBranches.isEmpty) return;

    final checkedPeriods = <String>{};
    var cursor = DateTime(startDate.year, startDate.month, 1);
    final lastMonth = DateTime(endDate.year, endDate.month, 1);
    while (!cursor.isAfter(lastMonth)) {
      for (final branchId in normalizedBranches) {
        final key = '${cursor.year}-${cursor.month}:$branchId';
        if (!checkedPeriods.add(key)) continue;
        final isLocked = await AttendanceActionGuard.checkPayrollLockedForBranch(
          db: _db,
          month: cursor.month,
          year: cursor.year,
          branchId: branchId,
        );
        if (isLocked) {
          throw Exception(
            'Cannot $action: dates fall within a locked payroll period '
            '(${cursor.month.toString().padLeft(2, '0')}/${cursor.year}) '
            'for branch $branchId.',
          );
        }
      }
      cursor = DateTime(cursor.year, cursor.month + 1, 1);
    }
  }

  // ── Approve ────────────────────────────────────────────────────────────────

  /// Approve a leave request and create attendance records for each day.
  Future<void> approveLeave({
    required String requestId,
    required String reviewedBy,
    String? reviewNote,
    String? operationId,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'approve leave');
    final docRef = _db.collection(_col).doc(requestId);
    final preflightSnap = await docRef.get();
    if (!preflightSnap.exists) throw Exception('Leave request not found.');
    final preflightReq = LeaveRequest.fromFirestore(preflightSnap);
    if (preflightReq.status == LeaveStatus.approved) return;
    if (preflightReq.status != LeaveStatus.pending) {
      throw Exception('This leave request was already handled.');
    }

    // Merge leave branchIds with staff branchIds so payroll lock checks cover
    // every branch this employee belongs to, even when attendance docs do not exist yet.
    var lockCheckBranches = preflightReq.branchIds;
    try {
      final staffSnap =
          await _db.collection('staff').doc(preflightReq.staffId).get();
      if (staffSnap.exists) {
        lockCheckBranches = _normalizeBranchIds([
          ...preflightReq.branchIds,
          ...HrSafety.stringList(staffSnap.data()?['branchIds']),
        ]);
      }
    } catch (_) {}
    await _assertLeaveNotCoveredByLockedPayroll(
      startDate: preflightReq.startDate,
      endDate: preflightReq.endDate,
      branchIds: lockCheckBranches,
      action: 'approve leave',
    );

    await _db.runTransaction((tx) async {
      final latest = await tx.get(docRef);
      if (!latest.exists) throw Exception('Leave request not found.');
      final request = LeaveRequest.fromFirestore(latest);
      if (request.status == LeaveStatus.approved) return;
      if (request.status != LeaveStatus.pending) {
        throw Exception('This leave request was already handled.');
      }

      // Fetch the staff doc to get the full list of branchIds for this employee.
      // This ensures the attendance records are queryable by all their branches
      // (critical for multi-branch payroll runs to see leave as approved_leave
      // rather than absent).
      final staffDocRef = _db.collection('staff').doc(request.staffId);
      final staffSnap = await tx.get(staffDocRef);
      final staffBranchIds = staffSnap.exists
          ? HrSafety.stringList(staffSnap.data()?['branchIds'])
          : <String>[];
      // Merge leave branchIds with staff doc branchIds (deduped, sorted).
      final mergedBranchIds = <String>{
        ...request.branchIds,
        ...staffBranchIds,
      }.where((id) => id.trim().isNotEmpty).toList()..sort();
      // Fall back to the leave request's branchIds if the merge is empty.
      final effectiveBranchIds =
          mergedBranchIds.isNotEmpty ? mergedBranchIds : request.branchIds;

      // Fetch branch payroll config to get weekend days
      Map<String, dynamic> config = {};
      try {
        final configDocId =
            effectiveBranchIds.isNotEmpty ? effectiveBranchIds.first : 'default';
        final configRef = _db.collection('payroll_config').doc(configDocId);
        var configSnap = await tx.get(configRef);
        if (!configSnap.exists) {
          configSnap = await tx.get(_db.collection('payroll_config').doc('default'));
        }
        if (configSnap.exists) {
          config = configSnap.data() as Map<String, dynamic>;
        }
      } catch (_) {}

      final weekendDays = (config['weekend_days'] as List?)
              ?.map((e) => (e as num).toInt())
              .toList() ??
          [DateTime.friday, DateTime.saturday];

      final days = _getDaysInRange(request.startDate, request.endDate)
          .where((d) => !weekendDays.contains(d.weekday))
          .toList();

      // [H-3 FIX] Guard: if the leave covers only weekend/off days, the
      // attendance write loop would be a no-op — the leave would appear
      // approved in Firestore but create zero attendance records, silently
      // breaking payroll calculations. Reject with a clear message instead.
      if (days.isEmpty) {
        throw Exception(
          'This leave request covers only weekend or off days. '
          'No working days are affected. Please reject or adjust the date range.',
        );
      }
      final attendanceRefs = {
        for (final day in days)
          _dateStr(day): _db.collection(_attendance).doc(
                _attendanceDocId(request.staffId, _dateStr(day)),
              ),
      };
      final attendanceSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final entry in attendanceRefs.entries) {
        attendanceSnaps[entry.key] = await tx.get(entry.value);
      }

      for (final entry in attendanceSnaps.entries) {
        final snap = entry.value;
        if (!snap.exists) continue;
        final d = HrSafety.map(snap.data());
        if (HrSafety.isPayrollLocked(d)) {
          throw Exception(
            'This leave overlaps attendance that is locked by payroll.',
          );
        }
        final existingLeaveId = HrSafety.text(d['leaveRequestId']).trim();
        final status = HrSafety.normalizeStatus(d['status']);
        final hasClockIn = HrSafety.date(d['clockIn']) != null;
        final hasClockOut = HrSafety.date(d['clockOut']) != null;
        final isSameLeave = existingLeaveId == requestId;
        final leaveStatus = status == 'approved_leave' ||
            status == 'unpaid_leave' ||
            status == 'leave';
        final replaceable = isSameLeave ||
            status == 'absent' ||
            status == 'scheduled' ||
            status == 'restaurant_closed' ||
            status == 'day_off' ||
            status.isEmpty;

        if (!replaceable ||
            (hasClockIn || hasClockOut) ||
            (leaveStatus && !isSameLeave)) {
          throw Exception(
            'This leave overlaps an attendance record that already has activity. Regularize that record before approving leave.',
          );
        }
      }

      tx.update(docRef, {
        'status': LeaveStatus.approved.key,
        'reviewedBy': reviewedBy,
        'reviewedAt': FieldValue.serverTimestamp(),
        'reviewNote': reviewNote ?? '',
        'approvedOperationId': operationId ?? 'approve_leave_$requestId',
        'lastActionAt': FieldValue.serverTimestamp(),
        'lastActionBy': reviewedBy,
      });

      for (final day in days) {
        final dateStr = _dateStr(day);
        final attRef = attendanceRefs[dateStr]!;
        final existingSnap = attendanceSnaps[dateStr];
        final existingData = (existingSnap != null && existingSnap.exists)
            ? HrSafety.map(existingSnap.data())
            : const <String, dynamic>{};
        final replacingAbsent =
            HrSafety.normalizeStatus(existingData['status']) == 'absent';

        final attData = <String, dynamic>{
          'staffId': request.staffId,
          'staffEmail': request.staffEmail,
          'staffName': request.staffName,
          // Use merged branchIds so payroll queries for any branch find this record.
          'branchIds': effectiveBranchIds,
          'date': dateStr,
          'clockIn': null,
          'clockOut': null,
          'status': request.isPaid ? 'approved_leave' : 'unpaid_leave',
          'leaveType': request.leaveType.key,
          'leaveRequestId': requestId,
          'leaveApprovedAt': FieldValue.serverTimestamp(),
          'leaveApprovedBy': reviewedBy,
          'lateMinutes': 0,
          'earlyLeaveMinutes': 0,
          'overtimeMinutes': 0,
          'totalHoursWorked': 0.0,
          'scheduledStart': replacingAbsent
              ? (existingData['scheduledStart'] ?? '')
              : '',
          'scheduledEnd': replacingAbsent
              ? (existingData['scheduledEnd'] ?? '')
              : '',
          'shiftId': replacingAbsent
              ? (existingData['shiftId'] ?? '')
              : '',
          'isApproved': true,
          'approvedBy': reviewedBy,
          'note': 'Approved ${request.leaveType.label} - ${request.reason}',
          'isAutoAbsent': false,
          'updatedAt': FieldValue.serverTimestamp(),
          if (!replacingAbsent || existingData['createdAt'] == null)
            'createdAt': FieldValue.serverTimestamp(),
        };
        tx.set(attRef, attData, SetOptions(merge: true));
      }
    });
    debugPrint(
        '✅ [Leave] Approved: $requestId attendance records created/updated');
  }

  // ── Reject ─────────────────────────────────────────────────────────────────

  Future<void> rejectLeave({
    required String requestId,
    required String reviewedBy,
    required String reviewNote,
    String? operationId,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'reject leave');
    if (reviewNote.trim().isEmpty) {
      throw Exception('A reason is required when rejecting a leave request.');
    }

    final docRef = _db.collection(_col).doc(requestId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists) throw Exception('Leave request not found.');
      final request = LeaveRequest.fromFirestore(snap);
      if (request.status == LeaveStatus.rejected) return;
      if (request.status != LeaveStatus.pending) {
        throw Exception('This leave request was already handled.');
      }
      tx.update(docRef, {
        'status': LeaveStatus.rejected.key,
        'reviewedBy': reviewedBy,
        'reviewedAt': FieldValue.serverTimestamp(),
        'reviewNote': reviewNote,
        'rejectedOperationId': operationId ?? 'reject_leave_$requestId',
        'lastActionAt': FieldValue.serverTimestamp(),
        'lastActionBy': reviewedBy,
      });
    });
  }

  // ── Cancel ─────────────────────────────────────────────────────────────────

  Future<void> cancelLeave({
    required String requestId,
    required String cancelledBy,
    String? reason,
    String? operationId,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'cancel leave');
    final docRef = _db.collection(_col).doc(requestId);
    final snap = await docRef.get();
    if (!snap.exists) return;

    final request = LeaveRequest.fromFirestore(snap);
    if (request.status == LeaveStatus.cancelled) return;
    if (request.status == LeaveStatus.rejected) {
      throw Exception('Rejected leave requests cannot be cancelled.');
    }

    // Check payroll_runs locks across the full leave span even when attendance docs
    // are missing (or were never created yet).
    var lockCheckBranches = request.branchIds;
    try {
      final staffSnap = await _db.collection('staff').doc(request.staffId).get();
      if (staffSnap.exists) {
        lockCheckBranches = _normalizeBranchIds([
          ...request.branchIds,
          ...HrSafety.stringList(staffSnap.data()?['branchIds']),
        ]);
      }
    } catch (_) {}
    await _assertLeaveNotCoveredByLockedPayroll(
      startDate: request.startDate,
      endDate: request.endDate,
      branchIds: lockCheckBranches,
      action: 'cancel leave',
    );

    // Pre-flight lookup for attendance records matching leaveRequestId
    final preflightAttRefs = <DocumentReference<Map<String, dynamic>>>{};
    if (request.status == LeaveStatus.approved) {
      try {
        final attSnap = await _db
            .collection(_attendance)
            .where('leaveRequestId', isEqualTo: requestId)
            .get();
        preflightAttRefs.addAll(attSnap.docs.map((doc) => doc.reference));
      } catch (_) {}
    }

    await _db.runTransaction((tx) async {
      final latest = await tx.get(docRef);
      if (!latest.exists) return;
      final latestRequest = LeaveRequest.fromFirestore(latest);
      if (latestRequest.status == LeaveStatus.cancelled) return;
      if (latestRequest.status == LeaveStatus.rejected) {
        throw Exception('Rejected leave requests cannot be cancelled.');
      }

      final attRefs = <DocumentReference<Map<String, dynamic>>>{...preflightAttRefs};
      if (latestRequest.status == LeaveStatus.approved) {
        for (final day in _getDaysInRange(latestRequest.startDate, latestRequest.endDate)) {
          final dateStr = _dateStr(day);
          attRefs.add(_db
              .collection(_attendance)
              .doc(_attendanceDocId(latestRequest.staffId, dateStr)));
        }
      }

      final attendanceSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in attRefs) {
        attendanceSnaps.add(await tx.get(ref));
      }

      var cleanedRecords = 0;
      var deletedRecords = 0;
      for (final att in attendanceSnaps) {
        if (!att.exists) continue;
        final d = HrSafety.map(att.data());
        final leaveId = HrSafety.text(d['leaveRequestId']).trim();
        if (leaveId != requestId) continue;
        if (HrSafety.isPayrollLocked(d)) {
          throw Exception(
            'This leave cannot be cancelled because related attendance is locked by payroll.',
          );
        }
        final status = HrSafety.normalizeStatus(d['status']);
        if (status == 'approved_leave' || status == 'unpaid_leave') {
          final recordDate = LeaveRequest._parseNullableDate(d['date']);
          final nowQatar = TimeUtils.nowQatar();
          final today = DateTime(nowQatar.year, nowQatar.month, nowQatar.day);
          final isPastOrToday = recordDate != null && !recordDate.isAfter(today);
          if (isPastOrToday) {
            tx.update(att.reference, {
              'status': 'cancelled_leave_review',
              'requiresReview': true,
              'leaveRequestId': FieldValue.delete(),
              'leaveType': FieldValue.delete(),
              'leaveCancelledAt': FieldValue.serverTimestamp(),
              'leaveCancelledBy': cancelledBy,
              'note': 'Leave cancelled by $cancelledBy; flagged for manager review before payroll.',
              'updatedAt': FieldValue.serverTimestamp(),
            });
            cleanedRecords++;
          } else {
            tx.delete(att.reference);
            deletedRecords++;
          }
        } else {
          tx.update(att.reference, {
            'leaveRequestId': FieldValue.delete(),
            'leaveType': FieldValue.delete(),
            'leaveCancelledAt': FieldValue.serverTimestamp(),
            'leaveCancelledBy': cancelledBy,
            'note': 'Leave cancelled. Previous leave reference removed.',
            'updatedAt': FieldValue.serverTimestamp(),
          });
          cleanedRecords++;
        }
      }

      tx.update(docRef, {
        'status': LeaveStatus.cancelled.key,
        'reviewedBy': cancelledBy,
        'reviewedAt': FieldValue.serverTimestamp(),
        'reviewNote': reason?.trim().isNotEmpty == true
            ? reason!.trim()
            : 'Cancelled by $cancelledBy',
        'cancelledBy': cancelledBy,
        'cancelledAt': FieldValue.serverTimestamp(),
        'cancelOperationId': operationId ?? 'cancel_leave_$requestId',
        'attendanceRecordsDeleted': deletedRecords,
        'attendanceRecordsCleaned': cleanedRecords,
        'lastActionAt': FieldValue.serverTimestamp(),
        'lastActionBy': cancelledBy,
      });
    });
  }

  // ── Streams ────────────────────────────────────────────────────────────────

  Stream<List<LeaveRequest>> getLeaveRequestsStream({
    required List<String> branchIds,
    LeaveStatus? statusFilter,
    String? staffId,
    bool isSuperAdmin = false,
    int limit = 100,
  }) {
    final filterBranchIds = _normalizeBranchIds(branchIds);
    Query<Map<String, dynamic>> query = _db
        .collection(_col)
        .orderBy('requestedAt', descending: true)
        .limit(limit);

    if (staffId != null && staffId.isNotEmpty) {
      query = query.where('staffId', isEqualTo: staffId);
    }

    if (statusFilter != null) {
      query = query.where('status', isEqualTo: statusFilter.key);
    }

    return _shareStream(
      BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: staffId != null && staffId.isNotEmpty
            ? const <String>[]
            : filterBranchIds,
        isSuperAdmin:
            (staffId != null && staffId.isNotEmpty) || isSuperAdmin,
        operation: 'Leave requests stream',
      ).map((snap) {
        var skipped = 0;
        final requests = <LeaveRequest>[];
        for (final doc in snap.docs) {
          final request = LeaveRequest.tryFromFirestore(doc);
          if (request == null) {
            skipped++;
            continue;
          }
          if ((staffId != null && staffId.isNotEmpty) ||
              (filterBranchIds.isEmpty && isSuperAdmin) ||
              request.branchIds.any(filterBranchIds.contains)) {
            requests.add(request);
          }
        }
        if (skipped > 0) {
          debugPrint('Skipped $skipped malformed leave request rows.');
        }
        if (malformedRowCount.value != skipped) {
          malformedRowCount.value = skipped;
        }
        return requests;
      }),
    );
  }

  Stream<List<LeaveRequest>> getPendingLeavesStream({
    required List<String> branchIds,
    bool isSuperAdmin = false,
  }) {
    return getLeaveRequestsStream(
      branchIds: branchIds,
      statusFilter: LeaveStatus.pending,
      isSuperAdmin: isSuperAdmin,
    );
  }

  Stream<List<LeaveRequest>> getStaffLeaveHistoryStream(String staffId) {
    return getLeaveRequestsStream(branchIds: [], staffId: staffId);
  }

  // ── Balance ────────────────────────────────────────────────────────────────

  Future<LeaveBalance> getStaffLeaveBalance(String staffId, int year,
      {List<int> weekendDays = const [
        DateTime.friday,
        DateTime.saturday
      ],
      int annualQuota = 30,
      int sickQuota = 14,
  }) async {
    // [Pass 3 Fix: Cross-Year Multi-Month Leave Boundary]
    // Include leaves starting from the start of the previous year to account for
    // extended leaves that overlap into this year.
    final startLimit = '${year - 1}-01-01';
    final endLimit = '${year + 1}-01-31';

    late List<DocumentSnapshot> docs;
    try {
      final snap = await _db
          .collection(_col)
          .where('staffId', isEqualTo: staffId)
          .where('startDate', isGreaterThanOrEqualTo: startLimit)
          .where('startDate', isLessThanOrEqualTo: endLimit)
          .get();
      docs = snap.docs;
    } catch (e) {
      debugPrint(
          '⚠️ [Leave Balance] Scoped query failed, falling back to full career fetch: $e');
      final snap =
          await _db.collection(_col).where('staffId', isEqualTo: staffId).get();
      docs = snap.docs;
    }

    int annualUsed = 0, sickUsed = 0, unpaidUsed = 0, emergencyUsed = 0;
    int totalApproved = 0, totalPending = 0;
    int pendingAnnual = 0, pendingSick = 0, pendingUnpaid = 0, pendingEmergency = 0;

    for (final doc in docs) {
      final req = LeaveRequest.tryFromFirestore(doc);
      if (req == null) continue;
      if (req.startDate.year != year && req.endDate.year != year) continue;

      int daysInYear = 0;
      var current = DateTime(req.startDate.year, req.startDate.month, req.startDate.day);
      final last = DateTime(req.endDate.year, req.endDate.month, req.endDate.day);
      while (!current.isAfter(last)) {
        if (current.year == year && !weekendDays.contains(current.weekday)) {
          daysInYear++;
        }
        current = DateTime(current.year, current.month, current.day + 1);
      }

      if (daysInYear == 0) continue;

      if (req.status == LeaveStatus.approved) {
        totalApproved += daysInYear;
        switch (req.leaveType) {
          case LeaveType.annual:
            annualUsed += daysInYear;
            break;
          case LeaveType.sick:
            sickUsed += daysInYear;
            break;
          case LeaveType.unpaid:
            unpaidUsed += daysInYear;
            break;
          case LeaveType.emergency:
            emergencyUsed += daysInYear;
            break;
          default:
            break;
        }
      } else if (req.status == LeaveStatus.pending) {
        totalPending += daysInYear;
        switch (req.leaveType) {
          case LeaveType.annual:
            pendingAnnual += daysInYear;
            break;
          case LeaveType.sick:
            pendingSick += daysInYear;
            break;
          case LeaveType.unpaid:
            pendingUnpaid += daysInYear;
            break;
          case LeaveType.emergency:
            pendingEmergency += daysInYear;
            break;
          default:
            break;
        }
      }
    }

    return LeaveBalance(
      staffId: staffId,
      annualUsed: annualUsed,
      sickUsed: sickUsed,
      unpaidUsed: unpaidUsed,
      emergencyUsed: emergencyUsed,
      totalApproved: totalApproved,
      totalPending: totalPending,
      pendingAnnual: pendingAnnual,
      pendingSick: pendingSick,
      pendingUnpaid: pendingUnpaid,
      pendingEmergency: pendingEmergency,
      annualQuota: annualQuota,
      sickQuota: sickQuota,
    );
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  Future<void> _assertAttendanceFeatureEnabled({required String action}) {
    return HrSafety.requireAttendanceEnabled(_db, action: action);
  }

  int _countWorkingDays(DateTime start, DateTime end, List<int> weekendDays) {
    int count = 0;
    var current = DateTime(start.year, start.month, start.day);
    final last = DateTime(end.year, end.month, end.day);
    while (!current.isAfter(last)) {
      if (!weekendDays.contains(current.weekday)) {
        count++;
      }
      current = DateTime(current.year, current.month, current.day + 1);
    }
    return count;
  }

  List<DateTime> _getDaysInRange(DateTime start, DateTime end) {
    final days = <DateTime>[];
    var current = DateTime(start.year, start.month, start.day);
    final last = DateTime(end.year, end.month, end.day);
    while (!current.isAfter(last)) {
      days.add(current);
      current = DateTime(current.year, current.month, current.day + 1);
    }
    return days;
  }

  List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  String _dateStr(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  String _attendanceDocId(String staffId, String date) {
    return 'attendance_${_safeDocIdSegment(staffId)}_$date';
  }

  String _safeDocIdSegment(String value) {
    final sanitized = value
        .trim()
        .toLowerCase()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^a-z0-9@._-]'), '_');
    return sanitized.isEmpty ? 'unknown' : sanitized;
  }
}
