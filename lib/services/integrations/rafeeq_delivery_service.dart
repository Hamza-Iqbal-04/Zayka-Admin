import 'package:cloud_functions/cloud_functions.dart';

import '../../constants.dart';
import '../aggregators/aggregator_service.dart';

class RafeeqDeliveryService {
  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  Future<Map<String, dynamic>> healthCheck({bool pingApi = false}) async {
    final callable = _functions.httpsCallable('rafeeqIntegrationHealthCheck');
    return _asMap((await callable.call({'pingApi': pingApi})).data);
  }

  Future<Map<String, dynamic>> createDelivery(String orderId) async {
    final callable = _functions.httpsCallable('rafeeqCreateDelivery');
    return _asMap((await callable.call({'orderId': orderId})).data);
  }

  Future<Map<String, dynamic>> syncDeliveryStatus(String orderId) async {
    final callable = _functions.httpsCallable('rafeeqSyncDeliveryStatus');
    return _asMap((await callable.call({'orderId': orderId})).data);
  }

  Future<Map<String, dynamic>> cancelDelivery(
    String orderId, {
    String? comment,
  }) async {
    final callable = _functions.httpsCallable('rafeeqCancelDelivery');
    return _asMap((await callable.call({
      'orderId': orderId,
      if (comment != null && comment.trim().isNotEmpty)
        'comment': comment.trim(),
    }))
        .data);
  }

  static bool isRafeeqOrder(
    Map<String, dynamic> data, {
    List<AggregatorConfig> configs = const [],
  }) {
    if (_externalDelivery(data)['provider']?.toString().toLowerCase() ==
        'rafeeq') {
      return true;
    }
    return AggregatorService.sourceFromOrder(data) == 'rafeeq' ||
        AggregatorService.calculateOrderCharge(data, configs: configs)
                .sourceKey ==
            'rafeeq';
  }

  static bool usesRafeeqRider(
    Map<String, dynamic> data, {
    List<AggregatorConfig> configs = const [],
  }) {
    return isRafeeqOrder(data, configs: configs) &&
        AggregatorService.calculateOrderCharge(data, configs: configs)
            .isThirdPartyRiderFlow;
  }

  static bool hasExternalDelivery(Map<String, dynamic> data) {
    return externalOrderId(data).isNotEmpty;
  }

  static bool canCreateDelivery(
    Map<String, dynamic> data, {
    List<AggregatorConfig> configs = const [],
  }) {
    if (!usesRafeeqRider(data, configs: configs)) return false;
    if (hasExternalDelivery(data)) return false;
    if (externalStatus(data) == 'requesting') return false;
    final status = AppConstants.normalizeStatus(
      (data['status'] ?? data['orderStatus'] ?? '').toString(),
    );
    return !AppConstants.isTerminalStatus(status);
  }

  static String externalOrderId(Map<String, dynamic> data) {
    final external = _externalDelivery(data);
    return (external['externalOrderId'] ??
            data['rafeeqOrderId'] ??
            data['aggregatorExternalOrderId'] ??
            '')
        .toString()
        .trim();
  }

  static String externalStatus(Map<String, dynamic> data) {
    final external = _externalDelivery(data);
    return (external['status'] ?? data['rafeeqStatus'] ?? 'not_requested')
        .toString()
        .trim()
        .toLowerCase();
  }

  static String statusLabel(Map<String, dynamic> data) {
    switch (externalStatus(data)) {
      case 'requesting':
        return 'Requesting Qore Delivery';
      case 'created':
        return 'Sent to Qore Delivery';
      case 'driver_assigned':
        return 'Rider assigned';
      case 'driver_arrived':
        return 'Rider arrived';
      case 'delivery_started':
      case 'in_transit':
        return 'Out for delivery';
      case 'completed':
        return 'Delivered by Qore Delivery';
      case 'cancel_requested':
        return 'Cancel requested';
      case 'cancelled':
        return 'Cancelled – Qore Delivery';
      case 'failed':
        return 'Qore Delivery failed';
      default:
        return 'Not dispatched yet';
    }
  }

  static String driverText(Map<String, dynamic> data) {
    final driver =
        (_externalDelivery(data)['driver'] as Map?)?.cast<String, dynamic>() ??
            const {};
    final name = (driver['name'] ?? '').toString().trim();
    final phone = (driver['phone'] ?? '').toString().trim();
    if (name.isEmpty && phone.isEmpty) return '';
    if (name.isEmpty) return phone;
    if (phone.isEmpty) return name;
    return '$name · $phone';
  }

  static String errorText(Map<String, dynamic> data) {
    final error =
        (_externalDelivery(data)['error'] as Map?)?.cast<String, dynamic>() ??
            const {};
    return (error['message'] ?? '').toString().trim();
  }

  static Map<String, dynamic> _externalDelivery(Map<String, dynamic> data) {
    return (data['externalDelivery'] as Map?)?.cast<String, dynamic>() ??
        const {};
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map) return value.cast<String, dynamic>();
    return const {};
  }
}
