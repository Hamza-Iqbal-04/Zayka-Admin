// lib/services/qr/qr_token_service.dart
// Service for generating and managing QR codes for table ordering.

import 'dart:math' show min;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

class QrTokenService {
  static final QrTokenService _instance = QrTokenService._();
  factory QrTokenService() => _instance;
  QrTokenService._();

  final _functions = FirebaseFunctions.instance;
  final _firestore = FirebaseFirestore.instance;

  /// Generate a new QR token for a table.
  /// Returns { tokenId, qrUrl, token }.
  Future<Map<String, dynamic>> generateQrToken({
    required String branchId,
    required String tableId,
    String? tableName,
  }) async {
    try {
      _validateTableScope(branchId: branchId, tableId: tableId);
      final result = await _functions.httpsCallable('generateQrToken').call({
        'branchIds': [branchId],
        'tableId': tableId,
        'tableName': tableName ?? tableId,
      });
      return _mapResult(result.data);
    } catch (e) {
      debugPrint('🔴 QrTokenService.generateQrToken error: $e');
      rethrow;
    }
  }

  /// Rotate (invalidate + regenerate) a QR token for a table.
  Future<Map<String, dynamic>> rotateQrToken({
    required String branchId,
    required String tableId,
  }) async {
    try {
      _validateTableScope(branchId: branchId, tableId: tableId);
      final result = await _functions.httpsCallable('rotateQrToken').call({
        'branchIds': [branchId],
        'tableId': tableId,
      });
      return _mapResult(result.data);
    } catch (e) {
      debugPrint('🔴 QrTokenService.rotateQrToken error: $e');
      rethrow;
    }
  }

  /// Close a QR session (called after payment).
  /// Request resolution is fire-and-forget to avoid blocking session closure
  /// if a transient Firestore error occurs during cleanup.
  Future<void> closeSession(
    String sessionId, {
    String reason = 'session_closed',
  }) async {
    if (sessionId.trim().isEmpty) return;
    try {
      await _functions.httpsCallable('closeQrSession').call({
        'sessionId': sessionId,
        'reason': reason,
      });
    } catch (e) {
      debugPrint('🔴 QrTokenService.closeSession error: $e');
      rethrow;
    }
    // Fire-and-forget: resolve leftover service requests after session close.
    // Failures here must NOT block or roll back the session closure.
    try {
      await resolveServiceRequestsForSession(
        sessionId: sessionId,
        staffEmail: 'system',
        resolution: 'session_closed',
      );
    } catch (e) {
      debugPrint(
        '⚠️ QrTokenService.closeSession: request cleanup failed (non-fatal): $e',
      );
    }
  }

  /// Get active QR token for a table (if any).
  Future<Map<String, dynamic>?> getActiveToken({
    required String branchId,
    required String tableId,
  }) async {
    try {
      _validateTableScope(branchId: branchId, tableId: tableId);
      final snap = await _firestore
          .collection('qr_tokens')
          .where('branchIds', arrayContains: branchId)
          .where('tableId', isEqualTo: tableId)
          .where('isActive', isEqualTo: true)
          .limit(1)
          .get();

      if (snap.docs.isEmpty) return null;
      return {'id': snap.docs.first.id, ...snap.docs.first.data()};
    } catch (e) {
      debugPrint('🔴 QrTokenService.getActiveToken error: $e');
      rethrow;
    }
  }

  /// Get active QR session for a table (if any).
  Future<Map<String, dynamic>?> getActiveSession({
    required String branchId,
    required String tableId,
  }) async {
    try {
      _validateTableScope(branchId: branchId, tableId: tableId);
      final snap = await _firestore
          .collection('qr_sessions')
          .where('branchIds', arrayContains: branchId)
          .where('tableId', isEqualTo: tableId)
          .where('status', whereIn: ['open', 'ordering', 'waiting_payment'])
          .limit(1)
          .get();

      if (snap.docs.isEmpty) return null;
      return {'id': snap.docs.first.id, ...snap.docs.first.data()};
    } catch (e) {
      debugPrint('🔴 QrTokenService.getActiveSession error: $e');
      return null;
    }
  }

