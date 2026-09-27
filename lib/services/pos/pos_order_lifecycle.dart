import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';

class PosOrderLifecycle {
  static const String stageCompleted = 'completed';
  static const String stageCancelled = 'cancelled';
  static const String paymentPaid = 'paid';
  static const String paymentUnpaid = 'unpaid';
  static const String paymentRefunded = 'refunded';
  static const String kitchenDecisionPending = 'pending';
  static const String kitchenDecisionAccepted = 'accepted';
  static const String kitchenDecisionAutoAccepted = 'auto_accepted';
  static const String kitchenDecisionRejected = 'rejected';

  static String orderTypeFromData(Map<String, dynamic> data) {
    return AppConstants.normalizeOrderType(
      data['Order_type']?.toString() ??
          data['orderType']?.toString() ??
          data['type']?.toString(),
    );
  }

  static String normalizeOrderStage(String? raw) {
    final normalized = AppConstants.normalizeStatus(raw).toLowerCase();
    switch (normalized) {
      case AppConstants.statusPending:
      case AppConstants.statusPreparing:
      case AppConstants.statusPrepared:
      case AppConstants.statusServed:
        return normalized;
      case 'needs_rider_assignment':
        return AppConstants.statusNeedsAssignment;
      case 'rider_assigned':
        return AppConstants.statusRiderAssigned;
      case 'pickedup':
      case AppConstants.statusPickedUp:
      case AppConstants.statusPaid:
      case AppConstants.statusCollected:
      case AppConstants.statusDelivered:
      case 'completed':
        return stageCompleted;
      case AppConstants.statusCancelled:
      case AppConstants.statusRefunded:
        return stageCancelled;
      default:
        return AppConstants.statusPending;
    }
  }

  static String stageFromData(Map<String, dynamic> data) {
    final rawStatus = data['status']?.toString().trim().toLowerCase() ?? '';
    final normalizedStatus =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();

    // Some legacy/direct paths can leave orderStatus stale as "pending" while
    // the canonical status is already terminal. Terminal cancellation must win
    // or cancelled QR/POS orders continue to occupy tables.
    if (rawStatus == 'cancelled' ||
        rawStatus == 'canceled' ||
        rawStatus == 'void' ||
        rawStatus == 'voided' ||
        rawStatus == 'rejected' ||
        rawStatus == 'forcecleared' ||
        normalizedStatus == AppConstants.statusCancelled ||
        normalizedStatus == AppConstants.statusRefunded) {
      return stageCancelled;
    }

    final rawItems = data['items'] ?? data['orderItems'];
    if (rawItems is Iterable && rawItems.isNotEmpty) {
      final itemsList = rawItems.whereType<Map>().toList();
      if (itemsList.isNotEmpty && itemsList.every(isItemCancelled)) {
        return stageCancelled;
      }
    }
    final rawOrderStage = data['orderStatus']?.toString();
    final hasActiveKitchenStage = rawOrderStage == AppConstants.statusPending ||
                                  rawOrderStage == AppConstants.statusPreparing ||
                                  rawOrderStage == AppConstants.statusPrepared;

    // Active delivery transit stages: food is physically in transit and must
    // not be prematurely closed by a financial 'paid' write. Without this
    // guard, an in-transit delivery order with status='paid' would return
    // stageCompleted, erasing it from the KDS and blocking rider delivery updates.
    final hasActiveDeliveryTransitStage =
        rawOrderStage == AppConstants.statusRiderAssigned ||
        rawOrderStage == AppConstants.statusPickedUp ||
        rawOrderStage == AppConstants.statusNeedsAssignment;

    // If the food has physically left the restaurant, forcefully return completed stage.
    // This fixes KDS issues where a rider marks an order pickedUp or delivered, but 
    // the orderStatus is still stuck on 'preparing', causing it to never leave the screen.
    if (normalizedStatus == AppConstants.statusPickedUp ||
        normalizedStatus == AppConstants.statusDelivered ||
        normalizedStatus == AppConstants.statusCollected) {
      return stageCompleted;
    }

    if (rawStatus == 'completed' ||
        rawStatus == 'closed' ||
        normalizedStatus == AppConstants.statusPaid) {
      
      // KDS Safeguard: If the kitchen is still actively preparing the order, OR the
      // food is in transit to the customer (rider_assigned/pickedUp), do NOT forcefully
      // override the stage to completed. This keeps KDS tickets visible and allows the
      // rider app to progress the order through to delivered.
      if (hasActiveKitchenStage || hasActiveDeliveryTransitStage) {
        return normalizeOrderStage(rawOrderStage);
      }
      return stageCompleted;
    }

    if (rawOrderStage != null && rawOrderStage.isNotEmpty) {
      return normalizeOrderStage(rawOrderStage);
    }
    return normalizeOrderStage(data['status']?.toString());
  }

