import 'package:cloud_firestore/cloud_firestore.dart';

import '../../constants.dart';
import '../../utils/safe_firestore_value.dart';

class LiveOrderSafetyException implements Exception {
  const LiveOrderSafetyException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LiveOrderReadModel {
  LiveOrderReadModel({
    required this.id,
    required this.data,
  })  : rawStatus = SafeFirestoreValue.text(data['status']),
        rawOrderStatus = SafeFirestoreValue.text(data['orderStatus']),
        orderType = AppConstants.normalizeOrderType(
          data['Order_type'] ?? data['orderType'] ?? data['type'],
        ),
        branchIds = SafeFirestoreValue.stringList(data['branchIds']),
        branchId = SafeFirestoreValue.text(data['branchId']),
        timestamp = SafeFirestoreValue.timestamp(
          data['timestamp'] ?? data['createdAt'] ?? data['orderTime'],
        ),
        totalAmount = SafeFirestoreValue.number(data['totalAmount']);

  factory LiveOrderReadModel.fromSnapshot(DocumentSnapshot snapshot) {
    return LiveOrderReadModel(
      id: snapshot.id,
      data: mapFrom(snapshot.data()),
    );
  }

  static Map<String, dynamic> mapFrom(dynamic value) {
    if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  static List<Map<String, dynamic>> mapListFrom(dynamic value) {
    if (value is! Iterable) return const <Map<String, dynamic>>[];
    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  final String id;
  final Map<String, dynamic> data;
  final String rawStatus;
  final String rawOrderStatus;
  final String orderType;
  final List<String> branchIds;
  final String branchId;
  final DateTime? timestamp;
  final double totalAmount;

  String get status => normalizeStatusPair(rawStatus, rawOrderStatus);

  String get paymentStatus =>
      SafeFirestoreValue.text(data['paymentStatus']).toLowerCase();

  String get paymentMethod => SafeFirestoreValue.text(
        data['payment_method'] ?? data['paymentMethod'],
      ).toLowerCase();

  bool get isTerminalForActions => isTerminalStatus(status);

  bool get isCancelledLike => const {
        'cancelled',
        'canceled',
        'voided',
        'void',
        'rejected',
      }.contains(status.toLowerCase());

  bool get isRefundedLike => status.toLowerCase() == 'refunded';

  bool get isPaidLike =>
      status == AppConstants.statusPaid || paymentStatus == 'paid';

  bool get hasPendingRefund {
    final refund = LiveOrderReadModel.mapFrom(data['refundRequest']);
    return SafeFirestoreValue.text(refund['status']).toLowerCase() == 'pending';
  }

  bool get hasPricingIntegrityIssue =>
      !isCancelledLike &&
      !isRefundedLike &&
      (data['pricingIntegrityFailed'] == true || 
       data['fraudFlag'] == true || 
       data['requiresReview'] == true);

  bool get canPrintCustomerReceipt => !isCancelledLike && !isRefundedLike;

  bool hasBranchAccess(
    List<String> allowedBranchIds, {
    bool hasAllBranchAccess = false,
  }) {
    if (hasAllBranchAccess) return true;
    final allowed = allowedBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (allowed.isEmpty) return false;
    final orderBranches = <String>{
      ...branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
      if (branchId.trim().isNotEmpty) branchId.trim(),
    };
    if (orderBranches.isEmpty) {
      // Legacy orders sometimes missed branchIds. Keep them operable for
      // assigned staff instead of breaking live service.
      return true;
    }
    return orderBranches.any(allowed.contains);
  }

  static String normalizeStatusPair(dynamic status, dynamic orderStatus) {
    final primary = _normalizeStatusToken(status);
    final secondary = _normalizeStatusToken(orderStatus);

    // Cancellation/Refund/Void is always immediately terminal
    if (primary == AppConstants.statusCancelled ||
        primary == AppConstants.statusRefunded ||
        primary == 'voided') {
      return primary;
    }

    // Active kitchen stage guard: if the kitchen is still actively preparing
    // or holding the food (pending/preparing/prepared), the kitchen stage
    // takes precedence over 'paid' or 'collected' so live order updates work.
    final hasActiveKitchenStage = secondary == AppConstants.statusPending ||
        secondary == AppConstants.statusPreparing ||
        secondary == AppConstants.statusPrepared;

    // Active delivery transit guard: for delivery orders in transit, the
    // logistical stage (rider_assigned, pickedUp, needs_rider_assignment) must
    // NOT be overridden by the financial 'paid' flag. Without this guard,
    // mid-flight payment causes the order to appear terminal, blocking the
    // rider app from updating the status to delivered.
    final hasActiveDeliveryTransitStage =
        secondary == AppConstants.statusRiderAssigned ||
        secondary == AppConstants.statusPickedUp ||
        secondary == AppConstants.statusNeedsAssignment;

    if ((hasActiveKitchenStage || hasActiveDeliveryTransitStage) &&
        (primary == AppConstants.statusPaid ||
            primary == AppConstants.statusCollected)) {
      return secondary;
    }

    // If kitchen status is prepared, prefer prepared over preparing/pending
    if (secondary == AppConstants.statusPrepared &&
        (primary == AppConstants.statusPreparing ||
            primary == AppConstants.statusPending)) {
      return AppConstants.statusPrepared;
    }

    if (isTerminalStatus(primary)) return primary;
    if (isTerminalStatus(secondary)) return secondary;
    if (primary.isNotEmpty) return _canonicalNonTerminal(primary);
    if (secondary.isNotEmpty) return _canonicalNonTerminal(secondary);
    return AppConstants.statusPending;
  }

  static bool isTerminalStatus(dynamic status) {
    final normalized = _normalizeStatusToken(status);
    return const {
      'cancelled',
      'canceled',
      'voided',
      'void',
      'rejected',
      'refunded',
      'paid',
      'collected',
      'delivered',
    }.contains(normalized);
  }

  static bool isSameStatus(dynamic a, dynamic b) {
    return _normalizeStatusToken(a) == _normalizeStatusToken(b);
  }

  static String friendlyError(Object error) {
    if (error is LiveOrderSafetyException) return error.message;
    final text = error.toString().toLowerCase();
    if (text.contains('permission') || text.contains('denied')) {
      return 'You do not have permission to update this order.';
    }
    if (text.contains('not-found') ||
        text.contains('not found') ||
        text.contains('does not exist')) {
      return 'This order is no longer available. Refresh the order list.';
    }
    if (text.contains('network') ||
        text.contains('timeout') ||
        text.contains('unavailable') ||
        text.contains('connection')) {
      return 'Connection issue. Please reconnect and try again.';
    }
    if (text.contains('already')) {
      return 'This order was already handled by another staff member.';
    }
    return 'This order could not be updated. Refresh and try again.';
  }

  static void ensureBranchAccess(
    LiveOrderReadModel order,
    List<String> allowedBranchIds, {
    bool hasAllBranchAccess = false,
  }) {
    if (!order.hasBranchAccess(
      allowedBranchIds,
      hasAllBranchAccess: hasAllBranchAccess,
    )) {
      throw const LiveOrderSafetyException(
        'This order belongs to another branch. Change branch access or refresh.',
      );
    }
  }

  static void ensureCanUpdateStatus(
    LiveOrderReadModel order,
    String nextStatus,
    List<String> allowedBranchIds, {
    bool hasAllBranchAccess = false,
  }) {
    ensureBranchAccess(
      order,
      allowedBranchIds,
      hasAllBranchAccess: hasAllBranchAccess,
    );
    final next = _normalizeStatusToken(nextStatus);
    
    if (order.hasPricingIntegrityIssue && next != 'cancelled' && next != 'rejected') {
      throw const LiveOrderSafetyException(
        'Pricing Integrity Check Failed: Mismatch between order total and authoritative prices. Review required.',
      );
    }
    
    if (next == 'cancelled' || next == 'rejected' || next == 'voided') {
      if (order.isCancelledLike || order.isRefundedLike) {
        throw const LiveOrderSafetyException(
          'This order is already cancelled or refunded.',
        );
      }
      return;
    }
    
    if (order.isTerminalForActions && !isSameStatus(order.status, next)) {
      throw const LiveOrderSafetyException(
        'This order is already completed, cancelled, or refunded.',
      );
    }
  }

  static void ensureCanCollectPayment(
    LiveOrderReadModel order,
    List<String> allowedBranchIds, {
    bool hasAllBranchAccess = false,
  }) {
    ensureBranchAccess(
      order,
      allowedBranchIds,
      hasAllBranchAccess: hasAllBranchAccess,
    );
    if (order.hasPricingIntegrityIssue) {
      throw const LiveOrderSafetyException(
        'Pricing Integrity Check Failed: Mismatch between order total and authoritative prices. Review required.',
      );
    }
    if (order.isCancelledLike || order.isRefundedLike) {
      throw const LiveOrderSafetyException(
        'This order cannot receive payment because it is no longer active.',
      );
    }
    if (order.isPaidLike) {
      throw const LiveOrderSafetyException(
        'This order is already paid.',
      );
    }
  }

  static void ensureCanHandleRefund(
    LiveOrderReadModel order,
    List<String> allowedBranchIds, {
    bool hasAllBranchAccess = false,
  }) {
    ensureBranchAccess(
      order,
      allowedBranchIds,
      hasAllBranchAccess: hasAllBranchAccess,
    );
    if (!order.hasPendingRefund) {
      throw const LiveOrderSafetyException(
        'This refund request was already handled.',
      );
    }
  }

  static void ensureCanAssignRider(
    LiveOrderReadModel order,
    List<String> allowedBranchIds, {
    bool hasAllBranchAccess = false,
    bool isThirdPartyRiderFlow = false,
  }) {
    ensureBranchAccess(
      order,
      allowedBranchIds,
      hasAllBranchAccess: hasAllBranchAccess,
    );
    if (order.isTerminalForActions) {
      throw const LiveOrderSafetyException(
        'This order is already completed, cancelled, or refunded.',
      );
    }
    if (isThirdPartyRiderFlow) {
      throw const LiveOrderSafetyException(
        'This order is handled by the aggregator rider.',
      );
    }
  }

  static String _normalizeStatusToken(dynamic status) {
    final text = SafeFirestoreValue.text(status).toLowerCase();
    if (text.isEmpty) return '';
    switch (text.replaceAll(RegExp(r'[\s\-]+'), '_')) {
      case 'canceled':
        return 'cancelled';
      case 'void':
        return 'voided';
      case 'ready':
        return AppConstants.statusPrepared;
      case 'placed':
        return AppConstants.statusPending;
      case 'pickedup':
      case 'picked_up':
        return AppConstants.statusPickedUp.toLowerCase();
      default:
        return AppConstants.normalizeStatus(text).toLowerCase();
    }
  }

  static String _canonicalNonTerminal(String status) {
    switch (status) {
      case 'pickedup':
      case 'picked_up':
        return AppConstants.statusPickedUp;
      case 'rider_assigned':
        return AppConstants.statusRiderAssigned;
      case 'needs_rider_assignment':
        return AppConstants.statusNeedsAssignment;
      case 'preparing':
        return AppConstants.statusPreparing;
      case 'prepared':
        return AppConstants.statusPrepared;
      case 'served':
        return AppConstants.statusServed;
      case 'pending':
        return AppConstants.statusPending;
      default:
        return status;
    }
  }
}
