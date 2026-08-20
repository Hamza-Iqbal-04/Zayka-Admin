// lib/services/pos/reservation_model.dart
// Data model for the Table Reservation System

import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Widgets/TimeUtils.dart';

/// Status of a table reservation
enum ReservationStatus { upcoming, seated, completed, cancelled, noShow }

extension ReservationStatusExtension on ReservationStatus {
  String get firestoreValue {
    switch (this) {
      case ReservationStatus.upcoming:
        return 'upcoming';
      case ReservationStatus.seated:
        return 'seated';
      case ReservationStatus.completed:
        return 'completed';
      case ReservationStatus.cancelled:
        return 'cancelled';
      case ReservationStatus.noShow:
        return 'no_show';
    }
  }

  String get displayLabel {
    switch (this) {
      case ReservationStatus.upcoming:
        return 'UPCOMING';
      case ReservationStatus.seated:
        return 'SEATED';
      case ReservationStatus.completed:
        return 'COMPLETED';
      case ReservationStatus.cancelled:
        return 'CANCELLED';
      case ReservationStatus.noShow:
        return 'NO SHOW';
    }
  }

  static ReservationStatus fromString(String? value) {
    switch ((value ?? '').toLowerCase()) {
      case 'seated':
        return ReservationStatus.seated;
      case 'completed':
        return ReservationStatus.completed;
      case 'cancelled':
        return ReservationStatus.cancelled;
      case 'no_show':
        return ReservationStatus.noShow;
      default:
        return ReservationStatus.upcoming;
    }
  }

  bool get isActive => this == ReservationStatus.upcoming;
  bool get isTerminal =>
      this == ReservationStatus.completed ||
      this == ReservationStatus.cancelled ||
      this == ReservationStatus.noShow;
}

class ReservationSlotAvailability {
  final DateTime slot;
  final bool available;
  final String? reason;
  final TableReservation? conflict;

  const ReservationSlotAvailability({
    required this.slot,
    required this.available,
    this.reason,
    this.conflict,
  });
}

class ReservationTableAvailability {
  final String tableId;
  final String tableName;
  final bool available;
  final String? reason;
  final TableReservation? conflict;

  const ReservationTableAvailability({
    required this.tableId,
    required this.tableName,
    required this.available,
    this.reason,
    this.conflict,
  });
}

class ReservationActionResult {
  final ReservationStatus status;
  final String message;

  const ReservationActionResult({
    required this.status,
    required this.message,
  });
}

/// Represents a table reservation made by staff on behalf of a customer
class TableReservation {
  final String id;
  final List<String> branchIds;
  final String tableId;
  final String tableName;
  final String customerName;
  final String? customerPhone;
  final int partySize;
  final DateTime dateTime;
  final int durationMinutes;
  final String? notes;
  final ReservationStatus status;
  final String createdBy;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final DateTime? statusChangedAt;
  final String? statusChangedBy;
  final DateTime? seatedAt;
  final DateTime? completedAt;
  final String? completedBy;
  final DateTime? cancelledAt;
  final DateTime? noShowAt;

  const TableReservation({
    required this.id,
    this.branchIds = const [],
    required this.tableId,
    required this.tableName,
    required this.customerName,
    this.customerPhone,
    required this.partySize,
    required this.dateTime,
    this.durationMinutes = 90,
    this.notes,
    required this.status,
    required this.createdBy,
    required this.createdAt,
    this.updatedAt,
    this.statusChangedAt,
    this.statusChangedBy,
    this.seatedAt,
    this.completedAt,
    this.completedBy,
    this.cancelledAt,
    this.noShowAt,
  });

  bool get isUpcoming => status == ReservationStatus.upcoming;
  bool get isSeated => status == ReservationStatus.seated;
  bool get isCompleted => status == ReservationStatus.completed;
  bool get isCancelled => status == ReservationStatus.cancelled;
  bool get isNoShow => status == ReservationStatus.noShow;
  bool get isActive => status == ReservationStatus.upcoming;
  bool get isTerminal => status.isTerminal;
  DateTime get endTime => dateTime.add(Duration(minutes: durationMinutes));
  int get startAtMs => dateTime.millisecondsSinceEpoch;
  int get endAtMs => endTime.millisecondsSinceEpoch;

  factory TableReservation.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final dateTime = _readDate(data['dateTime']) ??
        _readDate(data['startAt']) ??
        TimeUtils.nowQatar();
    final createdAt = _readDate(data['createdAt']) ?? TimeUtils.nowQatar();
    final branchIds = _readStringList(data['branchIds']);
    final legacyBranchId = data['branchId']?.toString().trim();
    if (branchIds.isEmpty &&
        legacyBranchId != null &&
        legacyBranchId.isNotEmpty) {
      branchIds.add(legacyBranchId);
    }