  static String paymentStatusFromData(Map<String, dynamic> data) {
    // Financial Invariant: If an order has a non-zero paid amount and the total exceeds
    // the paid amount by more than 1 cent (e.g. after adding an add-on round or partial payment),
    // the order has an unpaid outstanding balance and CANNOT be considered fully paid.
    final total = totalAmountFromData(data);
    final paid = paidAmountFromData(data);
    if (paid > 0 && total > paid + 0.01) {
      return paymentUnpaid;
    }

    final explicit = data['paymentStatus']?.toString().toLowerCase();
    if (explicit == paymentPaid ||
        explicit == paymentUnpaid ||
        explicit == paymentRefunded) {
      return explicit!;
    }

    if (data['isPaid'] == true) {
      return paymentPaid;
    }

    final normalizedStatus = AppConstants.normalizeStatus(
      data['status']?.toString(),
    );
    if (normalizedStatus == AppConstants.statusPaid ||
        normalizedStatus == AppConstants.statusCollected) {
      return paymentPaid;
    }
    if (normalizedStatus == AppConstants.statusRefunded) {
      return paymentRefunded;
    }
    return paymentUnpaid;
  }

  static bool isPaymentCaptured(Map<String, dynamic> data) {
    return paymentStatusFromData(data) == paymentPaid;
  }

  static bool isCompleted(Map<String, dynamic> data) {
    return stageFromData(data) == stageCompleted;
  }

  static bool isCancelled(Map<String, dynamic> data) {
    return stageFromData(data) == stageCancelled;
  }

  static bool isItemCancelled(dynamic rawItem) {
    if (rawItem is! Map) return false;
    final item = Map<String, dynamic>.from(rawItem);
    if (item['isCancelled'] == true || item['isVoided'] == true) return true;
    final status =
        (item['status'] ?? item['itemStatus'])?.toString().trim().toLowerCase();
    if (status == 'cancelled' ||
        status == 'canceled' ||
        status == 'void' ||
        status == 'voided' ||
        status == 'rejected') {
      return true;
    }
    if (item['cancelledAt'] != null) return true;
    return false;
  }

  static double outstandingAmount(Map<String, dynamic> data) {
    if (isPaymentCaptured(data)) return 0.0;
    
    // Explicit override if display status is paid but paymentStatus hasn't synced
    final stage = stageFromData(data);
    if (stage == AppConstants.statusPaid || stage == AppConstants.statusCollected) return 0.0;

    final explicitBalance = _firstPositive([
      data['balanceDue'],
      data['remainingBalance'],
      data['outstandingAmount'],
      data['amountDue'],
    ]);
    if (explicitBalance > 0) return explicitBalance;

    final total = totalAmountFromData(data);
    final paid = paidAmountFromData(data);
    final due = total - paid;
    return due > 0 ? _roundMoney(due) : 0.0;
  }

  static double totalAmountFromData(Map<String, dynamic> data) {
    return _firstPositive([
      data['totalAmount'],
      data['grandTotal'],
      data['netTotal'],
      data['amount'],
      data['total'],
    ]);
  }

  static double paidAmountFromData(Map<String, dynamic> data) {
    final explicit = _firstPositive([
      data['paidAmount'],
      data['amountPaid'],
      data['collectedAmount'],
      data['receivedAmount'],
    ]);
    if (explicit > 0) return explicit;

    final history = data['paymentHistory'];
    if (history is Iterable) {
      return _roundMoney(
        history.fold<double>(0, (runningTotal, payment) {
          if (payment is! Map) return runningTotal;
          return runningTotal + _money(payment['amount']);
        }),
      );
    }
    return 0;
  }

