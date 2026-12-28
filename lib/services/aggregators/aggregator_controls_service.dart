import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

/// Represents a single sync audit log entry from `/aggregators/{id}/syncLogs`.
class SyncLogEntry {
  final String id;
  final String action;
  final String branchId;
  final dynamic results;
  final String initiatedBy;
  final DateTime? timestamp;

  const SyncLogEntry({
    required this.id,
    required this.action,
    required this.branchId,
    required this.results,
    required this.initiatedBy,
    this.timestamp,
  });

  factory SyncLogEntry.fromFirestore(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? {};
    DateTime? ts;
    final rawTs = data['timestamp'];
    if (rawTs is Timestamp) {
      ts = rawTs.toDate();
    } else if (rawTs is String) {
      ts = DateTime.tryParse(rawTs);
    }

    return SyncLogEntry(
      id: doc.id,
      action: data['action']?.toString() ?? '',
      branchId: data['branchId']?.toString() ?? '',
      results: data['results'],
      initiatedBy: data['initiatedBy']?.toString() ?? 'system',
      timestamp: ts,
    );
  }

  bool get isSuccess {
    if (results is Map) {
      return (results as Map)['success'] == true;
    } else if (results is List) {
      final list = results as List;
      return list.isNotEmpty && list.every((item) => item is Map && item['success'] == true);
    }
    return true;
  }
}

/// Service providing client access to Omnichannel Aggregator Controls:
/// - Operational store status updates (Normal, Busy, Paused, Emergency Close)
/// - Item 86 availability synchronization across channels
/// - Menu catalog & price push
/// - Promotion / coupon push
/// - Real-time sync audit log streaming
class AggregatorControlsService {
  final FirebaseFunctions _functions;
  final FirebaseFirestore _firestore;

  AggregatorControlsService({
    FirebaseFunctions? functions,
    FirebaseFirestore? firestore,
  })  : _functions = functions ?? FirebaseFunctions.instanceFor(region: 'us-central1'),
        _firestore = firestore ?? FirebaseFirestore.instance;

  /// Update operational store status for a branch across aggregators.
  /// [status] can be: 'normal', 'busy', 'paused_30', 'paused_60', 'emergency_close'
  Future<Map<String, dynamic>> updateStoreStatus({
    required String branchId,
    required String status,
    int? durationMinutes,
    String? reason,
    List<String>? aggregatorIds,
    String? initiatedBy,
  }) async {
    try {
      final callable = _functions.httpsCallable('updateAggregatorStoreStatus');
      final response = await callable.call<Map<String, dynamic>>({
        'branchId': branchId,
        'status': status,
        'durationMinutes': durationMinutes,
        'reason': reason,
        if (aggregatorIds != null && aggregatorIds.isNotEmpty) 'aggregatorIds': aggregatorIds,
      });
      return Map<String, dynamic>.from(response.data);
    } catch (e) {
      debugPrint('[AggregatorControlsService] Cloud function updateStoreStatus error: $e, executing direct Firestore fallback');
      try {
        // Direct Firestore fallback to ensure store status is reflected across client devices
        final updateData = <String, dynamic>{
          'aggregatorStoreStatus': status,
          'aggregatorStatusUpdatedAt': FieldValue.serverTimestamp(),
          'aggregatorStatusUpdatedBy': initiatedBy ?? 'admin_appbar',
          if (reason != null && reason.isNotEmpty) 'aggregatorStatusReason': reason,
          if (durationMinutes != null) 'aggregatorStatusDurationMinutes': durationMinutes,
        };
        await _firestore.collection('Branch').doc(branchId).set(updateData, SetOptions(merge: true));
        return {
          'success': true,
          'fallback': true,
          'status': status,
          'message': 'Updated store status via direct Firestore fallback',
        };
      } catch (dbError) {
        debugPrint('[AggregatorControlsService] Direct fallback also failed: $dbError');
        rethrow;
      }
    }
  }

