import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import '../../constants.dart';
import '../../utils/safe_firestore_value.dart';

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
  final Set<String> _dismissedIds = {};
  final Map<String, CKAlert> _activeAlertsById = {};
  final Map<String, String> _alertQueryKeys = {};
  final Set<String> _initializedQueries = {};
  List<StreamSubscription> _subscriptions = [];
  bool _notifyScheduled = false;

  /// The branch IDs that the current subscriptions are listening to.
  /// Used to short-circuit redundant start/stop cycles.
  List<String> _lastBranchIds = [];

  List<CKAlert> get activeAlerts {
    final alerts = _activeAlertsById.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(alerts);
  }

  int get alertCount => _activeAlertsById.length;

  // ── Initialize ────────────────────────────────────────────────────────────

  /// Start listening for alerts for a list of branch IDs.
  /// No-ops when called with the same branch set to avoid unnecessary
  /// stop/restart cycles which can crash the Firestore Web SDK.
  void startListening(List<String> branchIds,
      {bool includeAllBranches = false}) {
    // Skip if the branch set has not changed – avoids tearing down and
    // re-creating streams on every didChangeDependencies call.
    final sortedNew = List<String>.from(branchIds)..sort();
    final sortedOld = List<String>.from(_lastBranchIds)..sort();
    final newKey = includeAllBranches ? ['__all__', ...sortedNew] : sortedNew;
    final oldKey = _lastBranchIds.contains('__all__')
        ? ['__all__', ...sortedOld.where((id) => id != '__all__')]
        : sortedOld;
    if (newKey.toString() == oldKey.toString()) return;

    _lastBranchIds = includeAllBranches
        ? ['__all__', ...branchIds]
        : List<String>.from(branchIds);
    _stopListeningAsync();
    _activeAlertsById.clear();
    _alertQueryKeys.clear();
    _initializedQueries.clear();
    _notifySafely();

    if (branchIds.isEmpty && !includeAllBranches) return;

    final uniqueBranchIds = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (includeAllBranches && uniqueBranchIds.isEmpty) {
      final pendingKey = '__all__:${CKAlertType.inboundRequest.name}';
      final sub1 = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .limit(50)
          .snapshots()
          .listen(
            (snap) =>
                _handleSnapshot(snap, CKAlertType.inboundRequest, pendingKey),
            onError: (Object error) =>
                debugPrint('CKAlertService pending stream error: $error'),
          );

      final inTransitKey = '__all__:${CKAlertType.inTransit.name}';
      final sub2 = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('status', isEqualTo: AppConstants.transferStatusInTransit)
          .limit(50)
          .snapshots()
          .listen(
            (snap) =>
                _handleSnapshot(snap, CKAlertType.inTransit, inTransitKey),
            onError: (Object error) =>
                debugPrint('CKAlertService in-transit stream error: $error'),
          );

      _subscriptions.addAll([sub1, sub2]);
      return;
    }

    for (final branchId in uniqueBranchIds) {
      // Alert 1: Someone requested from this branch (this branch is source/CK).
      // The CK team needs to ACTION the dispatch.
      final inboundKey = '$branchId:${CKAlertType.inboundRequest.name}';
      final sub1 = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('sourceBranchId', isEqualTo: branchId)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .limit(50)
          .snapshots()
          .listen(
            (snap) =>
                _handleSnapshot(snap, CKAlertType.inboundRequest, inboundKey),
            onError: (Object error) => debugPrint(
                'CKAlertService inbound ($branchId) stream error: $error'),
          );

      // Alert 2: A transfer is incoming to this branch (this branch is dest).
      // The receiving branch staff needs to know it's coming.
      final inTransitKey = '$branchId:${CKAlertType.inTransit.name}';
      final sub2 = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('destinationBranchId', isEqualTo: branchId)
          .where('status', isEqualTo: AppConstants.transferStatusInTransit)
          .limit(50)
          .snapshots()
          .listen(
            (snap) =>
                _handleSnapshot(snap, CKAlertType.inTransit, inTransitKey),
            onError: (Object error) => debugPrint(
                'CKAlertService transit ($branchId) stream error: $error'),
          );

      _subscriptions.addAll([sub1, sub2]);
    }
  }

  /// Cancel subscriptions synchronously – safe to call from dispose().
  void stopListening() {
    _lastBranchIds = [];
    _activeAlertsById.clear();
    _alertQueryKeys.clear();
    _initializedQueries.clear();
    final toCancel = List<StreamSubscription>.from(_subscriptions);
    _subscriptions = [];
    for (final sub in toCancel) {
      sub.cancel();
    }
  }

  /// Cancel subscriptions asynchronously so that any in-progress Firestore
  /// event delivery can finish before the stream is torn down.  This prevents
  /// the `FIRESTORE INTERNAL ASSERTION FAILED: Unexpected state (ID: ca9)`
  /// crash that occurs on Web when a listener is cancelled mid-event.
  void _stopListeningAsync() {
    final toCancel = List<StreamSubscription>.from(_subscriptions);
    _subscriptions = [];
    Future.microtask(() {
      for (final sub in toCancel) {
        sub.cancel();
      }
    });
  }

  // ── Internal ──────────────────────────────────────────────────────────────

  void _handleSnapshot(
    QuerySnapshot<Map<String, dynamic>> snap,
    CKAlertType type,
    String queryKey,
  ) {
    bool changed = false;
    final expectedStatus = type == CKAlertType.inboundRequest
        ? AppConstants.transferStatusPending
        : AppConstants.transferStatusInTransit;
    final isInitialSnapshot = !_initializedQueries.contains(queryKey);
    final currentIds = <String>{};

    for (final doc in snap.docs) {
      final id = '${doc.id}_${type.name}';
      final data = doc.data();
      if ((data['status'] ?? '').toString() != expectedStatus) continue;
      if (_dismissedIds.contains(id)) continue;
      currentIds.add(id);

      final items = _safeItems(data['items']);

      // Build a summary string: "3x Pizza, 0.5x Flour" (preserve decimals)
      final summary = items.take(3).map((item) {
        final rawQty = (item['quantity'] as num?)?.toDouble() ?? 0.0;
        final qtyStr = rawQty == rawQty.roundToDouble()
            ? rawQty.toInt().toString()
            : rawQty.toStringAsFixed(rawQty * 10 == (rawQty * 10).roundToDouble() ? 1 : 2);
        final itemType =
            (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
                .toString();
        final name = itemType == AppConstants.transferItemTypeDish
            ? (item['itemName'] ?? 'Dish').toString()
            : (item['ingredientName'] ?? 'Item').toString();
        return '${qtyStr}x $name';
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
            SafeFirestoreValue.timestamp(data['createdAt']) ?? DateTime.now(),
      );

      final isNewActive = !_activeAlertsById.containsKey(id);
      _activeAlertsById[id] = alert;
      _alertQueryKeys[id] = queryKey;

      // Existing unresolved transfers stay in the banner, while popups fire
      // only for new work arriving after this listener's first snapshot.
      if (!isInitialSnapshot &&
          isNewActive &&
          _seenIds.add(id) &&
          !_newAlertController.isClosed) {
        _newAlertController.add(alert);
      }

      changed = true;
    }

    final staleIds = _alertQueryKeys.entries
        .where((entry) =>
            entry.value == queryKey && !currentIds.contains(entry.key))
        .map((entry) => entry.key)
        .toList();
    for (final id in staleIds) {
      _activeAlertsById.remove(id);
      _alertQueryKeys.remove(id);
      changed = true;
    }

    _initializedQueries.add(queryKey);
    if (changed) _notifySafely();
  }

  void _notifySafely() {
    if (_notifyScheduled || !hasListeners || _newAlertController.isClosed) {
      return;
    }
    _notifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (hasListeners && !_newAlertController.isClosed) {
        notifyListeners();
      }
    });
  }

  // ── Public Actions ────────────────────────────────────────────────────────

  /// Dismiss a specific alert (mark as seen, remove from active list).
  void dismissAlert(String alertId) {
    _seenIds.add(alertId);
    _dismissedIds.add(alertId);
    _activeAlertsById.remove(alertId);
    _alertQueryKeys.remove(alertId);
    _notifySafely();
  }

  /// Dismiss all active alerts.
  void dismissAll() {
    _seenIds.addAll(_activeAlertsById.keys);
    _dismissedIds.addAll(_activeAlertsById.keys);
    _activeAlertsById.clear();
    _alertQueryKeys.clear();
    _notifySafely();
  }

  @override
  void dispose() {
    stopListening();
    _newAlertController.close();
    super.dispose();
  }
}

List<Map<String, dynamic>> _safeItems(dynamic raw) {
  if (raw is! Iterable) return <Map<String, dynamic>>[];
  return raw
      .whereType<Map>()
      .map((entry) => Map<String, dynamic>.from(entry))
      .toList();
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