  static List<String> branchIdsFromData(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    if (raw is Iterable) {
      return raw
          .map((value) => value.toString().trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList(growable: false)
        ..sort();
    }
    final legacy = data['branchId']?.toString().trim() ?? '';
    return legacy.isEmpty ? const <String>[] : <String>[legacy];
  }

  static bool shouldFinalizeOnPayment(Map<String, dynamic> data) {
    final rawStatus = data['status']?.toString().trim().toLowerCase() ?? '';
    final normalizedStatus =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    final orderType = orderTypeFromData(data);

    if (orderType == AppConstants.orderTypeDelivery) {
      // For delivery orders:
      // Mid-flight payment at pending/preparing/prepared/rider_assigned/pickedUp
      // must NEVER finalize/close the order! Only when the food has physically
      // been delivered at the doorstep (status == delivered) does payment finalize the delivery.
      return normalizedStatus == AppConstants.statusDelivered ||
          rawStatus == AppConstants.statusDelivered;
    }

    final stage = stageFromData(data);

    if (stage == stageCompleted || stage == stageCancelled) {
      return false;
    }

    switch (orderType) {
      case AppConstants.orderTypeDineIn:
        // Dine-in payment and kitchen/table lifecycle are separate. A paid
        // ticket still occupies the table until KDS serves it; then the table
        // becomes dirty and staff can mark it clean.
        return stage == AppConstants.statusServed;
      case AppConstants.orderTypeTakeaway:
      case AppConstants.orderTypePickup:
      case AppConstants.orderTypeWalkIn:
      case AppConstants.orderTypeAppointment:
      case AppConstants.orderTypeJobCard:
      case AppConstants.orderTypeHomeVisit:
      case AppConstants.orderTypePrescription:
        return stage == AppConstants.statusPrepared;
      default:
        return false;
    }
  }

  /// Returns true if the order is a delivery order that has been paid upfront or mid-flight.
  static bool isDeliveryPrepaid(Map<String, dynamic> data) {
    if (!AppConstants.isDeliveryOrder(orderTypeFromData(data))) return false;
    return isPaymentCaptured(data);
  }

  /// Returns true if the order is a delivery order that requires Cash on Delivery collection at doorstep.
  static bool isDeliveryCashOnDelivery(Map<String, dynamic> data) {
    if (!AppConstants.isDeliveryOrder(orderTypeFromData(data))) return false;
    return !isPaymentCaptured(data);
  }

  static bool shouldAutoCompleteOnKitchenUpdate(
    Map<String, dynamic> data,
    String newStatus,
  ) {
    final stage = normalizeOrderStage(newStatus);
    return isPaymentCaptured(data) &&
        orderTypeFromData(data) == AppConstants.orderTypeDineIn &&
        stage == AppConstants.statusServed;
  }

  static bool isActiveDineInTableOccupant(
    Map<String, dynamic> data, {
    String? tableId,
    String? tableName,
  }) {
    if (!AppConstants.isDineInOrder(
      orderTypeFromData(data),
    )) {
      return false;
    }
    if (data['forceCleared'] == true || data['tableForceCleared'] == true) {
      return false;
    }
    if (!_matchesTableReference(data, tableId: tableId, tableName: tableName)) {
      return false;
    }
    final stage = stageFromData(data);
    final isPaid = isPaymentCaptured(data);
    if (isCancelled(data)) return false;
    if (stage == stageCompleted) {
      final explicitFlag = data['_hadExplicitOrderStatus'];
      final hasExplicitOrderStage = explicitFlag is bool
          ? explicitFlag
          : (data['orderStatus']?.toString().trim() ?? '').isNotEmpty;
      return isPaid &&
          !hasExplicitOrderStage &&
          !_hasServedOrClosedMarker(data);
    }
    if (stage == AppConstants.statusServed) return !isPaid;
    if (stage == AppConstants.statusPending ||
        stage == AppConstants.statusPreparing ||
        stage == AppConstants.statusPrepared) {
      return true;
    }

    final normalizedStatus =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    return normalizedStatus.isNotEmpty &&
        !AppConstants.isTerminalStatus(normalizedStatus);
  }

  static bool _hasServedOrClosedMarker(Map<String, dynamic> data) {
    for (final key in const [
      'servedAt',
      'completedAt',
      'collectedAt',
      'deliveredAt',
      'closedAt',
    ]) {
      final value = data[key];
      if (value is Timestamp || value is DateTime || value is num) return true;
      if (value is String && value.trim().isNotEmpty) return true;
    }
    return false;
  }

  static bool _matchesTableReference(
    Map<String, dynamic> data, {
    String? tableId,
    String? tableName,
  }) {
    final candidates = <String>[
      data['tableId']?.toString() ?? '',
      data['tableName']?.toString() ?? '',
      data['tableNumber']?.toString() ?? '',
    ].where((value) => value.trim().isNotEmpty).toList();

    if ((tableId == null || tableId.trim().isEmpty) &&
        (tableName == null || tableName.trim().isEmpty)) {
      return true;
    }

    for (final candidate in candidates) {
      if (_stringEqualsLoose(candidate, tableId) ||
          _stringEqualsLoose(candidate, tableName)) {
        return true;
      }
    }
    return false;
  }

  static bool _stringEqualsLoose(String? a, String? b) {
    final left = a?.trim().toLowerCase();
    final right = b?.trim().toLowerCase();
    return left != null &&
        right != null &&
        left.isNotEmpty &&
        right.isNotEmpty &&
        left == right;
  }

  static String terminalStatusForOrderType(String orderType) {
    switch (AppConstants.normalizeOrderType(orderType)) {
      case AppConstants.orderTypePickup:
        return AppConstants.statusCollected;
      case AppConstants.orderTypeDelivery:
        return AppConstants.statusDelivered;
      case AppConstants.orderTypeDineIn:
      case AppConstants.orderTypeTakeaway:
      case AppConstants.orderTypeWalkIn:
      case AppConstants.orderTypeAppointment:
      case AppConstants.orderTypeJobCard:
      case AppConstants.orderTypeHomeVisit:
      case AppConstants.orderTypePrescription:
      default:
        return AppConstants.statusPaid;
    }
  }

  static bool isPosOrder(Map<String, dynamic> data) {
    final source = data['source']?.toString().toLowerCase();
    final orderSource = data['orderSource']?.toString().toLowerCase();
    return source == 'pos' ||
        source == 'qr_table' ||
        orderSource == 'qr_table' ||
        data['qrSessionId'] != null ||
        data['posOrder'] == true;
  }

  static bool requiresChefDecision(Map<String, dynamic> data) {
    final isAggregator = data['isAggregatorOrder'] == true ||
        data['isAggregator'] == true ||
        data['aggregatorName'] != null;
    return (isPosOrder(data) || isAggregator) &&
        stageFromData(data) == AppConstants.statusPending;
  }

  static DateTime? kitchenResponseDeadlineFromData(Map<String, dynamic> data) {
    final raw = data['autoAcceptDeadline'] ?? data['kitchenResponseDeadline'];
    if (raw != null) {
      if (raw is Timestamp) return raw.toDate();
      if (raw is DateTime) return raw;
      if (raw is String) return DateTime.tryParse(raw);

      try {
        final converted = (raw as dynamic).toDate();
        if (converted is DateTime) return converted;
      } catch (_) {
        // Ignore incompatible legacy values.
      }
    }

    // Fallback: If order is pending, compute 20-second deadline from creation timestamp
    final stage = stageFromData(data);
    if (stage == AppConstants.statusPending) {
      final rawTime = data['timestamp'] ?? data['createdAt'];
      DateTime? createdTime;
      if (rawTime is Timestamp) {
        createdTime = rawTime.toDate();
      } else if (rawTime is DateTime) {
        createdTime = rawTime;
      } else if (rawTime is String) {
        createdTime = DateTime.tryParse(rawTime);
      }

      if (createdTime != null) {
        return createdTime.add(const Duration(seconds: 20));
      }
    }
    return null;
  }

  static Duration? kitchenResponseTimeRemaining(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final deadline = kitchenResponseDeadlineFromData(data);
    if (deadline == null) return null;
    final current = now ?? DateTime.now();
    final remaining = deadline.toUtc().difference(current.toUtc());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  static int? kitchenResponseSecondsRemaining(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final remaining = kitchenResponseTimeRemaining(data, now: now);
    if (remaining == null) return null;
    final wholeSeconds = remaining.inSeconds;
    if (remaining.inMilliseconds > 0 && wholeSeconds == 0) {
      return 1;
    }
    return wholeSeconds;
  }

  /// Resolves the scheduled fulfillment or event time from the order data, if present.
  static DateTime? scheduledTimeFromData(Map<String, dynamic> data) {
    const directFields = [
      'scheduledFor',
      'scheduledTime',
      'scheduledAt',
      'eventDate',
      'eventTimestamp',
      'scheduledPickupTime',
      'scheduledDeliveryTime',
      'bookingDate',
      'reservationDate',
    ];

    for (final field in directFields) {
      final val = data[field];
      final dt = _parseDateTime(val);
      if (dt != null) {
        final timeStr = data['eventTime']?.toString() ??
            data['scheduledTimeString']?.toString() ??
            data['bookingTime']?.toString();
        if (timeStr != null && timeStr.trim().isNotEmpty) {
          final combined = _combineDateAndTime(dt, timeStr);
          if (combined != null) return combined;
        }
        return dt;
      }
    }

    for (final field in ['deliveryTime', 'pickupTime']) {
      final val = data[field];
      final dt = _parseDateTime(val);
      if (dt != null) return dt;
    }

    return null;
  }

  static DateTime? _combineDateAndTime(DateTime date, String timeStr) {
    try {
      final clean = timeStr.trim().toLowerCase();
      final isPm = clean.contains('pm');
      final isAm = clean.contains('am');
      final numbersPart = clean.replaceAll(RegExp(r'[a-z]'), '').trim();
      final parts = numbersPart.split(':');
      if (parts.isEmpty) return date;
      var hours = int.tryParse(parts[0].trim()) ?? 0;
      final minutes = parts.length > 1 ? (int.tryParse(parts[1].trim()) ?? 0) : 0;
      if (isPm && hours < 12) hours += 12;
      if (isAm && hours == 12) hours = 0;
      return DateTime(date.year, date.month, date.day, hours, minutes);
    } catch (_) {
      return date;
    }
  }

  /// Checks whether an order is due for kitchen preparation based on its scheduled
  /// time and a preparation lead-time window.
  /// Instant/immediate orders have no scheduled time and are always due (`true`).
  /// Future scheduled/bulk orders are due only when `now >= scheduledTime - prepWindow`.
  static bool isDueForKitchen(
    Map<String, dynamic> data, {
    DateTime? now,
    Duration prepWindow = const Duration(minutes: 60),
  }) {
    final scheduled = scheduledTimeFromData(data);
    if (scheduled == null) return true;

    final current = now ?? DateTime.now();
    final threshold = scheduled.subtract(prepWindow);
    return !current.isBefore(threshold);
  }

  static bool shouldAutoAcceptPending(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    if (!isDueForKitchen(data, now: now)) {
      return false;
    }
    final remaining = kitchenResponseTimeRemaining(data, now: now);
    return requiresChefDecision(data) &&
        remaining != null &&
        remaining == Duration.zero;
  }

  static bool isKitchenRejected(Map<String, dynamic>? data) {
    if (data == null) return false;
    final decision = data['kitchenDecisionStatus']?.toString().toLowerCase();
    return decision == kitchenDecisionRejected ||
        data['cancelledFromKitchen'] == true;
  }

  static double _firstPositive(Iterable<dynamic> values) {
    for (final value in values) {
      final parsed = _money(value);
      if (parsed > 0) return parsed;
    }
    return 0;
  }

  static double _money(dynamic value) {
    if (value is num) return value.toDouble();
    final text = value?.toString().replaceAll(',', '').trim() ?? '';
    final parsed = double.tryParse(text);
    if (parsed == null || !parsed.isFinite || parsed < 0) return 0;
    return parsed;
  }

  static double _roundMoney(double value) {
    if (!value.isFinite) return 0;
    return (value * 100).roundToDouble() / 100;
  }

  // ── Stale Order Detection ─────────────────────────────────────────────────
  //
  // "Stale" means an order is active but has not had any meaningful kitchen or
  // payment activity for a configurable period.  We use the MOST RECENT of
  // all known activity timestamps so that:
  //   • An order accepted 10 min after creation but stuck in preparing for 5 h
  //     is correctly considered stale from the last *activity*, not creation.
  //   • An order missing one or more timestamp fields doesn't escape detection.
  //   • If ALL timestamps are missing (offline-created, never touched) we fall
  //     back to treating it as stale — the safest recovery posture.

  /// Sentinel returned by [staleElapsedMinutes] when no activity timestamp
  /// can be parsed from the order data.  The UI should display "Unknown age"
  /// instead of showing "0m ago" which would be misleading.
  static const int staleMissingTimestampMinutes = 9999;

  /// Returns the most recent non-null DateTime from the known activity fields.
  /// Never throws; returns null only when absolutely no timestamp can be parsed.
  static DateTime? lastActivityAt(Map<String, dynamic> data) {
    const fields = <String>[
      'lastUpdated',
      'updatedAt',
      'lastUpdatedAt',
      'acceptedAt',
      'servedAt',
      'paidAt',
      'paymentFinalizedAt',
      'cancelledAt',
      'timestamp',
      'createdAt',
    ];

    DateTime? latest;
    for (final field in fields) {
      final raw = data[field];
      final dt = _parseDateTime(raw);
      if (dt == null) continue;
      if (latest == null || dt.isAfter(latest)) {
        latest = dt;
      }
    }
    return latest;
  }

  /// Returns true when an *active* order has had no meaningful activity for
  /// longer than [threshold] (default 4 hours).
  ///
  /// Excludes:
  ///  • Terminal orders (completed / cancelled) — they are not "active".
  ///  • Paid orders — Force-cancelling a paid order creates a broken state.
  ///  • Orders with no timestamp at all — treated as stale for safety.
  static bool isStaleOrder(
    Map<String, dynamic> data, {
    DateTime? now,
    Duration threshold = const Duration(hours: 4),
  }) {
    final stage = stageFromData(data);
    if (stage == stageCancelled) return false;

    final orderType = orderTypeFromData(data);
    if (orderType == AppConstants.orderTypeDineIn) {
      if (!isActiveDineInTableOccupant(data)) {
        return false;
      }
    } else {
      if (stage == stageCompleted) return false;
    }

    final lastActivity = lastActivityAt(data);
    // No timestamps at all → treat as stale so the table can be cleaned.
    if (lastActivity == null) return true;
    final reference = now ?? DateTime.now().toUtc();
    return reference.difference(lastActivity) >= threshold;
  }

  /// Returns true for critically stale orders (≥ 24 h of inactivity).
  /// Only non-paid, non-terminal orders qualify.
  static bool isCriticallyStaleOrder(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    return isStaleOrder(
      data,
      now: now,
      threshold: const Duration(hours: 24),
    );
  }

  /// Minutes elapsed since the most recent activity on this order.
  /// Returns [staleMissingTimestampMinutes] (9999) when no timestamp can be
  /// resolved — callers should display "Unknown age" for this sentinel value
  /// rather than "0m ago", which would be misleading for orders that may
  /// have been stuck for days without any timestamp fields.
  static int staleElapsedMinutes(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final lastActivity = lastActivityAt(data);
    // No timestamps at all: return sentinel so the UI shows "Unknown age".
    if (lastActivity == null) return staleMissingTimestampMinutes;
    final reference = now ?? DateTime.now().toUtc();
    final diff = reference.difference(lastActivity);
    return diff.isNegative ? 0 : diff.inMinutes;
  }

  static DateTime? _parseDateTime(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is Timestamp) return raw.toDate();
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
    }
    if (raw is String) {
      return DateTime.tryParse(raw);
    }
    // Firestore Timestamp-like JS object on web
    try {
      final converted = (raw as dynamic).toDate();
      if (converted is DateTime) return converted;
    } catch (_) {}
    return null;
  }

