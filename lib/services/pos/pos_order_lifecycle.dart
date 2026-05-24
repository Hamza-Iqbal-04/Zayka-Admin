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
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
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
    final rawOrderStage = data['orderStatus']?.toString();
    if (rawOrderStage != null && rawOrderStage.isNotEmpty) {
      return normalizeOrderStage(rawOrderStage);
    }
    return normalizeOrderStage(data['status']?.toString());
  }

  static String paymentStatusFromData(Map<String, dynamic> data) {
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

  static double outstandingAmount(Map<String, dynamic> data) {
    if (isPaymentCaptured(data)) return 0;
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
        history.fold<double>(0, (sum, payment) {
          if (payment is! Map) return sum;
          return sum + _money(payment['amount']);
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
    final stage = stageFromData(data);
    final orderType = orderTypeFromData(data);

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
        return stage == AppConstants.statusPrepared;
      default:
        return false;
    }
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
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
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
    return isPosOrder(data) &&
        stageFromData(data) == AppConstants.statusPending;
  }

  static DateTime? kitchenResponseDeadlineFromData(Map<String, dynamic> data) {
    final raw = data['autoAcceptDeadline'] ?? data['kitchenResponseDeadline'];
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);

    try {
      final converted = (raw as dynamic).toDate();
      if (converted is DateTime) return converted;
    } catch (_) {
      // Ignore incompatible legacy values.
    }
    return null;
  }

  static Duration? kitchenResponseTimeRemaining(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final deadline = kitchenResponseDeadlineFromData(data);
    if (deadline == null) return null;
    final remaining = deadline.difference(now ?? DateTime.now());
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

  static bool shouldAutoAcceptPending(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final remaining = kitchenResponseTimeRemaining(data, now: now);
    return requiresChefDecision(data) &&
        remaining != null &&
        remaining == Duration.zero;
  }

  static bool isKitchenRejected(Map<String, dynamic> data) {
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

    if (stage == AppConstants.statusPreparing) {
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
      case AppConstants.orderTypeTakeaway:
        if (isPaid) {
          return {
            'label': 'HAND OFF ORDER',
            'nextStatus': AppConstants.statusPaid,
            'state': 'success',
          };
        }
        return {
          'label': 'AWAITING PAYMENT',
          'nextStatus': '',
          'state': 'disabled',
        };
      case AppConstants.orderTypePickup:
        final isPrepaid =
            isPaid || AppConstants.isPrepaidPayment(paymentMethod);
        if (isPrepaid) {
          return {
            'label': 'MARK COLLECTED',
            'nextStatus': AppConstants.statusCollected,
            'state': 'success',
          };
        }
        return {
          'label': 'AWAITING PAYMENT',
          'nextStatus': '',
          'state': 'disabled',
        };
      default:
        return null;
    }
  }
}
