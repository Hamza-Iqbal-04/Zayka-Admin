import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../aggregators/aggregator_service.dart';
import 'pos_money.dart';

class PosOrderLifecycle {
  static const String stageCompleted = 'completed';
  static const String stageCancelled = 'cancelled';
  static const String paymentPaid = 'paid';
  static const String paymentUnpaid = 'unpaid';
  static const String paymentRefunded = 'refunded';
  static const String paymentPartial = 'partial';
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
        return AppConstants.statusPickedUp;
      case AppConstants.statusPaid:
      case AppConstants.statusCollected:
      case AppConstants.statusDelivered:
      case 'completed':
      case 'closed':
      case 'settled':
        return stageCompleted;
      case AppConstants.statusCancelled:
      case 'canceled':
      case 'void':
      case 'voided':
      case 'rejected':
      case 'forcecleared':
      case 'force_cleared':
      case AppConstants.statusRefunded:
      case 'dismiss_cancelled':
      case 'acknowledge_cancelled':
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
        rawStatus == 'force_cleared' ||
        rawStatus == 'dismiss_cancelled' ||
        rawStatus == 'acknowledge_cancelled' ||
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
    final rawOrderStage = data['orderStatus']?.toString().trim().toLowerCase();
    final hasActiveKitchenStage = rawOrderStage == AppConstants.statusPending ||
                                  rawOrderStage == AppConstants.statusPreparing ||
                                  rawOrderStage == AppConstants.statusPrepared ||
                                  rawOrderStage == 'ready';

    // Active delivery transit stages: food is physically in transit and must
    // not be prematurely closed by a financial 'paid' write. Without this
    // guard, an in-transit delivery order with status='paid' would return
    // stageCompleted, erasing it from the KDS and blocking rider delivery updates.
    final hasActiveDeliveryTransitStage =
        rawOrderStage == AppConstants.statusRiderAssigned ||
        rawOrderStage == AppConstants.statusPickedUp ||
        rawOrderStage == AppConstants.statusPickedUpLegacy ||
        rawOrderStage == AppConstants.statusNeedsAssignment;

    final rawOrderType = orderTypeFromData(data);
    final isDeliveryOrder =
        rawOrderType == AppConstants.orderTypeDelivery ||
        AggregatorService.isKnownAggregatorSource(rawOrderType);

    // Delivery orders in transit (picked up by rider) remain active transit orders
    // until delivered to customer.
    if (isDeliveryOrder && normalizedStatus == AppConstants.statusPickedUp) {
      return AppConstants.statusPickedUp;
    }

    // Terminal completion: physically delivered to customer or collected at counter
    if (normalizedStatus == AppConstants.statusDelivered ||
        normalizedStatus == AppConstants.statusCollected ||
        (!isDeliveryOrder && normalizedStatus == AppConstants.statusPickedUp)) {
      return stageCompleted;
    }