  static Map<String, String>? kdsPrimaryAction(
    Map<String, dynamic> data, {
    bool isRecall = false,
  }) {
    final stage = stageFromData(data);
    final orderType = orderTypeFromData(data);
    final isPaid = isPaymentCaptured(data);
    final paymentMethod = data['paymentMethod']?.toString();

    if (isRecall) {
      return {
        'label': 'RECALL TO KITCHEN',
        'nextStatus': AppConstants.statusPreparing,
        'state': 'warning',
      };
    }

    if (stage == stageCancelled) {
      return {
        'label': 'DISMISS CANCELLED',
        'nextStatus': 'dismiss_cancelled',
        'state': 'danger',
      };
    }

    if (stage == AppConstants.statusPending) {
      return {
        'label': 'ACCEPT ORDER',
        'nextStatus': AppConstants.statusPreparing,
        'state': 'success',
      };
    }

    if (stage == AppConstants.statusPreparing ||
        (orderType == AppConstants.orderTypeDelivery &&
            (stage == AppConstants.statusRiderAssigned ||
             stage == AppConstants.statusNeedsAssignment))) {
      return {
        'label': 'MARK READY',
        'nextStatus': AppConstants.statusPrepared,
        'state': 'primary',
      };
    }

    if (stage != AppConstants.statusPrepared) {
      return null;
    }

    switch (orderType) {
      case AppConstants.orderTypeDineIn:
        return {
          'label': 'MARK SERVED',
          'nextStatus': AppConstants.statusServed,
          'state': 'success',
        };
      case AppConstants.orderTypeDelivery:
        final riderId = (data['riderId'] ??
                data['assignedRiderId'] ??
                data['driverId'] ??
                '')
            .toString()
            .trim();
        final deliveryRiderMode = (data['deliveryRiderMode'] ??
                data['aggregatorRiderMode'] ??
                data['riderMode'] ??
                data['fulfillmentMode'] ??
                '')
            .toString()
            .trim()
            .toLowerCase();
        final usesAggregatorRider = data['usingAggregatorRider'] == true ||
            deliveryRiderMode == 'aggregator' ||
            deliveryRiderMode == '3pl' ||
            (data['isAggregatorOrder'] == true &&
                data['deliveryByAggregator'] != false);
        if (riderId.isEmpty && !usesAggregatorRider) {
          return {
            'label': 'AWAITING RIDER',
            'nextStatus': '',
            'state': 'disabled',
          };
        }
        return {
          'label': usesAggregatorRider
              ? 'HAND TO AGGREGATOR RIDER'
              : 'HAND TO RIDER',
          'nextStatus': AppConstants.statusPickedUp,
          'state': 'success',
        };
      case AppConstants.orderTypeTakeaway:
      case AppConstants.orderTypeWalkIn:
      case AppConstants.orderTypeAppointment:
      case AppConstants.orderTypeJobCard:
      case AppConstants.orderTypeHomeVisit:
      case AppConstants.orderTypePrescription:
        final isPrepaid =
            isPaid || AppConstants.isPrepaidPayment(paymentMethod);
        if (!isPrepaid) {
          return {
            'label': 'AWAITING PAYMENT',
            'nextStatus': AppConstants.statusPaid,
            'state': 'disabled',
          };
        }
        return {
          'label': 'HAND OFF ORDER',
          'nextStatus': AppConstants.statusPaid,
          'state': 'success',
        };
      case AppConstants.orderTypePickup:
        final isPrepaid =
            isPaid || AppConstants.isPrepaidPayment(paymentMethod);
        if (!isPrepaid) {
          return {
            'label': 'AWAITING PAYMENT',
            'nextStatus': AppConstants.statusCollected,
            'state': 'disabled',
          };
        }
        return {
          'label': 'HAND OFF ORDER',
          'nextStatus': AppConstants.statusCollected,
          'state': 'success',
        };
      default:
        return null;
    }
  }
}
