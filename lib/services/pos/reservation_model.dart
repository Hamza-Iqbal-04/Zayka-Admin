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

class TableSeatingAvailability {
  final bool isAvailable;
  final String status;
  final String tableName;
  final String? reason;
  final String? occupantDetails;

  const TableSeatingAvailability({
    required this.isAvailable,
    required this.status,
    required this.tableName,
    this.reason,
    this.occupantDetails,
  });

  bool get isOccupied => status == 'occupied';
  bool get isDirty => status == 'dirty';
  bool get isReservedOther => status == 'reserved_other';
}

/// Represents a table reservation made by staff on behalf of a customer
class TableReservation {
  final String id;
  final List<String> branchIds;
  final String tableId;
  final String tableName;
  final List<String> tableIds;
  final List<String> tableNames;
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
  final bool guestWaiting;
  final DateTime? guestArrivedAt;
  final bool completedOverride;
  final String? completionReason;
  final String? bookingId;
  final String? eventName;
  final String? bookingType;
  final DateTime? eventStartTime;
  final int setupBufferMinutes;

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
    this.guestWaiting = false,
    this.guestArrivedAt,
    this.completedOverride = false,
    this.completionReason,
    this.tableIds = const [],
    this.tableNames = const [],
    this.bookingId,
    this.eventName,
    this.bookingType,
    this.eventStartTime,
    this.setupBufferMinutes = 0,
  });

  List<String> get effectiveTableIds =>
      tableIds.isNotEmpty ? tableIds : (tableId.isNotEmpty ? [tableId] : const []);
  List<String> get effectiveTableNames =>
      tableNames.isNotEmpty ? tableNames : (tableName.isNotEmpty ? [tableName] : const []);

  bool get isUpcoming => status == ReservationStatus.upcoming;
  bool get isSeated => status == ReservationStatus.seated;
  bool get isCompleted => status == ReservationStatus.completed;
  bool get isCancelled => status == ReservationStatus.cancelled;
  bool get isNoShow => status == ReservationStatus.noShow;
  bool get isActive => status == ReservationStatus.upcoming;
  bool get isGuestWaiting => guestWaiting && isUpcoming;
  bool get isTerminal => status.isTerminal;
  bool get isMultiTable => effectiveTableIds.length > 1;
  String get tableDisplayLabel =>
      isMultiTable ? 'Tables ${effectiveTableNames.join(' + ')}' : tableName;

  /// Formats a raw table name/label without duplicating the "Table" prefix.
  static String formatTableHeading(String rawName) {
    final clean = rawName.trim();
    if (clean.isEmpty) return 'Table';
    if (clean.toLowerCase().startsWith('table')) return clean;
    return 'Table $clean';
  }

  DateTime get endTime => dateTime.add(Duration(minutes: durationMinutes));
  DateTime get displayStartTime =>
      TimeUtils.getRestaurantTime(eventStartTime ?? dateTime);
  String get setupStartDisplay => ReservationTimeSlots.formatSlot(
        TimeUtils.getRestaurantTime(dateTime),
      );
  int get startAtMs => dateTime.millisecondsSinceEpoch;
  int get endAtMs => endTime.millisecondsSinceEpoch;

  bool isOverstay({DateTime? now, int graceMinutes = 15}) {
    if (status != ReservationStatus.seated) return false;
    final current = now ?? TimeUtils.nowQatar();
    final effectiveStart = seatedAt ?? dateTime;
    return current.isAfter(
      effectiveStart.add(Duration(minutes: durationMinutes + graceMinutes)),
    );
  }

  int overstayMinutes({DateTime? now}) {
    if (status != ReservationStatus.seated) return 0;
    final current = now ?? TimeUtils.nowQatar();
    final effectiveStart = seatedAt ?? dateTime;
    final diff = current
        .difference(effectiveStart.add(Duration(minutes: durationMinutes)))
        .inMinutes;
    return diff > 0 ? diff : 0;
  }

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

    final tableId = data['tableId']?.toString() ?? '';
    final tableName = data['tableName']?.toString() ?? 'Table';
    final parsedTableIds = _readStringList(data['tableIds']);
    final parsedTableNames = _readStringList(data['tableNames']);

    return TableReservation(
      id: doc.id,
      branchIds: branchIds,
      tableId: tableId,
      tableName: tableName,
      tableIds: parsedTableIds.isNotEmpty
          ? parsedTableIds
          : (tableId.isNotEmpty ? [tableId] : const []),
      tableNames: parsedTableNames.isNotEmpty
          ? parsedTableNames
          : (tableName.isNotEmpty ? [tableName] : const []),
      customerName: data['customerName']?.toString() ?? 'Guest',
      customerPhone: data['customerPhone']?.toString(),
      partySize: (_readInt(data['partySize']) ?? 1).clamp(1, 500).toInt(),
      dateTime: dateTime,
      durationMinutes:
          (_readInt(data['durationMinutes']) ?? 90).clamp(15, 1440).toInt(),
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
      guestWaiting: data['guestWaiting'] == true,
      guestArrivedAt: _readDate(data['guestArrivedAt']),
      completedOverride: data['completedOverride'] == true,
      completionReason: data['completionReason']?.toString(),
      bookingId: data['bookingId']?.toString(),
      eventName: data['eventName']?.toString(),
      bookingType: data['bookingType']?.toString(),
      eventStartTime: _readDate(data['eventStartTime']),
      setupBufferMinutes: (_readInt(data['setupBufferMinutes']) ?? 0).clamp(0, 360),
    );
  }

  Map<String, dynamic> toMap({required String branchId}) {
    final effectiveTableIds = tableIds.isNotEmpty
        ? tableIds
        : (tableId.isNotEmpty ? [tableId] : <String>[]);
    final effectiveTableNames = tableNames.isNotEmpty
        ? tableNames
        : (tableName.isNotEmpty ? [tableName] : <String>[]);

    return {
      'branchIds': [branchId],
      'tableId': tableId,
      'tableName': tableName,
      'tableIds': effectiveTableIds,
      'tableNames': effectiveTableNames,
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
      if (guestWaiting) 'guestWaiting': true,
      if (guestArrivedAt != null)
        'guestArrivedAt': Timestamp.fromDate(guestArrivedAt!),
      if (completedOverride) 'completedOverride': true,
      if (completionReason != null && completionReason!.isNotEmpty)
        'completionReason': completionReason,
      if (bookingId != null && bookingId!.isNotEmpty) 'bookingId': bookingId,
      if (eventName != null && eventName!.isNotEmpty) 'eventName': eventName,
      if (bookingType != null && bookingType!.isNotEmpty)
        'bookingType': bookingType,
      if (eventStartTime != null)
        'eventStartTime': Timestamp.fromDate(eventStartTime!),
      if (setupBufferMinutes > 0) 'setupBufferMinutes': setupBufferMinutes,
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
    String? tableId,
    String? tableName,
    List<String>? tableIds,
    List<String>? tableNames,
    DateTime? updatedAt,
    DateTime? statusChangedAt,
    String? statusChangedBy,
    DateTime? seatedAt,
    DateTime? completedAt,
    String? completedBy,
    DateTime? cancelledAt,
    DateTime? noShowAt,
    bool? guestWaiting,
    DateTime? guestArrivedAt,
    bool? completedOverride,
    String? completionReason,
  }) {
    return TableReservation(
      id: id,
      branchIds: branchIds,
      tableId: tableId ?? this.tableId,
      tableName: tableName ?? this.tableName,
      tableIds: tableIds ?? this.tableIds,
      tableNames: tableNames ?? this.tableNames,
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
      guestWaiting: guestWaiting ?? this.guestWaiting,
      guestArrivedAt: guestArrivedAt ?? this.guestArrivedAt,
      completedOverride: completedOverride ?? this.completedOverride,
      completionReason: completionReason ?? this.completionReason,
      bookingId: bookingId,
      eventName: eventName,
      bookingType: bookingType,
      eventStartTime: eventStartTime,
      setupBufferMinutes: setupBufferMinutes,
    );
  }

  /// Display-friendly time string (e.g. "7:30 PM")
  String get timeDisplay {
    final local = displayStartTime;
    final hour = local.hour;
    final minute = local.minute.toString().padLeft(2, '0');
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour == 0
        ? 12
        : hour > 12
            ? hour - 12
            : hour;
    return '$displayHour:$minute $period';
  }

  /// Display-friendly window string (e.g. "7:30 PM – 10:30 PM")
  String get windowDisplay {
    final startStr = timeDisplay;
    final endLocal = TimeUtils.getRestaurantTime(endTime);
    final hour = endLocal.hour;
    final minute = endLocal.minute.toString().padLeft(2, '0');
    final period = hour < 12 ? 'AM' : 'PM';
    final displayHour = hour == 0
        ? 12
        : hour > 12
            ? hour - 12
            : hour;
    return '$startStr – $displayHour:$minute $period';
  }

  /// Display-friendly date string (e.g. "Today, Apr 19" or "Apr 20")
  String get dateDisplay {
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    final local = displayStartTime;
    final resDate = DateTime(local.year, local.month, local.day);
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
    return '${months[local.month]} ${local.day}';
  }

  static int? _readInt(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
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
    for (int i = 0; i < 25; i++) {
      // 11:00 AM to 11:00 PM = 24 half-hours in configured restaurant timezone
      final totalMinutes = 11 * 60 + i * 30;
      slots.add(TimeUtils.restaurantDateTime(
        date.year,
        date.month,
        date.day,
        totalMinutes ~/ 60,
        totalMinutes % 60,
      ));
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

/// CRM Customer Reservation Profile with No-Show Risk & VIP Scoring
class CustomerReservationProfile {
  final String phone;
  final int totalBookings;
  final int completedCount;
  final int noShowCount;
  final int cancelledCount;
  final DateTime? lastBookingDate;
  final double noShowRate;
  final bool isVip;
  final bool isHighRiskNoShow;

  const CustomerReservationProfile({
    required this.phone,
    required this.totalBookings,
    required this.completedCount,
    required this.noShowCount,
    required this.cancelledCount,
    this.lastBookingDate,
    required this.noShowRate,
    required this.isVip,
    required this.isHighRiskNoShow,
  });

  factory CustomerReservationProfile.empty(String phone) {
    return CustomerReservationProfile(
      phone: phone,
      totalBookings: 0,
      completedCount: 0,
      noShowCount: 0,
      cancelledCount: 0,
      noShowRate: 0.0,
      isVip: false,
      isHighRiskNoShow: false,
    );
  }
}

/// Kitchen Cover Pacing Throttle Status
class KitchenCoverPacingStatus {
  final DateTime slot;
  final int bookedCovers;
  final int maxCoversAllowed;
  final bool isThrottled;
  final int remainingCapacity;
  final String message;

  const KitchenCoverPacingStatus({
    required this.slot,
    required this.bookedCovers,
    required this.maxCoversAllowed,
    required this.isThrottled,
    required this.remainingCapacity,
    required this.message,
  });
}

/// Risk level for table turns and potential overstays
enum TableTurnRiskLevel { safe, warning, criticalOverstay }

/// Real-time assessment of a table's turn progress and camper risk
class TableTurnRiskAssessment {
  final String tableId;
  final String tableName;
  final TableTurnRiskLevel level;
  final int minutesOccupied;
  final int standardTurnMinutes;
  final int? minutesUntilNextReservation;
  final TableReservation? upcomingReservation;
  final String message;

  const TableTurnRiskAssessment({
    required this.tableId,
    required this.tableName,
    required this.level,
    required this.minutesOccupied,
    required this.standardTurnMinutes,
    this.minutesUntilNextReservation,
    this.upcomingReservation,
    required this.message,
  });

  bool get isAtRisk => level != TableTurnRiskLevel.safe;
  bool get isCritical => level == TableTurnRiskLevel.criticalOverstay;
}

/// A proposed or executed reservation reassignment during table evacuation
class TableReservationReassignment {
  final TableReservation reservation;
  final String suggestedTableId;
  final String suggestedTableName;
  final bool isSuccess;
  final String? error;

  const TableReservationReassignment({
    required this.reservation,
    required this.suggestedTableId,
    required this.suggestedTableName,
    this.isSuccess = true,
    this.error,
  });
}

/// Results of an emergency table evacuation / out-of-order reassignment
class TableEvacuationPlan {
  final String sourceTableId;
  final String sourceTableName;
  final List<TableReservationReassignment> reassignments;
  final List<TableReservation> unresolvableReservations;
  final String summary;

  const TableEvacuationPlan({
    required this.sourceTableId,
    required this.sourceTableName,
    required this.reassignments,
    required this.unresolvableReservations,
    required this.summary,
  });

  bool get hasUnresolvable => unresolvableReservations.isNotEmpty;
}

