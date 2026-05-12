import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../constants.dart';

class OfflinePosSyncService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  Timer? _debounce;
  bool _isReconciling = false;
  DateTime? _lastRunAt;
  int _lastSyncedCount = 0;

  bool get isReconciling => _isReconciling;
  DateTime? get lastRunAt => _lastRunAt;
  int get lastSyncedCount => _lastSyncedCount;

  void scheduleReconcile({
    required List<String> branchIds,
    required String performedBy,
  }) {
    final scope = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (scope.isEmpty) return;

    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), () {
      reconcilePendingOrders(branchIds: scope, performedBy: performedBy);
    });
  }

  Future<void> reconcilePendingOrders({
    required List<String> branchIds,
    required String performedBy,
  }) async {
    if (_isReconciling) return;
    _isReconciling = true;
    notifyListeners();

    var synced = 0;
    try {
      final allowedBranches = branchIds.toSet();
      final snap = await _db
          .collection(AppConstants.collectionOrders)
          .where('requiresOrderNumberReconciliation', isEqualTo: true)
          .limit(50)
          .get();

      for (final doc in snap.docs) {
        final data = doc.data();
        final orderBranchIds = (data['branchIds'] as List? ?? const [])
            .map((id) => id.toString())
            .where((id) => id.isNotEmpty)
            .toList();
        if (orderBranchIds.isEmpty ||
            !orderBranchIds.any(allowedBranches.contains)) {
          continue;
        }
        final primaryBranchId = orderBranchIds.first;
        try {
          await _assignOrderNumber(
            orderRef: doc.reference,
            branchId: primaryBranchId,
            performedBy: performedBy,
          );
          synced++;
        } catch (e) {
          debugPrint('⚠️ Offline POS reconcile skipped ${doc.id}: $e');
        }
      }

      final pendingSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('offlineSyncStatus', isEqualTo: 'pending_upload')
          .limit(50)
          .get();
      for (final doc in pendingSnap.docs) {
        final data = doc.data();
        if (data['requiresOrderNumberReconciliation'] == true) continue;
        final orderBranchIds = (data['branchIds'] as List? ?? const [])
            .map((id) => id.toString())
            .where((id) => id.isNotEmpty)
            .toList();
        if (orderBranchIds.isEmpty ||
            !orderBranchIds.any(allowedBranches.contains)) {
          continue;
        }
        try {
          await doc.reference.update({
            'offlineSyncStatus': 'synced',
            'offlineSyncedAt': FieldValue.serverTimestamp(),
            'offlineSyncedBy': performedBy,
          });
          synced++;
        } catch (e) {
          debugPrint('⚠️ Offline POS sync marker skipped ${doc.id}: $e');
        }
      }
    } catch (e) {
      debugPrint('⚠️ Offline POS reconcile failed: $e');
    } finally {
      _lastRunAt = DateTime.now();
      _lastSyncedCount = synced;
      _isReconciling = false;
      notifyListeners();
    }
  }

  Future<void> _assignOrderNumber({
    required DocumentReference<Map<String, dynamic>> orderRef,
    required String branchId,
    required String performedBy,
  }) {
    final counterRef =
        _db.collection(AppConstants.collectionOrderCounters).doc(branchId);

    return _db.runTransaction<void>((tx) async {
      final orderSnap = await tx.get(orderRef);
      if (!orderSnap.exists) return;
      final order = orderSnap.data() ?? <String, dynamic>{};
      if (order['requiresOrderNumberReconciliation'] != true) return;

      final existingOrderNumber = order['orderNumber'];
      final parsedExisting = existingOrderNumber is int
          ? existingOrderNumber
          : int.tryParse(existingOrderNumber?.toString() ?? '');
      if (parsedExisting != null && parsedExisting > 0) {
        tx.update(orderRef, {
          'offlineSyncStatus': 'synced',
          'requiresOrderNumberReconciliation': false,
          'offlineSyncedAt': FieldValue.serverTimestamp(),
        });
        return;
      }

      final counterSnap = await tx.get(counterRef);
      final current = (counterSnap.data()?['counter'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      tx.set(counterRef, {'counter': next}, SetOptions(merge: true));
      tx.update(orderRef, {
        'orderNumber': next,
        'offlineSyncStatus': 'synced',
        'requiresOrderNumberReconciliation': false,
        'offlineSyncedAt': FieldValue.serverTimestamp(),
        'offlineSyncedBy': performedBy,
      });
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}