    return TableReservation(
      id: doc.id,
      branchIds: branchIds,
      tableId: data['tableId']?.toString() ?? '',
      tableName: data['tableName']?.toString() ?? 'Table',
      customerName: data['customerName']?.toString() ?? 'Guest',
      customerPhone: data['customerPhone']?.toString(),
      partySize:
          ((data['partySize'] as num?)?.toInt() ?? 1).clamp(1, 500).toInt(),
      dateTime: dateTime,
      durationMinutes: ((data['durationMinutes'] as num?)?.toInt() ?? 90)
          .clamp(15, 1440)
          .toInt(),
      notes: data['notes']?.toString(),
      status: ReservationStatusExtension.fromString(data['status']?.toString()),
      createdBy: data['createdBy']?.toString() ?? 'Staff',
      createdAt: createdAt,
      updatedAt: _readDate(data['updatedAt']),
      statusChangedAt: _readDate(data['statusChangedAt']),
      statusChangedBy: data['statusChangedBy']?.toString(),
      seatedAt: _readDate(data['seatedAt']),
      completedAt: _readDate(data['completedAt']),
      completedBy: data['completedBy']?.toString(),
      cancelledAt: _readDate(data['cancelledAt']),
      noShowAt: _readDate(data['noShowAt']),
    );
  }

  Map<String, dynamic> toMap({required String branchId}) {
    return {
      'branchIds': [branchId],
      'tableId': tableId,
      'tableName': tableName,
      'customerName': customerName,
      if (customerPhone != null && customerPhone!.isNotEmpty)
        'customerPhone': customerPhone,
      'partySize': partySize,
      'dateTime': Timestamp.fromDate(dateTime),
      'durationMinutes': durationMinutes,
      'startAtMs': startAtMs,
      'endAtMs': endAtMs,
      if (notes != null && notes!.isNotEmpty) 'notes': notes,
      'status': status.firestoreValue,
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'statusChangedAt': FieldValue.serverTimestamp(),
      'statusChangedBy': createdBy,
      if (seatedAt != null) 'seatedAt': Timestamp.fromDate(seatedAt!),
      if (completedAt != null) 'completedAt': Timestamp.fromDate(completedAt!),
      if (completedBy != null) 'completedBy': completedBy,
      if (cancelledAt != null) 'cancelledAt': Timestamp.fromDate(cancelledAt!),
      if (noShowAt != null) 'noShowAt': Timestamp.fromDate(noShowAt!),
      'auditTrail': [
        {
          'action': 'created',
          'by': createdBy,
          'at': Timestamp.fromDate(TimeUtils.nowQatar()),
        }
      ],
    };
  }

  TableReservation copyWith({
    ReservationStatus? status,
    DateTime? updatedAt,
    DateTime? statusChangedAt,
    String? statusChangedBy,
    DateTime? seatedAt,
    DateTime? completedAt,
    String? completedBy,
    DateTime? cancelledAt,
    DateTime? noShowAt,
  }) {
    return TableReservation(
      id: id,
      branchIds: branchIds,
      tableId: tableId,
      tableName: tableName,
      customerName: customerName,
      customerPhone: customerPhone,
      partySize: partySize,
      dateTime: dateTime,
      durationMinutes: durationMinutes,
      notes: notes,
      status: status ?? this.status,
      createdBy: createdBy,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      statusChangedAt: statusChangedAt ?? this.statusChangedAt,
      statusChangedBy: statusChangedBy ?? this.statusChangedBy,
      seatedAt: seatedAt ?? this.seatedAt,
      completedAt: completedAt ?? this.completedAt,
      completedBy: completedBy ?? this.completedBy,
      cancelledAt: cancelledAt ?? this.cancelledAt,
      noShowAt: noShowAt ?? this.noShowAt,
    );
  }

  /// Display-friendly time string (e.g. "7:30 PM")
  String get timeDisplay {
    final hour = dateTime.hour;
    final minute = dateTime.minute.toString().padLeft(2, '0');
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour == 0
        ? 12
        : hour > 12
            ? hour - 12
            : hour;
    return '$displayHour:$minute $period';
  }

  /// Display-friendly date string (e.g. "Today, Apr 19" or "Apr 20")
  String get dateDisplay {
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    final resDate = DateTime(dateTime.year, dateTime.month, dateTime.day);
    if (resDate == today) return 'Today';
    if (resDate == today.add(const Duration(days: 1))) return 'Tomorrow';
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    return '${months[dateTime.month]} ${dateTime.day}';
  }

  static DateTime? _readDate(dynamic value) {
    if (value is Timestamp) return TimeUtils.getRestaurantTime(value.toDate());
    if (value is DateTime) return TimeUtils.getRestaurantTime(value);
    if (value is num) {
      return TimeUtils.getRestaurantTime(
        DateTime.fromMillisecondsSinceEpoch(value.toInt()),
      );
    }
    if (value is String && value.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(value.trim());
      return parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
    }
    return null;
  }

  static List<String> _readStringList(dynamic value) {
    if (value is! Iterable) return <String>[];
    return value
        .map((e) => e?.toString().trim() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
  }
}

/// Time slot options for reservations (11 AM – 11 PM, 30-min intervals)
class ReservationTimeSlots {
  static List<DateTime> getSlotsForDate(DateTime date) {
    final slots = <DateTime>[];
    final base = DateTime(date.year, date.month, date.day, 11, 0); // 11:00 AM
    for (int i = 0; i < 25; i++) {
      // 11:00 AM to 11:00 PM = 24 half-hours
      slots.add(base.add(Duration(minutes: i * 30)));
    }
    return slots;
  }

  static String formatSlot(DateTime slot) {
    final hour = slot.hour;
    final minute = slot.minute.toString().padLeft(2, '0');
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour == 0
        ? 12
        : hour > 12
            ? hour - 12
            : hour;
    return '$displayHour:$minute $period';
  }
}
