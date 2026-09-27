import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';
import '../utils/app_logger.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import '../constants.dart';
import '../services/orders/order_mutation_service.dart';
import '../services/settings/rider_assignment_config_service.dart';

enum RiderAssignmentType {
  success,
  timeout,
  orderNotFound,
  riderNotFound,
  riderUnavailable,
  orderAlreadyCompleted,
  externalAggregatorRider,
  unknownError,
}

/// Result type for manual rider assignment
class RiderAssignmentResult {
  final RiderAssignmentType type;
  final String? customMessage;

  const RiderAssignmentResult(this.type, [this.customMessage]);

  static const success = RiderAssignmentResult(RiderAssignmentType.success);
  static const timeout = RiderAssignmentResult(RiderAssignmentType.timeout);
  static const orderNotFound = RiderAssignmentResult(RiderAssignmentType.orderNotFound);
  static const riderNotFound = RiderAssignmentResult(RiderAssignmentType.riderNotFound);
  static const riderUnavailable = RiderAssignmentResult(RiderAssignmentType.riderUnavailable);
  static const orderAlreadyCompleted = RiderAssignmentResult(RiderAssignmentType.orderAlreadyCompleted);
  static const externalAggregatorRider = RiderAssignmentResult(RiderAssignmentType.externalAggregatorRider);
  static const unknownError = RiderAssignmentResult(RiderAssignmentType.unknownError);

  bool get isSuccess => type == RiderAssignmentType.success;

  String get message {
    if (customMessage != null && customMessage!.trim().isNotEmpty) {
      return customMessage!.trim();
    }
    switch (type) {
      case RiderAssignmentType.success:
        return 'Rider assigned successfully';
      case RiderAssignmentType.timeout:
        return 'Request timed out. Please check and retry.';
      case RiderAssignmentType.orderNotFound:
        return 'Order not found';
      case RiderAssignmentType.riderNotFound:
        return 'Rider not found';
      case RiderAssignmentType.riderUnavailable:
        return 'This rider is already assigned, offline, inactive, or not available. Choose another rider or use force assign.';
      case RiderAssignmentType.orderAlreadyCompleted:
        return 'Order is already completed. Assignment blocked.';
      case RiderAssignmentType.externalAggregatorRider:
        return 'This aggregator order uses the aggregator rider. Rider assignment is handled by the third party.';
      case RiderAssignmentType.unknownError:
        return 'Failed to assign rider. Please try again.';
    }
  }

