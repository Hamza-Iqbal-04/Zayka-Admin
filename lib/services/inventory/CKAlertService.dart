import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// CK ALERT SERVICE
/// ═══════════════════════════════════════════════════════════════════════════
/// Listens for new pending stock transfer requests where:
///   - The current user's branch is the SOURCE (CK needs to dispatch)
///   - The current user's branch is the DESTINATION (requested from CK)
///
/// Alerts fire only once per session (in-memory seen-IDs set).
/// A [newAlertStream] broadcasts each new alert so callers can show a
/// popup dialog in addition to the persistent banner.
/// ═══════════════════════════════════════════════════════════════════════════
class CKAlertService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ── New-alert broadcast stream ────────────────────────────────────────────
  final StreamController<CKAlert> _newAlertController =
      StreamController<CKAlert>.broadcast();

  /// Listen to this stream to receive each brand-new alert as it fires.
  /// The popup dialog in MainScreen subscribes here.
  Stream<CKAlert> get newAlertStream => _newAlertController.stream;

  // ── State ─────────────────────────────────────────────────────────────────
  final Set<String> _seenIds = {};
  final List<CKAlert> _activeAlerts = [];
  List<StreamSubscription> _subscriptions = [];

  List<CKAlert> get activeAlerts => List.unmodifiable(_activeAlerts);
  int get alertCount => _activeAlerts.length;

  // ── Initialize ────────────────────────────────────────────────────────────

  /// Start listening for alerts for a list of branch IDs.
  /// Call this once the user is authenticated and branch IDs are known.
  void startListening(List<String> branchIds) {
    stopListening();
    if (branchIds.isEmpty) return;

    for (final branchId in branchIds) {
      // Alert 1: Someone requested from this branch (this branch is source/CK).
      // The CK team needs to ACTION the dispatch.
      final sub1 = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('sourceBranchId', isEqualTo: branchId)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .snapshots()
          .listen(
            (snap) => _handleSnapshot(snap, CKAlertType.inboundRequest),
            onError: (error) =>
                debugPrint('CK inbound alert listener error: $error'),
          );

      // Alert 2: A transfer is incoming to this branch (this branch is dest).
      // The receiving branch staff needs to know it's coming.
      final sub2 = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('destinationBranchId', isEqualTo: branchId)
          .where('status', isEqualTo: AppConstants.transferStatusInTransit)
          .snapshots()
          .listen(
            (snap) => _handleSnapshot(snap, CKAlertType.inTransit),
            onError: (error) =>
                debugPrint('CK in-transit alert listener error: $error'),
          );

      _subscriptions.addAll([sub1, sub2]);
    }
  }

  void stopListening() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions = [];
  }

  // ── Internal ──────────────────────────────────────────────────────────────

  void _handleSnapshot(
      QuerySnapshot<Map<String, dynamic>> snap, CKAlertType type) {
    bool changed = false;
    for (final doc in snap.docs) {
      final id = '${doc.id}_${type.name}';
      if (_seenIds.contains(id)) continue;
      _seenIds.add(id);

      final data = doc.data();
      final items = _safeItems(data['items']);

      // Build a summary string: "3x Pizza, 2x Burger"
      final summary = items.take(3).map((item) {
        final qty = (item['quantity'] as num?)?.toInt() ?? 0;
        final itemType =
            (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
                .toString();
        final name = itemType == AppConstants.transferItemTypeDish
            ? (item['itemName'] ?? 'Dish').toString()
            : (item['ingredientName'] ?? 'Item').toString();
        return '${qty}x $name';
      }).join(', ');
      final extraCount = items.length > 3 ? ' +${items.length - 3} more' : '';

      final alert = CKAlert(
        id: id,
        transferId: doc.id,
        transferNumber: data['transferNumber'] ?? '',
        type: type,
        title: type == CKAlertType.inboundRequest
            ? '📦 New Stock Request'
            : '🚛 Shipment In Transit',
        body: type == CKAlertType.inboundRequest
            ? '${data['destinationBranchName']} requested: $summary$extraCount'
            : 'Arriving from ${data['sourceBranchName']}: $summary$extraCount',
        sourceBranchName: data['sourceBranchName'] ?? '',
        destinationBranchName: data['destinationBranchName'] ?? '',
        itemSummary: '$summary$extraCount',
        itemCount: items.length,
        createdAt:
            (data['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      );

      _activeAlerts.add(alert);

      // Broadcast to any popup listeners
      if (!_newAlertController.isClosed) {
        _newAlertController.add(alert);
      }

      changed = true;
    }
    if (changed) notifyListeners();
  }

  List<Map<String, dynamic>> _safeItems(dynamic rawItems) {
    if (rawItems is! List) return const [];
    final items = <Map<String, dynamic>>[];
    for (final raw in rawItems) {
      if (raw is Map<String, dynamic>) {
        items.add(raw);
      } else if (raw is Map) {
        items.add(Map<String, dynamic>.from(raw));
      }
    }
    return items;
  }

  // ── Public Actions ────────────────────────────────────────────────────────

  /// Dismiss a specific alert (mark as seen, remove from active list).
  void dismissAlert(String alertId) {
    _activeAlerts.removeWhere((a) => a.id == alertId);
    notifyListeners();
  }

  /// Dismiss all active alerts.
  void dismissAll() {
    _activeAlerts.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    stopListening();
    _newAlertController.close();
    super.dispose();
  }
}

// ── Data Models ──────────────────────────────────────────────────────────────

enum CKAlertType { inboundRequest, inTransit }

class CKAlert {
  final String id;
  final String transferId;
  final String transferNumber;
  final CKAlertType type;
  final String title;
  final String body;
  final String sourceBranchName;
  final String destinationBranchName;
  final String itemSummary;
  final int itemCount;
  final DateTime createdAt;

  const CKAlert({
    required this.id,
    required this.transferId,
    required this.transferNumber,
    required this.type,
    required this.title,
    required this.body,
    required this.sourceBranchName,
    required this.destinationBranchName,
    required this.itemSummary,
    required this.itemCount,
    required this.createdAt,
  });
}
