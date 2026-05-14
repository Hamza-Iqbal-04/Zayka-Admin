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
  Future<void> closeSession(String sessionId) async {
    try {
      if (sessionId.trim().isEmpty) return;
      await _functions.httpsCallable('closeQrSession').call({
        'sessionId': sessionId,
      });
      await resolveServiceRequestsForSession(
        sessionId: sessionId,
        staffEmail: 'system',
        resolution: 'session_closed',
      );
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
      return null;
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
    final actor = staffEmail.trim().isEmpty ? 'system' : staffEmail.trim();
    final ref = _firestore.collection('qr_service_requests').doc(requestId);
    await _firestore.runTransaction<void>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Request not found.');
      final data = snap.data() ?? <String, dynamic>{};
      final status = (data['status'] ?? '').toString();
      if (status != 'pending') {
        throw QrRequestAlreadyHandledException(_handledByLabel(data));
      }
      tx.update(ref, {
        'status': 'acknowledged',
        'acknowledgedAt': FieldValue.serverTimestamp(),
        'acknowledgedBy': actor,
        'handledAt': FieldValue.serverTimestamp(),
        'handledBy': actor,
        'handledByName': actor,
        'handledAction': 'acknowledged',
      });
    });
  }

  /// Resolve a service request.
  Future<void> resolveServiceRequest({
    required String requestId,
    required String staffEmail,
    String resolution = 'resolved_by_staff',
  }) async {
    if (requestId.trim().isEmpty) return;
    final actor = staffEmail.trim().isEmpty ? 'system' : staffEmail.trim();
    final ref = _firestore.collection('qr_service_requests').doc(requestId);
    await _firestore.runTransaction<void>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Request not found.');
      final data = snap.data() ?? <String, dynamic>{};
      final status = (data['status'] ?? '').toString();
      if (status != 'pending' && status != 'acknowledged') {
        throw QrRequestAlreadyHandledException(_handledByLabel(data));
      }
      tx.update(ref, {
        'status': 'resolved',
        'resolvedAt': FieldValue.serverTimestamp(),
        'resolvedBy': actor,
        'resolution': resolution,
        'handledAt': FieldValue.serverTimestamp(),
        'handledBy': actor,
        'handledByName': actor,
        'handledAction': resolution,
      });
    });
  }

  /// Resolve all non-terminal requests attached to a QR session.
  Future<void> resolveServiceRequestsForSession({
    required String sessionId,
    required String staffEmail,
    String resolution = 'session_closed',
  }) async {
    final cleanSessionId = sessionId.trim();
    if (cleanSessionId.isEmpty) return;
    final snap = await _firestore
        .collection('qr_service_requests')
        .where('sessionId', isEqualTo: cleanSessionId)
        .where('status', whereIn: ['pending', 'acknowledged']).get();
    await _resolveRequestDocs(
      snap.docs,
      staffEmail: staffEmail,
      resolution: resolution,
    );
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
        .where('status', whereIn: ['pending', 'acknowledged']).get();
    await _resolveRequestDocs(
      snap.docs,
      staffEmail: staffEmail,
      resolution: resolution,
    );
  }

  Future<void> _resolveRequestDocs(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs, {
    required String staffEmail,
    required String resolution,
  }) async {
    if (docs.isEmpty) return;
    final batch = _firestore.batch();
    final actor = staffEmail.trim().isEmpty ? 'system' : staffEmail.trim();
    for (final doc in docs) {
      batch.update(doc.reference, {
        'status': 'resolved',
        'resolvedAt': FieldValue.serverTimestamp(),
        'resolvedBy': actor,
        'resolution': resolution,
        'handledAt': FieldValue.serverTimestamp(),
        'handledBy': actor,
        'handledByName': actor,
        'handledAction': resolution,
      });
    }
    await batch.commit();
  }

  String _handledByLabel(Map<String, dynamic> data) {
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
}

class QrRequestAlreadyHandledException implements Exception {
  final String handledBy;

  const QrRequestAlreadyHandledException(this.handledBy);

  @override
  String toString() => 'Already handled by $handledBy';
}