  /// Stream of active QR sessions for a branch (for floor plan badges).
  Stream<QuerySnapshot<Map<String, dynamic>>> activeSessionsStream(
      String branchId) {
    if (branchId.trim().isEmpty) return const Stream.empty();
    return _firestore
        .collection('qr_sessions')
        .where('branchIds', arrayContains: branchId)
        .where('status',
            whereIn: ['open', 'ordering', 'waiting_payment']).snapshots();
  }

  /// Stream of pending service requests for a branch.
  Stream<QuerySnapshot<Map<String, dynamic>>> pendingServiceRequestsStream(
      String branchId) {
    return serviceRequestsStream(branchId, status: 'pending');
  }

  /// Stream service requests for a branch by lifecycle status.
  Stream<QuerySnapshot<Map<String, dynamic>>> serviceRequestsStream(
    String branchId, {
    String? status,
  }) {
    if (branchId.trim().isEmpty) return const Stream.empty();
    Query<Map<String, dynamic>> query = _firestore
        .collection('qr_service_requests')
        .where('branchIds', arrayContains: branchId);
    if (status != null && status.trim().isNotEmpty) {
      query = query.where('status', isEqualTo: status.trim());
    }
    return query.snapshots();
  }

  /// Acknowledge a service request.
  Future<void> acknowledgeServiceRequest({
    required String requestId,
    required String staffEmail,
  }) async {
    if (requestId.trim().isEmpty) return;
    final result = await _serviceRequestAction(
      requestId: requestId,
      action: 'acknowledge',
    );
    if (result['alreadyHandled'] == true) {
      throw QrRequestAlreadyHandledException(
        result['handledBy']?.toString() ?? 'another user',
      );
    }
  }

  /// Resolve a service request.
  Future<void> resolveServiceRequest({
    required String requestId,
    required String staffEmail,
    String resolution = 'resolved_by_staff',
  }) async {
    if (requestId.trim().isEmpty) return;
    final result = await _serviceRequestAction(
      requestId: requestId,
      action: 'resolve',
      resolution: resolution,
    );
    if (result['alreadyHandled'] == true) {
      throw QrRequestAlreadyHandledException(
        result['handledBy']?.toString() ?? 'another user',
      );
    }
  }

  Future<Map<String, dynamic>> openServiceRequestTable({
    required String requestId,
  }) async {
    if (requestId.trim().isEmpty) return const <String, dynamic>{};
    final result = await _serviceRequestAction(
      requestId: requestId,
      action: 'open_table',
    );
    if (result['alreadyHandled'] == true) {
      throw QrRequestAlreadyHandledException(
        result['handledBy']?.toString() ?? 'another user',
      );
    }
    final data = result['data'];
    return data is Map ? Map<String, dynamic>.from(data) : const {};
  }

  /// Resolve all non-terminal requests attached to a QR session.
  Future<void> resolveServiceRequestsForSession({
    required String sessionId,
    required String staffEmail,
    String resolution = 'session_closed',
  }) async {
    final cleanSessionId = sessionId.trim();
    if (cleanSessionId.isEmpty) return;
    try {
      await _functions.httpsCallable('batchResolveServiceRequests').call({
        'sessionId': cleanSessionId,
        'reason': resolution,
      });
    } catch (e) {
      debugPrint('⚠️ QrTokenService.batchResolveServiceRequests failed ($e), falling back to document iteration');
      final snap = await _firestore
          .collection('qr_service_requests')
          .where('sessionId', isEqualTo: cleanSessionId)
          .where('status',
              whereIn: ['pending', 'acknowledged', 'open', 'in_progress']).get();
      await _resolveRequestDocs(
        snap.docs,
        staffEmail: staffEmail,
        resolution: resolution,
      );
    }
  }

  /// Resolve all non-terminal requests for a table in one branch.
  Future<void> resolveServiceRequestsForTable({
    required String branchId,
    required String tableId,
    required String staffEmail,
    String resolution = 'table_closed',
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanTableId = tableId.trim();
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) return;
    final snap = await _firestore
        .collection('qr_service_requests')
        .where('branchIds', arrayContains: cleanBranchId)
        .where('tableId', isEqualTo: cleanTableId)
        .where('status',
            whereIn: ['pending', 'acknowledged', 'open', 'in_progress']).get();
    await _resolveRequestDocs(
      snap.docs,
      staffEmail: staffEmail,
      resolution: resolution,
    );
  }