  /// Sync an item's availability (86 status) across selected channels.
  /// [channels] e.g. `['pos', 'web', 'talabat', 'keeta', 'snoonu']`
  Future<Map<String, dynamic>> syncItemAvailability({
    required String itemId,
    required String branchId,
    required bool isAvailable,
    List<String>? channels,
  }) async {
    try {
      final callable = _functions.httpsCallable('syncItemAvailability');
      final response = await callable.call<Map<String, dynamic>>({
        'itemId': itemId,
        'branchId': branchId,
        'isAvailable': isAvailable,
        if (channels != null && channels.isNotEmpty) 'channels': channels,
      });
      return Map<String, dynamic>.from(response.data);
    } catch (e) {
      debugPrint('[AggregatorControlsService] syncItemAvailability error: $e');
      rethrow;
    }
  }

  /// Push full menu catalog to aggregators for a branch.
  Future<Map<String, dynamic>> pushMenuCatalog({
    required String branchId,
    String? aggregatorId,
  }) async {
    try {
      final callable = _functions.httpsCallable('pushMenuCatalogToAggregators');
      final response = await callable.call<Map<String, dynamic>>({
        'branchId': branchId,
        if (aggregatorId != null && aggregatorId.isNotEmpty) 'aggregatorId': aggregatorId,
      });
      return Map<String, dynamic>.from(response.data);
    } catch (e) {
      debugPrint('[AggregatorControlsService] pushMenuCatalog error: $e');
      rethrow;
    }
  }

  /// Push a coupon / promotion to an aggregator API (e.g. Talabat).
  Future<Map<String, dynamic>> pushCoupon({
    required String couponId,
    required String branchId,
    String aggregatorId = 'talabat',
  }) async {
    try {
      final callable = _functions.httpsCallable('pushCouponToAggregator');
      final response = await callable.call<Map<String, dynamic>>({
        'couponId': couponId,
        'branchId': branchId,
        'aggregatorId': aggregatorId,
      });
      return Map<String, dynamic>.from(response.data);
    } catch (e) {
      debugPrint('[AggregatorControlsService] pushCoupon error: $e');
      rethrow;
    }
  }

  /// Push a single menu item's updated channel prices and availability to aggregators.
  Future<Map<String, dynamic>> syncMenuItemToAggregators({
    required String itemId,
    required String branchId,
    Map<String, dynamic>? channelPrices,
    bool replaceChannelPrices = false,
    String? currency,
    Map<String, dynamic>? channelAvailability,
    List<String>? aggregatorIds,
  }) async {
    try {
      final callable = _functions.httpsCallable('syncMenuItemToAggregators');
      final response = await callable.call<Map<String, dynamic>>({
        'itemId': itemId,
        'branchId': branchId,
        if (channelPrices != null) 'channelPrices': channelPrices,
        if (replaceChannelPrices) 'replaceChannelPrices': true,
        if (currency != null && currency.trim().isNotEmpty)
          'currency': currency.trim().toUpperCase(),
        if (channelAvailability != null && channelAvailability.isNotEmpty)
          'channelAvailability': channelAvailability,
        if (aggregatorIds != null && aggregatorIds.isNotEmpty) 'aggregatorIds': aggregatorIds,
      });
      return Map<String, dynamic>.from(response.data);
    } catch (e) {
      debugPrint('[AggregatorControlsService] syncMenuItemToAggregators error: $e');
      rethrow;
    }
  }

  /// Watch real-time sync audit logs for an aggregator.
  Stream<List<SyncLogEntry>> watchSyncLogs(String aggregatorId, {int limit = 50}) {
    return _firestore
        .collection('aggregators')
        .doc(aggregatorId)
        .collection('syncLogs')
        .orderBy('timestamp', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) => snapshot.docs.map((doc) => SyncLogEntry.fromFirestore(doc)).toList());
  }
}
