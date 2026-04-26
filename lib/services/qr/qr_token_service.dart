// lib/services/qr/qr_token_service.dart
// Service for generating and managing QR codes for table ordering.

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
      final result = await _functions.httpsCallable('generateQrToken').call({
        'branchId': branchId,
        'tableId': tableId,
        'tableName': tableName ?? tableId,
      });
      return Map<String, dynamic>.from(result.data as Map);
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
      final result = await _functions.httpsCallable('rotateQrToken').call({
        'branchId': branchId,
        'tableId': tableId,
      });
      return Map<String, dynamic>.from(result.data as Map);
    } catch (e) {
      debugPrint('🔴 QrTokenService.rotateQrToken error: $e');
      rethrow;
    }
  }

  /// Close a QR session (called after payment).
  Future<void> closeSession(String sessionId) async {
    try {
      await _functions.httpsCallable('closeQrSession').call({
        'sessionId': sessionId,
      });
    } catch (e) {
      debugPrint('🔴 QrTokenService.closeSession error: $e');
      rethrow;
    }
  }

  /// Get active QR token for a table (if any).
  Future<Map<String, dynamic>?> getActiveToken({
    required String branchId,
    required String tableId,
  }) async {
    try {
      final snap = await _firestore
          .collection('qr_tokens')
          .where('restaurantId', isEqualTo: branchId)
          .where('tableId', isEqualTo: tableId)
          .where('isActive', isEqualTo: true)
          .limit(1)
          .get();

      if (snap.docs.isEmpty) return null;
      return {'id': snap.docs.first.id, ...snap.docs.first.data()};
    } catch (e) {
      debugPrint('🔴 QrTokenService.getActiveToken error: $e');
      return null;
    }
  }

  /// Get active QR session for a table (if any).
  Future<Map<String, dynamic>?> getActiveSession({
    required String branchId,
    required String tableId,
  }) async {
    try {
      final snap = await _firestore
          .collection('qr_sessions')
          .where('restaurantId', isEqualTo: branchId)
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
    return _firestore
        .collection('qr_sessions')
        .where('restaurantId', isEqualTo: branchId)
        .where('status', whereIn: ['open', 'ordering', 'waiting_payment'])
        .snapshots();
  }

  /// Stream of pending service requests for a branch.
  Stream<QuerySnapshot<Map<String, dynamic>>> pendingServiceRequestsStream(
      String branchId) {
    return _firestore
        .collection('qr_service_requests')
        .where('restaurantId', isEqualTo: branchId)
        .where('status', isEqualTo: 'pending')
        .orderBy('createdAt', descending: true)
        .snapshots();
  }

  /// Acknowledge a service request.
  Future<void> acknowledgeServiceRequest({
    required String requestId,
    required String staffEmail,
  }) async {
    await _firestore.collection('qr_service_requests').doc(requestId).update({
      'status': 'acknowledged',
      'acknowledgedAt': FieldValue.serverTimestamp(),
      'acknowledgedBy': staffEmail,
    });
  }

  /// Resolve a service request.
  Future<void> resolveServiceRequest(String requestId) async {
    await _firestore.collection('qr_service_requests').doc(requestId).update({
      'status': 'resolved',
    });
  }
}