  Color get backgroundColor {
    switch (type) {
      case RiderAssignmentType.success:
        return Colors.green;
      case RiderAssignmentType.timeout:
      case RiderAssignmentType.riderUnavailable:
      case RiderAssignmentType.externalAggregatorRider:
        return Colors.orange;
      default:
        return Colors.red;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RiderAssignmentResult &&
          runtimeType == other.runtimeType &&
          type == other.type;

  @override
  int get hashCode => type.hashCode;
}

class RiderAssignmentService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  /// Starts the auto-assignment workflow through the server so order
  /// lifecycle fields are never written directly by the client.
  static Future<bool> autoAssignRider({
    required String orderId,
    String? branchId,
    RiderAssignmentConfig? config,
  }) async {
    try {
      final docRef =
          _firestore.collection(AppConstants.collectionOrders).doc(orderId);
      final snap = await docRef.get();
      if (snap.exists) {
        final data = snap.data() ?? {};
        final orderType = (data['Order_type'] ??
                data['orderType'] ??
                data['type'] ??
                '')
            .toString();
        if (!AppConstants.isDeliveryOrder(orderType)) {
          // Non-delivery orders (takeaway, pickup, dine-in) never require riders
          return false;
        }
      }

      final result = await OrderMutationService().riderAssignmentAction(
        action: 'start_auto',
        orderId: orderId,
        branchId: branchId,
        config: config,
      );
      final bool started =
          result['skipped'] != true && result['alreadyHandled'] != true;
      if (!started || result['noRiders'] == true) {
        await _fallbackToNeedsAssignment(
          orderId,
          reason: result['reason']?.toString() ?? 'Auto-assign unavailable',
        );
      }
      return started;
    } on TimeoutException {
      debugPrint("Timeout starting auto-assignment for order $orderId");
      await _fallbackToNeedsAssignment(
        orderId,
        reason: 'Auto-assignment request timed out',
      );
      return false;
    } catch (e, stack) {
      AppLogger.error('Error starting auto-assignment', error: e, stackTrace: stack, context: {'orderId': orderId});
      await _fallbackToNeedsAssignment(
        orderId,
        reason: 'Auto-assignment failed: $e',
      );
      return false;
    }
  }

  static Future<void> _fallbackToNeedsAssignment(
    String orderId, {
    String? reason,
  }) async {
    try {
      final docRef =
          _firestore.collection(AppConstants.collectionOrders).doc(orderId);
      final snap = await docRef.get();
      if (!snap.exists) return;
      final data = snap.data() ?? {};
      final String orderType = (data['Order_type'] ??
              data['orderType'] ??
              data['type'] ??
              '')
          .toString();
      if (!AppConstants.isDeliveryOrder(orderType)) {
        // Non-delivery orders never need riders
        return;
      }
      final String currentStatus = (data['status'] ?? '').toString();
      final String riderId = (data['riderId'] ?? '').toString();

      // Only set to needs_rider_assignment if rider is not assigned and order is active
      if (riderId.isEmpty && !AppConstants.isTerminalStatus(currentStatus)) {
        await docRef.update({
          'status': AppConstants.statusNeedsAssignment,
          'orderStatus': AppConstants.statusNeedsAssignment,
          'assignmentNotes': reason ?? 'Auto-assignment unavailable',
          'lastUpdated': FieldValue.serverTimestamp(),
          // ✅ FIX: Clear self-write guard so a subsequent retry (start_auto)
          // is not silently blocked by Guard 4 in startAssignmentWorkflowV2.
          '_cloudFunctionUpdate': FieldValue.delete(),
        });
      }
    } catch (e) {
      debugPrint(
        '⚠️ RiderAssignmentService: Fallback to needs_rider_assignment failed: $e',
      );
    }
  }

  /// Transaction-based Manual Assignment, owned by Cloud Functions.
  /// Returns a RiderAssignmentResult to let callers handle UI feedback.
  static Future<RiderAssignmentResult> manualAssignRider({
    required String orderId,
    required String riderId,
    bool forceAssign = false,
    String? branchId,
    String? assignedBy,
    String? assignedByName,
  }) async {
    try {
      await OrderMutationService().riderAssignmentAction(
        action: 'manual_assign',
        orderId: orderId,
        riderId: riderId,
        branchId: branchId,
        forceAssign: forceAssign,
      );

      // Send notification to the rider after the DB update succeeds. This is
      // deliberately non-blocking for assignment correctness.
      _notifyRiderViaCloudFunction(orderId, riderId);

      return RiderAssignmentResult.success;
    } on TimeoutException {
      return RiderAssignmentResult.timeout;
    } catch (e) {
      final errorStr = e.toString();
      final cleanMsg = errorStr.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
      if (errorStr.contains('Order was not found') ||
          errorStr.contains('order_not_found')) {
        return RiderAssignmentResult.orderNotFound;
      } else if (errorStr.contains('Rider was not found') ||
          errorStr.contains('rider_not_found')) {
        return RiderAssignmentResult.riderNotFound;
      } else if (errorStr.contains('not available') ||
          errorStr.contains('rider_unavailable')) {
        return RiderAssignmentResult.riderUnavailable;
      } else if (errorStr.contains('already closed') ||
          errorStr.contains('order_already_closed')) {
        return RiderAssignmentResult.orderAlreadyCompleted;
      } else if (errorStr.contains('aggregator rider') ||
          errorStr.contains('external_aggregator_rider')) {
        return RiderAssignmentResult.externalAggregatorRider;
      }
      debugPrint("Manual assignment error: $e");
      return RiderAssignmentResult(RiderAssignmentType.unknownError, cleanMsg);
    }
  }

  /// Send FCM notification via Cloud Function (correct approach)
  /// Client-side FirebaseMessaging.sendMessage is for UPSTREAM messages only
  static Future<void> _notifyRiderViaCloudFunction(
      String orderId, String riderId) async {
    try {
      final idempotencyKey = const Uuid().v4();
      final callable = _functions.httpsCallable('sendRiderNotification');
      await callable.call({
        'riderId': riderId,
        'orderId': orderId,
        'idempotencyKey': idempotencyKey,
        'title': '🛵 Order Assigned',
        'body': 'You have been assigned a new order. Tap to view details.',
      }).timeout(const Duration(seconds: 10));

      debugPrint('FCM notification sent via Cloud Function for order $orderId');
    } on TimeoutException catch (e, stack) {
      AppLogger.error(
        'FCM notification call timed out for order $orderId',
        error: e,
        stackTrace: stack,
        context: {'orderId': orderId, 'riderId': riderId},
      );
    } catch (e, stack) {
      // Don't fail the assignment if notification fails
      AppLogger.error('FCM notification via Cloud Function failed', error: e, stackTrace: stack, context: {'orderId': orderId, 'riderId': riderId});
    }
  }

  static Stream<QuerySnapshot> getOrdersNeedingAssignment() {
    return _firestore
        .collection(AppConstants.collectionOrders)
        .where('status', isEqualTo: AppConstants.statusNeedsAssignment)
        .limit(
            100) // Safety net: prevent stuck orders from overwhelming assignment workflow
        .snapshots();
  }

  /// Cancel auto-assignment and unlock any pending rider.
  /// Use this when admin wants to manually assign or cancel the order.
  static Future<void> cancelAutoAssignment(String orderId) async {
    try {
      await OrderMutationService().riderAssignmentAction(
        action: 'cancel_auto',
        orderId: orderId,
      );
    } on TimeoutException {
      debugPrint('Timeout cancelling auto-assignment for order $orderId');
    } catch (e, stack) {
      AppLogger.error('Error cancelling auto-assignment', error: e, stackTrace: stack, context: {'orderId': orderId});
    }
  }

  /// Restart auto-assignment workflow for a stuck order.
  /// This cleans up any existing assignment and starts fresh.
  /// Use when the previous auto-assignment got stuck or failed.
  static Future<bool> restartAutoAssignment({
    required String orderId,
    RiderAssignmentConfig? config,
  }) async {
    try {
      final result = await OrderMutationService().riderAssignmentAction(
        action: 'restart_auto',
        orderId: orderId,
        config: config,
      );
      return result['skipped'] != true && result['alreadyHandled'] != true;
    } on TimeoutException {
      debugPrint('Timeout restarting auto-assignment for order $orderId');
      return false;
    } catch (e, stack) {
      AppLogger.error('Error restarting auto-assignment', error: e, stackTrace: stack, context: {'orderId': orderId});
      return false;
    }
  }

  /// Stream to listen to real-time auto-assignment progress for an order
  static Stream<DocumentSnapshot> getAssignmentProgressStream(String orderId) {
    return _firestore.collection('rider_assignments').doc(orderId).snapshots();
  }

  /// Stream to listen to the history of assignment attempts for an order
  static Stream<QuerySnapshot> getAssignmentEventsStream(String orderId) {
    return _firestore
        .collection('rider_assignments')
        .doc(orderId)
        .collection('events')
        .orderBy('timestamp', descending: true)
        .snapshots();
  }

  /// Fetch rider info (name, phone, vehicle) for display in the tracker.
  /// Returns null if the rider document doesn't exist.
  static Future<Map<String, dynamic>?> getRiderInfo(String riderId) async {
    try {
      final doc = await _firestore
          .collection(AppConstants.collectionStaff)
          .doc(riderId)
          .get()
          .timeout(AppConstants.firestoreTimeout);

      if (!doc.exists) return null;
      return doc.data();
    } catch (e, stack) {
      AppLogger.error('Error fetching rider info', error: e, stackTrace: stack, context: {'riderId': riderId});
      return null;
    }
  }
}