  /// Maximum Firestore batch size (Firestore limit is 500).
  static const int _maxBatchSize = 499;
  static const Set<String> _resolvableStatuses = {
    'pending',
    'acknowledged',
    'open',
    'in_progress',
  };

  Future<void> _resolveRequestDocs(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs, {
    required String staffEmail,
    required String resolution,
  }) async {
    if (docs.isEmpty) return;
    final actionableDocs = docs.where((doc) {
      final status = (doc.data()['status'] ?? '').toString().trim();
      return status.isEmpty || _resolvableStatuses.contains(status);
    }).toList(growable: false);
    if (actionableDocs.isEmpty) return;
    // Chunk into Firestore-safe batches to avoid the 500-write limit.
    for (var i = 0; i < actionableDocs.length; i += _maxBatchSize) {
      final chunk = actionableDocs.sublist(
        i,
        min(i + _maxBatchSize, actionableDocs.length),
      );
      for (final doc in chunk) {
        try {
          await _serviceRequestAction(
            requestId: doc.id,
            action: 'resolve',
            resolution: resolution,
          );
        } catch (e) {
          if (e is QrRequestAlreadyHandledException) continue;
          rethrow;
        }
      }
    }
  }

  /// Read a service request and verify it is still actionable.
  /// Throws [QrRequestAlreadyHandledException] if the request has already
  /// been handled by another staff member.
  Future<Map<String, dynamic>> readActionableRequest(
    String requestId, {
    bool allowAcknowledged = false,
  }) async {
    final snap =
        await _firestore.collection('qr_service_requests').doc(requestId).get();
    if (!snap.exists) throw StateError('Request not found.');
    final data = snap.data() ?? <String, dynamic>{};
    final status = (data['status'] ?? '').toString();
    final isActionable = status == 'pending' ||
        status == 'open' ||
        (allowAcknowledged && (status == 'acknowledged' || status == 'open'));
    if (!isActionable) {
      throw QrRequestAlreadyHandledException(handledByLabel(data));
    }
    return data;
  }

  /// Extract a human-readable label for who handled a service request.
  /// Public so callers don't need to duplicate this logic.
  static String handledByLabel(Map<String, dynamic> data) {
    final candidates = [
      data['handledByName'],
      data['handledBy'],
      data['resolvedBy'],
      data['acknowledgedBy'],
    ];
    return candidates
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => 'another user');
  }

  void _validateTableScope({
    required String branchId,
    required String tableId,
  }) {
    if (branchId.trim().isEmpty) throw ArgumentError('Branch is required.');
    if (tableId.trim().isEmpty) throw ArgumentError('Table is required.');
  }

  Map<String, dynamic> _mapResult(dynamic data) {
    if (data is Map) return Map<String, dynamic>.from(data);
    throw StateError('QR function returned an invalid response.');
  }

  Future<Map<String, dynamic>> _serviceRequestAction({
    required String requestId,
    required String action,
    String? resolution,
  }) async {
    try {
      final result =
          await _functions.httpsCallable('qrServiceRequestAction').call({
        'requestId': requestId.trim(),
        'action': action,
        if (resolution != null) 'resolution': resolution,
      });
      final map = _mapResult(result.data);
      if (map['alreadyHandled'] == true) {
        throw QrRequestAlreadyHandledException(
          (map['handledBy'] ?? 'another staff member').toString(),
        );
      }
      final nested = map['data'];
      if (nested is Map) {
        final normalized = Map<String, dynamic>.from(nested);
        normalized['actionStatus'] = map['status'];
        normalized['success'] = map['success'] == true;
        return normalized;
      }
      return map;
    } catch (e) {
      debugPrint('🔴 QrTokenService.qrServiceRequestAction error: $e');
      rethrow;
    }
  }
}

class QrRequestAlreadyHandledException implements Exception {
  final String handledBy;

  const QrRequestAlreadyHandledException(this.handledBy);

  @override
  String toString() => 'Already handled by $handledBy';
}
