import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

import '../settings/rider_assignment_config_service.dart';

class OrderMutationService {
  OrderMutationService({FirebaseFunctions? functions})
      : _functions =
            functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  final FirebaseFunctions _functions;

  Future<Map<String, dynamic>> updateStatus({
    required String orderId,
    required String status,
    String? reason,
  }) {
    return _callOrderAction({
      'action': 'update_status',
      'orderId': orderId,
      'newStatus': status,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
  }

  Future<Map<String, dynamic>> acknowledgeCancelled({
    required String orderId,
  }) {
    return _callOrderAction({
      'action': 'acknowledge_cancelled',
      'orderId': orderId,
    });
  }

  Future<Map<String, dynamic>> acceptPopup({
    required String orderId,
    bool autoAccepted = false,
  }) {
    return _callOrderAction({
      'action': autoAccepted ? 'auto_accept_popup' : 'accept_popup',
      'orderId': orderId,
    });
  }

  Future<Map<String, dynamic>> rejectPopup({
    required String orderId,
    required String reason,
  }) {
    return _callOrderAction({
      'action': 'reject_popup',
      'orderId': orderId,
      'reason': reason,
    });
  }

  Future<Map<String, dynamic>> handleRefund({
    required String orderId,
    required bool approved,
    String? reason,
  }) {
    return _callOrderAction({
      'action': 'handle_refund',
      'orderId': orderId,
      'approved': approved,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
  }

  Future<Map<String, dynamic>> processExchange({
    required String orderId,
    required String reason,
  }) {
    return _callOrderAction({
      'action': 'process_exchange',
      'orderId': orderId,
      'reason': reason,
    });
  }

  Future<Map<String, dynamic>> _callOrderAction(
    Map<String, dynamic> payload,
  ) async {
    try {
      final callable = _functions.httpsCallable('orderLifecycleAction');
      final response = await callable.call(payload).timeout(
            const Duration(seconds: 30),
          );
      return Map<String, dynamic>.from(response.data as Map);
    } on TimeoutException {
      throw Exception('The order action timed out. Refresh and try again.');
    } on FirebaseFunctionsException catch (error) {
      throw Exception(friendlyFunctionMessage(error));
    } catch (error) {
      debugPrint('OrderMutationService action failed: $error');
      throw Exception('Order action could not be completed. Refresh and retry.');
    }
  }

  Future<Map<String, dynamic>> riderAssignmentAction({
    required String action,
    required String orderId,
    String? riderId,
    String? branchId,
    bool forceAssign = false,
    RiderAssignmentConfig? config,
  }) async {
    try {
      final cleanBranchId = branchId?.trim();
      final cfg = config ?? await RiderAssignmentConfigService().getConfig(branchId: cleanBranchId);
      final callable = _functions.httpsCallable('riderAssignmentAction');
      final payload = {
        'action': action,
        'orderId': orderId,
        if (cleanBranchId != null && cleanBranchId.isNotEmpty) 'branchId': cleanBranchId,
        if (cleanBranchId != null && cleanBranchId.isNotEmpty) 'branchIds': [cleanBranchId],
        if (riderId != null && riderId.trim().isNotEmpty)
          'riderId': riderId.trim(),
        if (forceAssign) 'forceAssign': true,
        ...cfg.toJson(branchId: cleanBranchId),
      };
      final response = await callable.call(payload).timeout(const Duration(seconds: 30));
      return Map<String, dynamic>.from(response.data as Map);
    } on TimeoutException {
      throw Exception('Rider assignment timed out. Refresh and try again.');
    } on FirebaseFunctionsException catch (error) {
      throw Exception(friendlyFunctionMessage(error));
    } catch (error) {
      debugPrint('Rider assignment action failed: $error');
      throw Exception(
          'Rider assignment could not be completed. Refresh and retry.');
    }
  }

  static String friendlyFunctionMessage(FirebaseFunctionsException error) {
    final details = error.details;
    final reason = details is Map && details['reason'] != null
        ? details['reason'].toString().trim().toLowerCase()
        : '';
    switch (reason) {
      case 'feature_config_unavailable':
        return 'Feature access is temporarily unavailable. Reconnect and try again.';
      case 'feature_config_missing':
        return 'Feature access is not configured yet. Open App Control and apply a tier.';
      case 'orders_disabled':
        return 'Order management is not enabled for this tier.';
      case 'manual_assignment_disabled':
        return 'Manual assignment is not enabled for this tier.';
      case 'branch_denied':
        return 'You can only work with assigned branches.';
      case 'order_not_found':
        return 'This order was not found. Refresh and try again.';
      case 'order_already_closed':
        return 'This order is already closed. Refresh the order list.';
      case 'rider_not_found':
        return 'This rider was not found. Refresh riders and try again.';
      case 'rider_unavailable':
        return 'This rider is not available. Choose another rider or use force assign.';
      case 'external_aggregator_rider':
        return 'This aggregator order is handled by the aggregator rider.';
      case 'missing_status':
      case 'invalid_order_action':
      case 'unsupported_order_action':
      case 'invalid_assignment_action':
      case 'unsupported_assignment_action':
        return 'This action is not valid anymore. Refresh and try again.';
      default:
        return (error.message ?? '').trim().isNotEmpty
            ? error.message!.trim()
            : 'The action could not be completed. Refresh and try again.';
    }
  }
}
