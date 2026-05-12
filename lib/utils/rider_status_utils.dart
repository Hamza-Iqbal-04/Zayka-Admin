import 'package:flutter/material.dart';

class RiderStatusUtils {
  static String text(dynamic value) => value?.toString().trim() ?? '';

  static String status(Map<String, dynamic> data) =>
      text(data['status']).toLowerCase();

  static String assignedOrderId(Map<String, dynamic> data) =>
      text(data['assignedOrderId']);

  static bool isActive(Map<String, dynamic> data) => data['isActive'] != false;

  static bool hasAssignedOrder(Map<String, dynamic> data) =>
      assignedOrderId(data).isNotEmpty;

  static bool hasOpenOffer(Map<String, dynamic> data) =>
      text(data['currentOfferOrderId']).isNotEmpty ||
      text(data['pendingOfferOrderId']).isNotEmpty;

  static bool isBusy(Map<String, dynamic> data) {
    final riderStatus = status(data);
    return hasAssignedOrder(data) ||
        hasOpenOffer(data) ||
        riderStatus == 'on_delivery' ||
        riderStatus == 'busy' ||
        riderStatus == 'assigned' ||
        (data['isAvailable'] == false && riderStatus != 'offline');
  }

  static bool canReceiveOrders(Map<String, dynamic> data) {
    return isActive(data) &&
        status(data) == 'online' &&
        data['isAvailable'] == true &&
        !hasAssignedOrder(data) &&
        !hasOpenOffer(data);
  }

  static bool matchesFilter(Map<String, dynamic> data, String filter) {
    switch (filter) {
      case 'online':
      case 'available':
        return canReceiveOrders(data);
      case 'busy':
        return isBusy(data);
      case 'offline':
        return status(data) == 'offline' && !isBusy(data);
      default:
        return true;
    }
  }

  static String label(Map<String, dynamic> data) {
    final riderStatus = status(data);
    if (!isActive(data)) return 'Inactive';
    if (riderStatus == 'on_delivery') return 'On Delivery';
    if (hasAssignedOrder(data)) return 'Assigned';
    if (hasOpenOffer(data)) return 'Offer Sent';
    if (riderStatus == 'offline') return 'Offline';
    if (data['isAvailable'] == false) return 'Busy';
    if (canReceiveOrders(data)) return 'Available';
    if (riderStatus.isEmpty) return 'Offline';
    return riderStatus
        .split('_')
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  static Color color(Map<String, dynamic> data, {Color? primary}) {
    final riderStatus = status(data);
    if (!isActive(data)) return Colors.grey;
    if (riderStatus == 'on_delivery') return Colors.orange;
    if (hasAssignedOrder(data) || hasOpenOffer(data)) {
      return primary ?? Colors.orange;
    }
    if (riderStatus == 'offline') return Colors.grey;
    if (data['isAvailable'] == false) return Colors.orange;
    if (canReceiveOrders(data)) return Colors.green;
    return Colors.grey;
  }
}
