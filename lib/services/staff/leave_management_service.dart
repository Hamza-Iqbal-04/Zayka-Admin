// lib/services/staff/leave_management_service.dart
// Industry-grade Leave Management: request → approve/reject → attendance sync

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../core/branch_query_snapshot_helper.dart';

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
      .firstWhere((s) => s.key == key, orElse: () => LeaveStatus.pending);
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

  Map<String, dynamic> toMap() => {
        'staffId': staffId,
        'staffName': staffName,
        'staffEmail': staffEmail,
        'branchIds': branchIds,
        'startDate': _dateStr(startDate),
        'endDate': _dateStr(endDate),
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

  factory LeaveRequest.fromFirestore(DocumentSnapshot doc) {
    final d = doc.data() as Map<String, dynamic>;
    return LeaveRequest(
      id: doc.id,
      staffId: d['staffId'] as String? ?? '',
      staffName: d['staffName'] as String? ?? '',
      staffEmail: d['staffEmail'] as String? ?? '',
      branchIds: _parseBranchIds(d),
      startDate: _parseDate(d['startDate']),
      endDate: _parseDate(d['endDate']),
      leaveType: LeaveType.fromKey(d['leaveType'] as String? ?? 'other'),
      reason: d['reason'] as String? ?? '',
      status: LeaveStatus.fromKey(d['status'] as String? ?? 'pending'),
      requestedAt: _parseNullableDate(d['requestedAt']) ?? DateTime.now(),
      reviewedBy: d['reviewedBy'] as String?,
      reviewedAt: _parseNullableDate(d['reviewedAt']),
      reviewNote: d['reviewNote'] as String?,
      totalDays: (d['totalDays'] as num?)?.toInt() ?? 1,
      isPaid: d['isPaid'] as bool? ?? true,
    );
  }

  static String _dateStr(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static DateTime _parseDate(dynamic value) {
    return _parseNullableDate(value) ?? DateTime.now();
  }

  static DateTime? _parseNullableDate(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final parsed = DateTime.tryParse(trimmed);
      if (parsed != null) return parsed;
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
    final raw = data['branchIds'];
    if (raw is Iterable) {
      ids.addAll(
          raw.map((id) => id.toString().trim()).where((id) => id.isNotEmpty));
    }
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

  const LeaveBalance({
    required this.staffId,
    required this.annualUsed,
    required this.sickUsed,
    required this.unpaidUsed,
    required this.emergencyUsed,
    required this.totalApproved,
    required this.totalPending,
  });
}

// ─── Service ────────────────────────────────────────────────────────────────

class LeaveManagementService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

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
    if (endDate.isBefore(startDate)) {
      throw Exception('End date cannot be before start date.');
    }

    final staffRef = _db.collection('staff').doc(staffId);
    final ref = _db.collection(_col).doc();

    await _db.runTransaction((transaction) async {
      // 1. Lock the staff document to serialize submissions for this staff member
      final staffSnap = await transaction.get(staffRef);
      if (!staffSnap.exists) {
        throw Exception('Staff member not found.');
      }

      // 2. Fetch config for quotas and weekends
      final configDoc = branchIds.isNotEmpty ? branchIds.first : 'default';
      final configRef = _db.collection('payroll_config').doc(configDoc);
      var configSnap = await transaction.get(configRef);
      if (!configSnap.exists) {
        final defaultConfigRef = _db.collection('payroll_config').doc('default');
        configSnap = await transaction.get(defaultConfigRef);
      }
      final config =
          configSnap.exists ? configSnap.data() as Map<String, dynamic> : {};

      final weekendDays = (config['weekend_days'] as List?)
              ?.map((e) => (e as num).toInt())
              .toList() ??
          [DateTime.friday, DateTime.saturday];
      final annualQuota = (config['annual_leave_quota'] as num?)?.toInt() ?? 30;
      final sickQuota = (config['sick_leave_quota'] as num?)?.toInt() ?? 14;

      // 3. Calculate working days (exclude dynamic weekends)
      final totalDays = _countWorkingDays(startDate, endDate, weekendDays);
      if (totalDays <= 0) {
        throw Exception('Selected leave period contains only weekends or no working days.');
      }

      // 4. Check for overlapping pending/approved leave
      final overlapSnap = await _db
          .collection(_col)
          .where('staffId', isEqualTo: staffId)
          .where('status', whereIn: ['pending', 'approved'])
          .get();

      for (final doc in overlapSnap.docs) {
        final req = LeaveRequest.fromFirestore(doc);
        final overlaps =
            !req.endDate.isBefore(startDate) && !req.startDate.isAfter(endDate);
        if (overlaps) {
          throw Exception(
            'This leave overlaps with an existing ${req.status.key} request '
            '(${_dateStr(req.startDate)} → ${_dateStr(req.endDate)}). '
            'Please cancel the existing request first.',
          );
        }
      }

      // 5. Enforce Quotas if paid
      if (isPaid) {
        final balance = await getStaffLeaveBalance(staffId, startDate.year,
            weekendDays: weekendDays);
        if (leaveType == LeaveType.annual &&
            (balance.annualUsed + totalDays) > annualQuota) {
          throw Exception(
              'Exceeds Annual Leave Quota ($annualQuota days/year). You have already used ${balance.annualUsed} days.');
        }
        if (leaveType == LeaveType.sick &&
            (balance.sickUsed + totalDays) > sickQuota) {
          throw Exception(
              'Exceeds Sick Leave Quota ($sickQuota days/year). You have already used ${balance.sickUsed} days.');
        }
      }

      final request = LeaveRequest(
        id: ref.id,
        staffId: staffId,
        staffName: staffName,
        staffEmail: staffEmail,
        branchIds: branchIds,
        startDate: startDate,
        endDate: endDate,
        leaveType: leaveType,
        reason: reason,
        status: LeaveStatus.pending,
        requestedAt: DateTime.now(),
        totalDays: totalDays,
        isPaid: isPaid,
      );

      transaction.set(ref, request.toMap());
      transaction.update(staffRef, {
        'lastLeaveSubmittedAt': FieldValue.serverTimestamp(),
      });
    });

    debugPrint(
        '✅ [Leave] Request submitted transactionally: ${ref.id} for $staffName ($reason)');
    return ref.id;
  }

  // ── Approve ────────────────────────────────────────────────────────────────

  /// Approve a leave request and create attendance records for each day.
  Future<void> approveLeave({
    required String requestId,
    required String reviewedBy,
    String? reviewNote,
  }) async {
    final docRef = _db.collection(_col).doc(requestId);
    final snap = await docRef.get();
    if (!snap.exists) throw Exception('Leave request not found.');

    final request = LeaveRequest.fromFirestore(snap);
    if (request.status != LeaveStatus.pending) {
      throw Exception('Only pending requests can be approved.');
    }

    // Retrieve all attendance records in the leave date range in a single query with retry/fallback
    final Map<String, DocumentSnapshot> existingRecords = {};
    try {
      final snap = await _db
          .collection(_attendance)
          .where('staffId', isEqualTo: request.staffId)
          .where('date', isGreaterThanOrEqualTo: _dateStr(request.startDate))
          .where('date', isLessThanOrEqualTo: _dateStr(request.endDate))
          .get();
      for (final doc in snap.docs) {
        final d = doc.data();
        if (d.containsKey('date')) {
          existingRecords[d['date'] as String] = doc;
        }
      }
    } catch (e) {
      debugPrint('⚠️ [Leave approve] Composite query failed, falling back to sequential lookup: $e');
      final days = _getDaysInRange(request.startDate, request.endDate);
      for (final day in days) {
        final dateStr = _dateStr(day);
        final snap = await _db
            .collection(_attendance)
            .where('staffId', isEqualTo: request.staffId)
            .where('date', isEqualTo: dateStr)
            .limit(1)
            .get();
        if (snap.docs.isNotEmpty) {
          existingRecords[dateStr] = snap.docs.first;
        }
      }
    }

    final batch = _db.batch();

    // Update the leave request
    batch.update(docRef, {
      'status': LeaveStatus.approved.key,
      'reviewedBy': reviewedBy,
      'reviewedAt': FieldValue.serverTimestamp(),
      'reviewNote': reviewNote ?? '',
    });

    // Create or update attendance records for each day of the leave
    final days = _getDaysInRange(request.startDate, request.endDate);
    for (final day in days) {
      final dateStr = _dateStr(day);
      final existingDoc = existingRecords[dateStr];

      final attData = <String, dynamic>{
        'staffId': request.staffId,
        'staffEmail': request.staffEmail,
        'staffName': request.staffName,
        'branchIds': request.branchIds,
        'date': dateStr,
        'clockIn': null,
        'clockOut': null,
        'status': request.isPaid ? 'approved_leave' : 'unpaid_leave',
        'leaveType': request.leaveType.key,
        'leaveRequestId': requestId,
        'lateMinutes': 0,
        'earlyLeaveMinutes': 0,
        'overtimeMinutes': 0,
        'totalHoursWorked': 0.0,
        'scheduledStart': '',
        'scheduledEnd': '',
        'shiftId': '',
        'isApproved': true,
        'approvedBy': reviewedBy,
        'note': 'Approved ${request.leaveType.label} — ${request.reason}',
        'isAutoAbsent': false,
      };

      if (existingDoc != null) {
        // Update existing record to mark as leave
        batch.update(
            _db.collection(_attendance).doc(existingDoc.id), attData);
      } else {
        // Create new attendance record
        final newAttRef = _db.collection(_attendance).doc();
        attData['createdAt'] = FieldValue.serverTimestamp();
        batch.set(newAttRef, attData);
      }
    }

    await batch.commit();
    debugPrint(
        '✅ [Leave] Approved: $requestId (${days.length} attendance records created/updated)');
  }

  // ── Reject ─────────────────────────────────────────────────────────────────

  Future<void> rejectLeave({
    required String requestId,
    required String reviewedBy,
    required String reviewNote,
  }) async {
    if (reviewNote.trim().isEmpty) {
      throw Exception('A reason is required when rejecting a leave request.');
    }

    final docRef = _db.collection(_col).doc(requestId);
    await docRef.update({
      'status': LeaveStatus.rejected.key,
      'reviewedBy': reviewedBy,
      'reviewedAt': FieldValue.serverTimestamp(),
      'reviewNote': reviewNote,
    });
  }

  // ── Cancel ─────────────────────────────────────────────────────────────────

  Future<void> cancelLeave({
    required String requestId,
    required String cancelledBy,
  }) async {
    final docRef = _db.collection(_col).doc(requestId);
    final snap = await docRef.get();
    if (!snap.exists) return;

    final request = LeaveRequest.fromFirestore(snap);

    final batch = _db.batch();
    batch.update(docRef, {
      'status': LeaveStatus.cancelled.key,
      'reviewedBy': cancelledBy,
      'reviewedAt': FieldValue.serverTimestamp(),
      'reviewNote': 'Cancelled by $cancelledBy',
    });

    // Remove or clean up attendance records created for this leave
    if (request.status == LeaveStatus.approved) {
      final attSnap = await _db
          .collection(_attendance)
          .where('leaveRequestId', isEqualTo: requestId)
          .get();
      for (final doc in attSnap.docs) {
        final d = doc.data();
        final status = d['status'] as String? ?? '';
        if (status == 'approved_leave' || status == 'unpaid_leave') {
          batch.delete(doc.reference);
        } else {
          // Keep regularized/modified record, but remove leave references
          batch.update(doc.reference, {
            'leaveRequestId': FieldValue.delete(),
            'leaveType': FieldValue.delete(),
          });
        }
      }
    }

    await batch.commit();
  }

  // ── Streams ────────────────────────────────────────────────────────────────

  Stream<List<LeaveRequest>> getLeaveRequestsStream({
    required List<String> branchIds,
    LeaveStatus? statusFilter,
    String? staffId,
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

    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: staffId != null && staffId.isNotEmpty
          ? const <String>[]
          : filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'Leave requests stream',
    ).map((snap) => snap.docs
        .map((d) => LeaveRequest.fromFirestore(d))
        .where((request) =>
            staffId != null ||
            filterBranchIds.isEmpty ||
            request.branchIds.any(filterBranchIds.contains))
        .toList()));
  }

  Stream<List<LeaveRequest>> getPendingLeavesStream(
      {required List<String> branchIds}) {
    return getLeaveRequestsStream(
        branchIds: branchIds, statusFilter: LeaveStatus.pending);
  }

  Stream<List<LeaveRequest>> getStaffLeaveHistoryStream(String staffId) {
    return getLeaveRequestsStream(branchIds: [], staffId: staffId);
  }

  // ── Balance ────────────────────────────────────────────────────────────────

  Future<LeaveBalance> getStaffLeaveBalance(String staffId, int year,
      {List<int> weekendDays = const [
        DateTime.friday,
        DateTime.saturday
      ]}) async {
    final startLimit = '${year - 1}-12-01';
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
      debugPrint('⚠️ [Leave Balance] Scoped query failed, falling back to full career fetch: $e');
      final snap = await _db
          .collection(_col)
          .where('staffId', isEqualTo: staffId)
          .get();
      docs = snap.docs;
    }

    int annualUsed = 0, sickUsed = 0, unpaidUsed = 0, emergencyUsed = 0;
    int totalApproved = 0, totalPending = 0;

    for (final doc in docs) {
      final req = LeaveRequest.fromFirestore(doc);
      if (req.startDate.year != year && req.endDate.year != year) continue;

      int daysInYear = 0;
      var current = req.startDate;
      while (!current.isAfter(req.endDate)) {
        if (current.year == year && !weekendDays.contains(current.weekday)) {
          daysInYear++;
        }
        current = current.add(const Duration(days: 1));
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
    );
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  Future<void> _checkNoOverlap(
      String staffId, DateTime startDate, DateTime endDate) async {
    final snap = await _db
        .collection(_col)
        .where('staffId', isEqualTo: staffId)
        .where('status', whereIn: ['pending', 'approved']).get();

    for (final doc in snap.docs) {
      final req = LeaveRequest.fromFirestore(doc);
      final overlaps =
          !req.endDate.isBefore(startDate) && !req.startDate.isAfter(endDate);
      if (overlaps) {
        throw Exception(
          'This leave overlaps with an existing ${req.status.key} request '
          '(${_dateStr(req.startDate)} → ${_dateStr(req.endDate)}). '
          'Please cancel the existing request first.',
        );
      }
    }
  }

  int _countWorkingDays(DateTime start, DateTime end, List<int> weekendDays) {
    int count = 0;
    var current = start;
    while (!current.isAfter(end)) {
      if (!weekendDays.contains(current.weekday)) {
        count++;
      }
      current = current.add(const Duration(days: 1));
    }
    return count;
  }

  List<DateTime> _getDaysInRange(DateTime start, DateTime end) {
    final days = <DateTime>[];
    var current = start;
    while (!current.isAfter(end)) {
      days.add(current);
      current = current.add(const Duration(days: 1));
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
}