    if (rawStatus == 'completed' ||
        rawStatus == 'closed' ||
        rawStatus == 'settled' ||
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

  static double get _epsilon =>
      PosMoney.globalDecimalPlaces == 3 ? 0.001 : 0.01;

  static String paymentStatusFromData(Map<String, dynamic> data) {
    final explicit = data['paymentStatus']?.toString().toLowerCase().trim();
    final normalizedStatus = AppConstants.normalizeStatus(
      data['status']?.toString(),
    ).toLowerCase();

    // H2: Refunded state must win BEFORE any partial-balance check so a
    // refunded order is never misclassified as partially paid.
    if (explicit == paymentRefunded ||
        normalizedStatus == AppConstants.statusRefunded) {
      return paymentRefunded;
    }

    // Financial Invariant: If an order has a non-zero paid amount and the total exceeds
    // the paid amount by more than one minor unit (e.g. after adding an add-on round
    // or partial payment), the order has an unpaid outstanding balance and is
    // considered partially paid.
    final total = totalAmountFromData(data);
    final paid = paidAmountFromData(data);
    if (paid > 0 && total > paid + _epsilon) {
      return paymentPartial;
    }

    if (explicit == paymentPaid ||
        explicit == paymentUnpaid ||
        explicit == paymentPartial) {
      return explicit!;
    }

    if (data['isPaid'] == true) {
      return paymentPaid;
    }

    if (normalizedStatus == AppConstants.statusPaid ||
        normalizedStatus == AppConstants.statusCollected) {
      return paymentPaid;
    }
    return paymentUnpaid;
  }

  static bool isPaymentCaptured(Map<String, dynamic> data) {
    return paymentStatusFromData(data) == paymentPaid;
  }

  static bool isPartiallyPaid(Map<String, dynamic> data) {
    return paymentStatusFromData(data) == paymentPartial;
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

    final total = PosMoney.fromDouble(totalAmountFromData(data));
    final paid = PosMoney.fromDouble(paidAmountFromData(data));
    final computedDue = (total - paid).clampZero();

    // Explicit override if display status is paid/collected and no partial
    // balance remains (never mask a genuine partial payment balance).
    final normalizedStatus = AppConstants.normalizeStatus(
      data['status']?.toString(),
    ).toLowerCase();
    final hasPartialPaidBalance =
        paid.isPositive && total.toDouble() > paid.toDouble() + _epsilon;
    if (!hasPartialPaidBalance &&
        (normalizedStatus == AppConstants.statusPaid ||
            normalizedStatus == AppConstants.statusCollected)) {
      return 0.0;
    }

    final explicitBalance = _firstPositive([
      data['balanceDue'],
      data['remainingBalance'],
      data['outstandingAmount'],
      data['amountDue'],
    ]);
    if (explicitBalance > 0) {
      final explicitMoney = PosMoney.fromDouble(explicitBalance);
      // Never under-collect below (total - paid) if a stored balanceDue went
      // stale or suffered rounding drift — otherwise the payment is mistakenly
      // classified as "partial" right after paying the full requested amount.
      if (computedDue.isPositive &&
          computedDue.toDouble() > explicitMoney.toDouble() + _epsilon) {
        return computedDue.toDouble();
      }
      // Also clamp overstated explicit balanceDue back to computedDue when
      // payments have already reduced the real balance.
      if (explicitMoney.toDouble() > computedDue.toDouble() + _epsilon) {
        return computedDue.isPositive ? computedDue.toDouble() : 0.0;
      }
      return explicitMoney.toDouble();
    }

    return computedDue.isPositive ? computedDue.toDouble() : 0.0;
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

  static bool _isExcludedPaymentStatus(dynamic rawStatus) {
    final pStatus = (rawStatus ?? '').toString().trim().toLowerCase();
    return pStatus == 'failed' ||
        pStatus == 'cancelled' ||
        pStatus == 'canceled' ||
        pStatus == 'void' ||
        pStatus == 'voided' ||
        pStatus == 'refunded';
  }

  static PosMoney _appliedMoneyFromEntry(Map entry) {
    final appliedRaw = entry['appliedAmount'];
    if (appliedRaw != null) {
      final applied = _money(appliedRaw);
      return PosMoney.fromDouble(applied);
    }
    final amount = _money(entry['amount']);
    final change = _money(entry['change']);
    final net = amount - change;
    return PosMoney.fromDouble(net > 0 ? net : 0.0);
  }

  static double paidAmountFromData(Map<String, dynamic> data) {
    // H9: When payments[] contains valid non-failed/non-refunded entries,
    // compute the authoritative net sum from payments[] instead of blindly
    // returning potentially stale explicit receivedAmount/paidAmount fields.
    final payments = data['payments'];
    if (payments is Iterable) {
      var sum = PosMoney.zero();
      var hasValidEntry = false;

      void visitPayment(dynamic raw) {
        if (raw is! Map) return;
        if (_isExcludedPaymentStatus(raw['status'])) return;
        final nestedSplits = raw['splits'];
        final nestedPayments = raw['payments'];
        if (nestedSplits is Iterable && nestedSplits.isNotEmpty) {
          for (final child in nestedSplits) {
            visitPayment(child);
          }
          return;
        }
        if (nestedPayments is Iterable && nestedPayments.isNotEmpty) {
          for (final child in nestedPayments) {
            visitPayment(child);
          }
          return;
        }
        final applied = _appliedMoneyFromEntry(raw);
        if (applied.isPositive) {
          hasValidEntry = true;
          sum += applied;
        }
      }

      for (final payment in payments) {
        visitPayment(payment);
      }
      if (hasValidEntry) return sum.toDouble();
    }

    final explicit = _firstPositive([
      data['paidAmount'],
      data['amountPaid'],
      data['collectedAmount'],
      data['receivedAmount'],
    ]);
    if (explicit > 0) return PosMoney.fromDouble(explicit).toDouble();

    final history = data['paymentHistory'];
    if (history is Iterable) {
      var sum = PosMoney.zero();
      for (final payment in history) {
        if (payment is Map) {
          if (_isExcludedPaymentStatus(payment['status'])) {
            continue;
          }
          sum += _appliedMoneyFromEntry(payment);
        }
      }
      return sum.toDouble();
    }
    return 0.0;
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

  /// Returns `true` when [data] represents a food-court / counter-service
  /// dine-in order that does not occupy a fixed table.
  ///
  /// Defaults conservatively to `false` (fixed `table_service`) when
  /// `dineInServiceMode` is omitted, ensuring zero behavior change for legacy
  /// dine-in orders. QR table orders always return `false`.
  static bool isCounterDineInOrder(Map<String, dynamic> data) {
    if (!AppConstants.isDineInOrder(orderTypeFromData(data))) return false;
    if (isQrOrder(data)) return false;
    final mode =
        data['dineInServiceMode']?.toString().trim().toLowerCase() ?? '';
    return mode == 'counter' || mode == 'counter_service';
  }

  /// Canonical trimmed buzzer / table-tent number (max 20 chars), or `null`.
  static String? pagerNumberFromData(Map<String, dynamic> data) {
    final raw = data['pagerNumber']?.toString().trim() ?? '';
    if (raw.isEmpty) return null;
    return raw.length > 20 ? raw.substring(0, 20) : raw;
  }

  static bool shouldFinalizeOnPayment(
    Map<String, dynamic> data, {
    bool isFullyPaid = true,
  }) {
    if (!isFullyPaid) return false;
    final rawStatus = data['status']?.toString().trim().toLowerCase() ?? '';
    final normalizedStatus =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    final orderType = orderTypeFromData(data);

    if (orderType == AppConstants.orderTypeDelivery ||
        AggregatorService.isKnownAggregatorSource(orderType)) {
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
        // Food-court / counter-service dine-in has no fixed table, so once the
        // tray is prepared or served, settling payment finalizes it just like takeaway.
        if (isCounterDineInOrder(data)) {
          return stage == AppConstants.statusPrepared ||
              stage == AppConstants.statusServed;
        }
        // Fixed-table dine-in payment and kitchen/table lifecycle are separate. A paid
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
        return stage == AppConstants.statusPrepared ||
            stage == AppConstants.statusServed;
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
    final normalized =
        AppConstants.normalizeStatus(newStatus).toLowerCase();
    final orderType = orderTypeFromData(data);
    final isPaid = isPaymentCaptured(data);

    // If payment has not been captured yet, the order cannot auto-complete!
    if (!isPaid) return false;

    // Delivery orders must NEVER auto-complete on kitchen bump!
    // Handing over food to the rider or expo does not mean the customer received it.
    // The rider must physically deliver it at the doorstep (status: delivered).
    if (AppConstants.isDeliveryOrder(orderType)) {
      return normalized == AppConstants.statusDelivered;
    }

    // Dine-In orders:
    // - Counter-service / food-court dine-in: prepaid completes on served or collected (no table update).
    // - Fixed-table dine-in: prepaid completes once served to the table (table transitions to dirty).
    if (AppConstants.isDineInOrder(orderType)) {
      if (isCounterDineInOrder(data)) {
        return normalized == AppConstants.statusServed ||
            normalized == AppConstants.statusCollected;
      }
      return normalized == AppConstants.statusServed || normalized == 'served';
    }

    // Takeaway / Pickup / Walk-in: if prepaid, bumping to served or collected completes it.
    if (AppConstants.isPickupOrder(orderType) ||
        orderType == AppConstants.orderTypeWalkIn ||
        orderType == AppConstants.orderTypeTakeaway) {
      return normalized == AppConstants.statusServed ||
          normalized == AppConstants.statusCollected;
    }

    return normalized == AppConstants.statusServed;
  }

  static bool isActiveDineInTableOccupant(
    Map<String, dynamic> data, {
    String? tableId,
    String? tableName,
    DateTime? now,
  }) {
    if (!AppConstants.isDineInOrder(
      orderTypeFromData(data),
    )) {
      return false;
    }
    if (isCounterDineInOrder(data)) {
      return false;
    }
    if (data['forceCleared'] == true || data['tableForceCleared'] == true) {
      return false;
    }
    if (!_matchesTableReference(data, tableId: tableId, tableName: tableName)) {
      return false;
    }
    final stage = stageFromData(data);
    if (isCancelled(data)) return false;
    if (stage == stageCompleted || stage == 'completed') return false;

    // Advance scheduled / bulk dine-in orders outside the immediate prep lead
    // window (> 60 minutes in the future) must not mark a live table occupied.
    final scheduled = scheduledTimeFromData(data);
    final reference = (now ?? TimeUtils.nowQatar()).toUtc();
    if (scheduled != null &&
        scheduled.toUtc().isAfter(reference.add(const Duration(minutes: 60)))) {
      return false;
    }

    final isPaid = isPaymentCaptured(data);

    // If served: if paid (prepaid dine-in), food fulfillment is done and bill is paid,
    // so it releases table to dirty for bussing/cleaning!
    // If unpaid (postpaid dine-in), guests are dining and still owe money,
    // so table remains occupied.
    if (stage == AppConstants.statusServed || stage == 'served') {
      return !isPaid;
    }

    // Ongoing food prep (pending, preparing, prepared) ALWAYS occupies the table
    // even if prepaid, because guests are seated waiting for their food.
    if (stage == AppConstants.statusPending ||
        stage == AppConstants.statusPreparing ||
        stage == AppConstants.statusPrepared) {
      return true;
    }

    final normalizedStatus =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    if (normalizedStatus == AppConstants.statusPaid ||
        normalizedStatus == 'completed') {
      return false;
    }
    if (normalizedStatus == AppConstants.statusServed) {
      return !isPaid;
    }

    return normalizedStatus.isNotEmpty &&
        !AppConstants.isTerminalStatus(normalizedStatus);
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

  static bool isKioskOrder(Map<String, dynamic> data) {
    final source = data['source']?.toString().trim().toLowerCase() ?? '';
    final orderSource =
        data['orderSource']?.toString().trim().toLowerCase() ?? '';
    return source == AppConstants.orderSourceKiosk ||
        orderSource == AppConstants.orderSourceKiosk;
  }

  /// Returns true when a kiosk order is still awaiting full cashier payment
  /// and MUST be held back from the Kitchen Display System (KDS).
  static bool isUnpaidKioskOrder(Map<String, dynamic> data) {
    if (isCancelled(data) || isCompleted(data)) return false;
    if (data['kioskUnpaid'] == true) return true;
    if (!isKioskOrder(data)) return false;
    return !isPaymentCaptured(data);
  }

  /// Returns true when a full payment on a pending kiosk order should
  /// automatically release the order from the cashier queue into `preparing`.
  static bool shouldMoveKioskOrderToPreparingOnPayment(
    Map<String, dynamic> data, {
    required bool isFullyPaid,
    required bool shouldFinalize,
  }) {
    if (!isFullyPaid || shouldFinalize) return false;
    if (!isKioskOrder(data) && data['kioskUnpaid'] != true) return false;
    if (isCancelled(data) || isCompleted(data)) return false;
    final stage = stageFromData(data);
    return stage == AppConstants.statusPending;
  }

  static bool isQrOrder(Map<String, dynamic> data) {
    final source = data['source']?.toString().trim().toLowerCase() ?? '';
    final orderSource =
        data['orderSource']?.toString().trim().toLowerCase() ?? '';
    if (source == AppConstants.orderSourceQr ||
        source == 'qr' ||
        orderSource == AppConstants.orderSourceQr ||
        orderSource == 'qr') {
      return true;
    }
    if (data['hasQrItems'] == true) {
      return true;
    }
    final qrSessionId = data['qrSessionId']?.toString().trim() ?? '';
    return qrSessionId.isNotEmpty;
  }

  static bool isPosOrder(Map<String, dynamic> data) {
    final source = data['source']?.toString().toLowerCase();
    return source == 'pos' || isQrOrder(data) || data['posOrder'] == true;
  }

  static bool requiresChefDecision(Map<String, dynamic> data) {
    // Kiosk orders stay strictly `pending` until the cashier takes payment and
    // releases them to `preparing` — never trigger kitchen auto-accept timers.
    if (isKioskOrder(data) || isUnpaidKioskOrder(data)) return false;
    final isAggregator = data['isAggregatorOrder'] == true ||
        data['isAggregator'] == true ||
        data['aggregatorName'] != null;
    return (isPosOrder(data) || isAggregator) &&
        stageFromData(data) == AppConstants.statusPending;
  }

  static DateTime? kitchenResponseDeadlineFromData(Map<String, dynamic> data) {
    // Kiosk orders must never receive an auto-accept deadline.
    if (isKioskOrder(data) || isUnpaidKioskOrder(data)) return null;
    if (data['autoAcceptEnabled'] == false) return null;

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

    // Fallback: If order is pending and auto-accept is not suppressed (or
    // non-aggregator POS/QR ticket), compute 20-second deadline from creation
    // timestamp. Pending aggregator orders must wait for explicit kitchen action
    // unless `autoAcceptDeadline` / `autoAcceptEnabled == true` is set.
    final isAggregator = data['isAggregatorOrder'] == true ||
        data['isAggregator'] == true ||
        data['aggregatorName'] != null;
    if (isAggregator && data['autoAcceptEnabled'] != true) {
      return null;
    }
    final stage = stageFromData(data);
    if (stage == AppConstants.statusPending) {
      final rawTime = data['timestamp'] ?? data['createdAt'];
      final createdTime = _parseDateTime(rawTime);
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
    final current = now ?? TimeUtils.nowQatar();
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
      'restaurantEventDate',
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
      final tzDate = TimeUtils.getRestaurantTime(date);
      return TimeUtils.restaurantDateTime(
        tzDate.year,
        tzDate.month,
        tzDate.day,
        hours,
        minutes,
      );
    } catch (_) {
      return date;
    }
  }

  /// Checks whether an order is scheduled for the future and not yet within the
  /// kitchen preparation window.
  /// If [kdsFiredEarly] is true, it is immediately considered due and NOT future-scheduled.
  static bool isFutureScheduled(
    Map<String, dynamic> data, {
    DateTime? now,
    Duration prepWindow = const Duration(minutes: 60),
  }) {
    if (data['kdsFiredEarly'] == true) return false;
    final scheduled = scheduledTimeFromData(data);
    if (scheduled == null) return false;

    final current = (now ?? TimeUtils.nowQatar()).toUtc();
    final isBulk = data['bulkOrderId'] != null &&
        data['bulkOrderId'].toString().trim().isNotEmpty;
    // Bulk orders receive a 2-hour prep window by default; standard scheduled orders receive 60 minutes.
    final effectiveWindow = isBulk ? const Duration(hours: 2) : prepWindow;
    final threshold = scheduled.toUtc().subtract(effectiveWindow);
    return current.isBefore(threshold);
  }

  /// Checks whether an order is due for kitchen preparation based on its scheduled
  /// time and a preparation lead-time window.
  /// Instant/immediate orders have no scheduled time and are always due (`true`).
  /// Future scheduled/bulk orders are due only when `now >= scheduledTime - prepWindow`
  /// or when staff explicitly tapped "Fire to Kitchen Now" (`kdsFiredEarly == true`).
  static bool isDueForKitchen(
    Map<String, dynamic> data, {
    DateTime? now,
    Duration prepWindow = const Duration(minutes: 60),
  }) {
    if (data['kdsFiredEarly'] == true) return true;
    final scheduled = scheduledTimeFromData(data);
    if (scheduled == null) return true;

    final current = (now ?? TimeUtils.nowQatar()).toUtc();
    final isBulk = data['bulkOrderId'] != null &&
        data['bulkOrderId'].toString().trim().isNotEmpty;
    final effectiveWindow = isBulk ? const Duration(hours: 2) : prepWindow;
    final threshold = scheduled.toUtc().subtract(effectiveWindow);
    return !current.isBefore(threshold);
  }

  static bool shouldAutoAcceptPending(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    if (isKioskOrder(data) ||
        isUnpaidKioskOrder(data) ||
        data['autoAcceptEnabled'] == false) {
      return false;
    }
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
    bool includePaid = false,
  }) {
    final stage = stageFromData(data);
    if (stage == stageCancelled) return false;
    if (!includePaid && isPaymentCaptured(data)) return false;

    final orderType = orderTypeFromData(data);
    if (orderType == AppConstants.orderTypeDineIn) {
      if (!isActiveDineInTableOccupant(data, now: now)) {
        return false;
      }
    } else {
      if (stage == stageCompleted) return false;
    }

    final lastActivity = lastActivityAt(data);
    final reference = (now ?? TimeUtils.nowQatar()).toUtc();

    // A scheduled / bulk order whose event time is in the future is never stale.
    final scheduled = scheduledTimeFromData(data);
    if (scheduled != null && scheduled.toUtc().isAfter(reference)) {
      return false;
    }

    // No timestamps at all → treat as stale so the table can be cleaned.
    if (lastActivity == null) return true;
    final effectiveActivity = (scheduled != null &&
            !scheduled.toUtc().isAfter(reference) &&
            scheduled.toUtc().isAfter(lastActivity.toUtc()))
        ? scheduled.toUtc()
        : lastActivity.toUtc();
    return reference.difference(effectiveActivity) >= threshold;
  }

  /// Returns true for critically stale orders (≥ 24 h of inactivity).
  /// Only non-paid, non-terminal orders qualify.
  static bool isCriticallyStaleOrder(
    Map<String, dynamic> data, {
    DateTime? now,
    bool includePaid = false,
  }) {
    return isStaleOrder(
      data,
      now: now,
      threshold: const Duration(hours: 24),
      includePaid: includePaid,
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
    final reference = (now ?? TimeUtils.nowQatar()).toUtc();
    final diff = reference.difference(lastActivity.toUtc());
    return diff.isNegative ? 0 : diff.inMinutes;
  }

  static DateTime? parseTimestamp(dynamic raw) => _parseDateTime(raw);

  static DateTime? _parseDateTime(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is Timestamp) return raw.toDate();
    if (raw is num) {
      // Handle both epoch seconds (10 digits) and epoch milliseconds (13 digits).
      final ms = raw.abs() < 100000000000 ? (raw * 1000).toInt() : raw.toInt();
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    }
    if (raw is Map) {
      final seconds = raw['seconds'] ?? raw['_seconds'];
      if (seconds is num) {
        return DateTime.fromMillisecondsSinceEpoch((seconds * 1000).toInt(), isUtc: true);
      }
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      // Date-only ISO string (e.g. 2026-12-16) should anchor in restaurant timezone
      // instead of device-local midnight.
      final dateOnlyMatch = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$').firstMatch(trimmed);
      if (dateOnlyMatch != null) {
        final y = int.parse(dateOnlyMatch.group(1)!);
        final m = int.parse(dateOnlyMatch.group(2)!);
        final d = int.parse(dateOnlyMatch.group(3)!);
        if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
          return TimeUtils.restaurantDateTime(y, m, d);
        }
      }
      final parsed = DateTime.tryParse(trimmed);
      if (parsed != null) return parsed;
      try {
        final parts = trimmed.split(RegExp(r'[-/]'));
        if (parts.length == 3) {
          final p0 = int.tryParse(parts[0]) ?? 0;
          final p1 = int.tryParse(parts[1]) ?? 0;
          final p2 = int.tryParse(parts[2]) ?? 0;
          if (p0 > 1000 && p1 >= 1 && p1 <= 12 && p2 >= 1 && p2 <= 31) {
            return TimeUtils.restaurantDateTime(p0, p1, p2);
          } else if (p2 > 1000 && p1 >= 1 && p1 <= 12 && p0 >= 1 && p0 <= 31) {
            return TimeUtils.restaurantDateTime(p2, p1, p0);
          }
        }
      } catch (_) {}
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
    List<AggregatorConfig> aggregatorConfigs = const [],
  }) {
    final stage = stageFromData(data);
    final rawOrderType = orderTypeFromData(data);
    final isAggregatorPickup = data['isAggregatorOrder'] == true &&
        (rawOrderType == AppConstants.orderTypePickup ||
            rawOrderType == AppConstants.orderTypeTakeaway);
    final isAggregatorDeliveryType =
        AggregatorService.isKnownAggregatorSource(rawOrderType) ||
            (data['isAggregatorOrder'] == true && !isAggregatorPickup);
    final orderType = isAggregatorDeliveryType
        ? AppConstants.orderTypeDelivery
        : rawOrderType;
    final isPaid = isPaymentCaptured(data);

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
            stage == AppConstants.statusNeedsAssignment)) {
      return {
        'label': 'MARK READY',
        'nextStatus': AppConstants.statusPrepared,
        'state': 'primary',
      };
    }

    if (stage != AppConstants.statusPrepared &&
        !(orderType == AppConstants.orderTypeDelivery &&
            stage == AppConstants.statusRiderAssigned)) {
      return null;
    }

    switch (orderType) {
      case AppConstants.orderTypeDineIn:
        if (isCounterDineInOrder(data)) {
          if (!isPaid) {
            return {
              'label': 'AWAITING PAYMENT',
              'nextStatus': '',
              'state': 'disabled',
            };
          }
          return {
            'label': 'HAND OVER TRAY',
            'nextStatus': AppConstants.statusCollected,
            'state': 'success',
          };
        }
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
        final aggCharge = AggregatorService.calculateOrderCharge(
          data,
          configs: aggregatorConfigs,
        );
        final explicitSelfRider =
            deliveryRiderMode == 'self' || deliveryRiderMode == 'own' || data['deliveryByAggregator'] == false;
        final usesAggregatorRider = data['usingAggregatorRider'] == true ||
            deliveryRiderMode == 'aggregator' ||
            deliveryRiderMode == '3pl' ||
            (!explicitSelfRider && aggCharge.isAggregator && aggCharge.isThirdPartyRiderFlow) ||
            (!explicitSelfRider &&
                data['isAggregatorOrder'] == true &&
                data['deliveryByAggregator'] != false &&
                aggregatorConfigs.isEmpty);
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
        if (!isPaid) {
          return {
            'label': 'AWAITING PAYMENT',
            'nextStatus': '',
            'state': 'disabled',
          };
        }
        return {
          'label': 'HAND OFF ORDER',
          'nextStatus': AppConstants.statusPaid,
          'state': 'success',
        };
      case AppConstants.orderTypePickup:
        if (!isPaid) {
          return {
            'label': 'AWAITING PAYMENT',
            'nextStatus': '',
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

  /// Calculates breakdown of tender totals by payment method from atomic tender records
  static Map<String, double> tenderBreakdownFromData(Map<String, dynamic> data) {
    var cash = PosMoney.zero();
    var card = PosMoney.zero();
    var online = PosMoney.zero();
    var wallet = PosMoney.zero();

    void visitTender(dynamic t) {
      if (t is! Map) return;
      if (_isExcludedPaymentStatus(t['status'])) return;
      final nestedSplits = t['splits'];
      final nestedPayments = t['payments'];
      if (nestedSplits is Iterable && nestedSplits.isNotEmpty) {
        for (final child in nestedSplits) {
          visitTender(child);
        }
        return;
      }
      if (nestedPayments is Iterable && nestedPayments.isNotEmpty) {
        for (final child in nestedPayments) {
          visitTender(child);
        }
        return;
      }
      final method =
          (t['method'] ?? t['paymentMethod'] ?? 'cash').toString().toLowerCase();
      final applied = _appliedMoneyFromEntry(t);
      if (!applied.isPositive) return;
      if (method.contains('cash')) {
        cash += applied;
      } else if (method.contains('card')) {
        card += applied;
      } else if (method.contains('wallet')) {
        wallet += applied;
      } else {
        online += applied;
      }
    }

    final tenders = data['tenders'] ?? data['payments'];
    if (tenders is Iterable) {
      for (final t in tenders) {
        visitTender(t);
      }
    }
    return {
      'cash': cash.toDouble(),
      'card': card.toDouble(),
      'online': online.toDouble(),
      'wallet': wallet.toDouble(),
    };
  }

  /// Creates a structured, immutable audit log entry for Post-KOT voided items
  static Map<String, dynamic> createVoidAuditLog({
    required String orderId,
    required String branchId,
    required Map<String, dynamic> item,
    required String reasonCode,
    required String managerPinAuthorizedBy,
    required String cashierId,
    required bool wasteTracked,
  }) {
    return {
      'orderId': orderId,
      'branchId': branchId,
      'lineId': item['lineId'] ?? item['productId'],
      'itemName': item['name'],
      'itemPrice': _money(item['price']),
      'itemQuantity': item['quantity'] ?? 1,
      'itemTotal': _money(item['total']),
      'reasonCode': reasonCode,
      'authorizedByManager': managerPinAuthorizedBy,
      'cashierId': cashierId,
      'wasteTracked': wasteTracked,
      'voidedAt': TimeUtils.nowQatar().toIso8601String(),
      'type': 'post_kot_item_void',
    };
  }
}
