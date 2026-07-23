import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';
import '../utils/app_logger.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import '../constants.dart';
import '../services/orders/order_mutation_service.dart';

/// Result type for manual rider assignment
enum RiderAssignmentResult {
  success,
  timeout,
  orderNotFound,
  riderNotFound,
  riderUnavailable,
  orderAlreadyCompleted,
  externalAggregatorRider,
  unknownError,
}

/// Extension to get error message from RiderAssignmentResult
extension RiderAssignmentResultExtension on RiderAssignmentResult {
  String get message {
    switch (this) {
      case RiderAssignmentResult.success:
        return 'Rider assigned successfully';
      case RiderAssignmentResult.timeout:
        return 'Request timed out. Please check and retry.';
      case RiderAssignmentResult.orderNotFound:
        return 'Order not found';
      case RiderAssignmentResult.riderNotFound:
        return 'Rider not found';
      case RiderAssignmentResult.riderUnavailable:
        return 'This rider is already assigned, offline, inactive, or not available. Choose another rider or use force assign.';
      case RiderAssignmentResult.orderAlreadyCompleted:
        return 'Order is already completed. Assignment blocked.';
      case RiderAssignmentResult.externalAggregatorRider:
        return 'This aggregator order uses the aggregator rider. Rider assignment is handled by the third party.';
      case RiderAssignmentResult.unknownError:
        return 'Failed to assign rider. Please try again.';
    }
  }

  bool get isSuccess => this == RiderAssignmentResult.success;

  Color get backgroundColor {
    switch (this) {
      case RiderAssignmentResult.success:
        return Colors.green;
      case RiderAssignmentResult.timeout:
        return Colors.orange;
      case RiderAssignmentResult.riderUnavailable:
        return Colors.orange;
      case RiderAssignmentResult.externalAggregatorRider:
        return Colors.orange;
      default:
        return Colors.red;
    }
  }
}

class RiderAssignmentService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  /// Starts the auto-assignment workflow through the server so order
  /// lifecycle fields are never written directly by the client.
  static Future<bool> autoAssignRider({
    required String orderId,
  }) async {
    try {
      final result = await OrderMutationService().riderAssignmentAction(
        action: 'start_auto',
        orderId: orderId,
      );
      return result['skipped'] != true && result['alreadyHandled'] != true;
    } on TimeoutException {
      debugPrint("Timeout starting auto-assignment for order $orderId");
      return false;
    } catch (e, stack) {
      AppLogger.error('Error starting auto-assignment', error: e, stackTrace: stack, context: {'orderId': orderId});
      return false;
    }
  }

  /// Transaction-based Manual Assignment, owned by Cloud Functions.
  /// Returns a RiderAssignmentResult to let callers handle UI feedback.
  static Future<RiderAssignmentResult> manualAssignRider({
    required String orderId,
    required String riderId,
    bool forceAssign = false,
    String? assignedBy,
    String? assignedByName,
  }) async {
    try {
      await OrderMutationService().riderAssignmentAction(
        action: 'manual_assign',
        orderId: orderId,
        riderId: riderId,
        forceAssign: forceAssign,
      );

      // Send notification to the rider after the DB update succeeds. This is
      // deliberately non-blocking for assignment correctness.
      _notifyRiderViaCloudFunction(orderId, riderId);

      return RiderAssignmentResult.success;
    } on TimeoutException {
      return RiderAssignmentResult.timeout;
    } catch (e, stack) {
      final errorStr = e.toString();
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
      return RiderAssignmentResult.unknownError;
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
  }) async {
    try {
      final result = await OrderMutationService().riderAssignmentAction(
        action: 'restart_auto',
        orderId: orderId,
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
