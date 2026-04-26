// lib/services/pos/reservation_model.dart
// Data model for the Table Reservation System

import 'package:cloud_firestore/cloud_firestore.dart';

/// Status of a table reservation
enum ReservationStatus { upcoming, seated, cancelled, noShow }

extension ReservationStatusExtension on ReservationStatus {
  String get firestoreValue {
    switch (this) {
      case ReservationStatus.upcoming:
        return 'upcoming';
      case ReservationStatus.seated:
        return 'seated';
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
      case 'cancelled':
        return ReservationStatus.cancelled;
      case 'no_show':
        return ReservationStatus.noShow;
      default:
        return ReservationStatus.upcoming;
    }
  }

  bool get isActive => this == ReservationStatus.upcoming;
}

/// Represents a table reservation made by staff on behalf of a customer
class TableReservation {
  final String id;
  final String tableId;
  final String tableName;
  final String customerName;
  final String? customerPhone;
  final int partySize;
  final DateTime dateTime;
  final String? notes;
  final ReservationStatus status;
  final String createdBy;
  final DateTime createdAt;

  const TableReservation({
    required this.id,
    required this.tableId,
    required this.tableName,
    required this.customerName,
    this.customerPhone,
    required this.partySize,
    required this.dateTime,
    this.notes,
    required this.status,
    required this.createdBy,
    required this.createdAt,
  });

  bool get isUpcoming => status == ReservationStatus.upcoming;
  bool get isSeated => status == ReservationStatus.seated;
  bool get isCancelled => status == ReservationStatus.cancelled;
  bool get isNoShow => status == ReservationStatus.noShow;
  bool get isActive => status == ReservationStatus.upcoming;

  factory TableReservation.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    DateTime dateTime = DateTime.now();
    if (data['dateTime'] is Timestamp) {
      dateTime = (data['dateTime'] as Timestamp).toDate();
    }
    DateTime createdAt = DateTime.now();
    if (data['createdAt'] is Timestamp) {
      createdAt = (data['createdAt'] as Timestamp).toDate();
    }

    return TableReservation(
      id: doc.id,
      tableId: data['tableId']?.toString() ?? '',
      tableName: data['tableName']?.toString() ?? 'Table',
      customerName: data['customerName']?.toString() ?? 'Guest',
      customerPhone: data['customerPhone']?.toString(),
      partySize: (data['partySize'] as num?)?.toInt() ?? 1,
      dateTime: dateTime,
      notes: data['notes']?.toString(),
      status: ReservationStatusExtension.fromString(data['status']?.toString()),
      createdBy: data['createdBy']?.toString() ?? 'Staff',
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'tableId': tableId,
      'tableName': tableName,
      'customerName': customerName,
      if (customerPhone != null && customerPhone!.isNotEmpty)
        'customerPhone': customerPhone,
      'partySize': partySize,
      'dateTime': Timestamp.fromDate(dateTime),
      if (notes != null && notes!.isNotEmpty) 'notes': notes,
      'status': status.firestoreValue,
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
    };
  }

  TableReservation copyWith({ReservationStatus? status}) {
    return TableReservation(
      id: id,
      tableId: tableId,
      tableName: tableName,
      customerName: customerName,
      customerPhone: customerPhone,
      partySize: partySize,
      dateTime: dateTime,
      notes: notes,
      status: status ?? this.status,
      createdBy: createdBy,
      createdAt: createdAt,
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
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final resDate = DateTime(dateTime.year, dateTime.month, dateTime.day);
    if (resDate == today) return 'Today';
    if (resDate == today.add(const Duration(days: 1))) return 'Tomorrow';
    const months = [
      '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${months[dateTime.month]} ${dateTime.day}';
  }
}

/// Time slot options for reservations (11 AM – 11 PM, 30-min intervals)
class ReservationTimeSlots {
  static List<DateTime> getSlotsForDate(DateTime date) {
    final slots = <DateTime>[];
    final base = DateTime(date.year, date.month, date.day, 11, 0); // 11:00 AM
    for (int i = 0; i < 25; i++) { // 11:00 AM to 11:00 PM = 24 half-hours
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
