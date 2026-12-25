// lib/Widgets/notification.dart
import 'dart:async';
import 'dart:collection'; // For Queue
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibration/vibration.dart';

import '../main.dart'; // Imports UserScopeService
import '../services/core/app_feature_service.dart';
import '../services/core/critical_modal_service.dart';
import '../services/core/feature_access_matrix.dart';
import '../services/aggregators/aggregator_service.dart';
import '../constants.dart';
import '../services/pos/pos_firestore_mutation_service.dart';
import '../services/pos/pos_order_lifecycle.dart';
import '../utils/order_address_formatter.dart';
import '../utils/responsive_helper.dart';
import '../Widgets/Permissions.dart';
import 'AppErrorDialog.dart';
import 'PrintingService.dart';
import 'BranchFilterService.dart';
import '../services/print/printer_config_service.dart';

class OrderItem {
  final String name;
  final int quantity;
  final String price;
  final String? originalPrice;
  final String? discountedPrice;
  final String? note;

  const OrderItem({
    required this.name,
    required this.quantity,
    required this.price,
    this.originalPrice,
    this.discountedPrice,
    this.note,
  });
}

class OrderNotificationService with ChangeNotifier {
  static const String _soundKey = 'notification_sound_enabled';
  static const String _vibrateKey = 'notification_vibrate_enabled';
  static const List<String> _alertStatuses = [
    'pending',
    'placed',
    'new',
  ];

  // Note: Audio playback is handled per-dialog in OrderAlertDialog._player.
  // A service-level AudioPlayer is not needed here.

  // Queue to handle high volume of incoming orders
  final Queue<String> _orderQueue = Queue<String>();

  // ✅ Session-level guard: prevent re-queuing the same order ID across
  // listener restarts (scope changes, branch reassignments, etc.)
  static final Set<String> _seenOrderIds = {};

  // Multiple subscriptions — one per chunk of branches (≤10 each) to
  // work around Firestore's arrayContainsAny hard limit of 10 items.
  final List<StreamSubscription> _backupSubscriptions = [];
  StreamSubscription<List<AggregatorConfig>>? _aggregatorConfigSubscription;
  List<AggregatorConfig> _aggregatorConfigs = const [];

  GlobalKey<NavigatorState>? _navigatorKey;
  bool _isDialogOpen = false;
  bool _isProcessingQueue =
      false; // ✅ Mutex: prevents concurrent queue processing
  String? _currentOrderId;

  // ✅ Cap seen IDs to avoid unbounded memory growth in high-volume restaurants
  static const int _maxSeenIds = 200;

  // Preferences
  bool _playSound = true;
  bool _vibrate = true;

  // ✅ NEW: Track scope service and branch changes
  UserScopeService? _scopeService;
  AppFeatureService? _featureService;
  CriticalModalService? _criticalModalService;
  BranchFilterService? _branchFilterService;
  List<String> _lastKnownBranchIds = [];
  VoidCallback? _scopeListener;
  VoidCallback? _featureListener;
  VoidCallback? _branchFilterListener;
  VoidCallback? _criticalUnlockCancel;
  Timer? _backupRestartDebounceTimer;

  /// Guards against redundant re-initialization when the same host widget
  /// rebuilds or the app returns from background. Re-init is only allowed
  /// when the navigator key or scope service has actually changed.
  Object? _lastInitScopeId;
  GlobalKey<NavigatorState>? _lastInitKey;

  // ✅ Deduplication guard for POS auto-accept timers.
  // Stores running Timer references mapped by orderId to prevent multiple
  // concurrent timers from running for the same order across restarts.
  static final Map<String, Timer> _activePosTimers = {};

  // ✅ Suppresses new-order popups & alarms ONLY on the device currently
  // displaying CustomerKioskScreen (POS terminals continue alerting normally).
  static bool _isCustomerKioskActive = false;
  static bool get isCustomerKioskActive => _isCustomerKioskActive;

  static void setCustomerKioskActive(bool active) {
    _isCustomerKioskActive = active;
  }

  /// Cancels an in-flight auto-accept timer for the given orderId
  static void cancelPosAutoAcceptTimer(String orderId) {
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return;
    final timer = _activePosTimers.remove(cleanId);
    if (timer != null) {
      timer.cancel();
      debugPrint("🛑 Cancelled auto-accept timer for POS order $cleanId");
    }
  }

  bool? _lastOrderAlertsEnabled;

  bool get playSound => _playSound;
  bool get vibrate => _vibrate;

  /// Check if service is properly initialized with navigator key
  bool get isInitialized => _navigatorKey != null;

  OrderNotificationService() {
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    _playSound = prefs.getBool(_soundKey) ?? true;
    _vibrate = prefs.getBool(_vibrateKey) ?? true;
    notifyListeners();
  }

  Future<void> setPlaySound(bool value) async {
    _playSound = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_soundKey, value);
    notifyListeners();
  }

  Future<void> setVibrate(bool value) async {
    _vibrate = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_vibrateKey, value);
    notifyListeners();
  }

  void init(
    UserScopeService scopeService,
    GlobalKey<NavigatorState> key, {
    AppFeatureService? featureService,
    CriticalModalService? criticalModalService,
    BranchFilterService? branchFilterService,
  }) {
    // ── Init guard ────────────────────────────────────────────────
    // Prevents listener multiplication when the host widget rebuilds or the
    // app resumes from background. A full re-init only happens when the
    // navigator key or the scope service identity actually changes.
    final scopeId = identityHashCode(scopeService);
    if (identical(_lastInitKey, key) &&
        _lastInitScopeId == scopeId &&
        _featureService == featureService &&
        _branchFilterService == branchFilterService &&
        _backupSubscriptions.isNotEmpty) {
      debugPrint('ℹ️ OrderNotificationService: Same init args — skipping re-init.');
      return;
    }
    _lastInitKey = key;
    _lastInitScopeId = scopeId;
    _navigatorKey = key;
    _scopeService = scopeService;
    _criticalUnlockCancel?.call();
    _criticalUnlockCancel = null;
    _criticalModalService = criticalModalService;
    final previousFeatureService = _featureService;
    _featureService = featureService;

    final previousBranchFilterService = _branchFilterService;
    _branchFilterService = branchFilterService;

    // Clean up any existing listener
    if (_scopeListener != null) {
      scopeService.removeListener(_scopeListener!);
    }
    if (_featureListener != null && previousFeatureService != null) {
      previousFeatureService.removeListener(_featureListener!);
    }
    if (_branchFilterListener != null && previousBranchFilterService != null) {
      previousBranchFilterService.removeListener(_branchFilterListener!);
    }

    // ── NEW: Listen for branch changes
    _scopeListener = () => _onScopeChanged(scopeService);
    scopeService.addListener(_scopeListener!);
    if (featureService != null) {
      _featureListener = () => _onFeatureChanged(scopeService);
      featureService.addListener(_featureListener!);
    } else {
      _featureListener = null;
    }

    if (branchFilterService != null) {
      _branchFilterListener = () => _onBranchFilterChanged(scopeService);
      branchFilterService.addListener(_branchFilterListener!);
    } else {
      _branchFilterListener = null;
    }

    // START FIX: Ensure listener starts smoothly on init
    debugPrint('🚀 OrderNotificationService: Initializing listeners...');
    _scheduleBackupListenerRestart(scopeService);

    debugPrint('✅ OrderNotificationService initialized with navigator key');
  }

  void _scheduleBackupListenerRestart(UserScopeService scopeService) {
    _backupRestartDebounceTimer?.cancel();
    _backupRestartDebounceTimer =
        Timer(const Duration(milliseconds: 150), () {
      if (!_isDisposed) {
        _startBackupListener(scopeService);
      }
    });
  }

  void _onBranchFilterChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    debugPrint("🔄 Branch filter changed, restarting listener...");
    _scheduleBackupListenerRestart(scopeService);
  }

  /// ✅ NEW: Handle scope changes (e.g., branch reassignment)
  void _onScopeChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;

    // Check if branchIds actually changed
    final currentBranchIds = scopeService.branchIds;
    final branchesChanged = !_listEquals(currentBranchIds, _lastKnownBranchIds);

    if (branchesChanged) {
      debugPrint(
          "🔄 Branch IDs changed: $_lastKnownBranchIds → $currentBranchIds");
      _lastKnownBranchIds = List.from(currentBranchIds);

      // Restart the backup listener with new branches
      _scheduleBackupListenerRestart(scopeService);
    }
  }

  void _onFeatureChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    final enabled = _orderAlertsEnabled(scopeService);
    if (_lastOrderAlertsEnabled == enabled) return;
    _scheduleBackupListenerRestart(scopeService);
  }

  bool _orderAlertsEnabled(UserScopeService scopeService) {
    final features = _featureService;
    if (features == null || !features.isReadyForUi) return false;
    return FeatureAccessMatrix.forTab(AppTab.pos).allowsOperational(features) ||
        FeatureAccessMatrix.forTab(AppTab.orders).allowsOperational(features);
  }

  /// Compare two lists for equality
  bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final sortedA = List<String>.from(a)..sort();
    final sortedB = List<String>.from(b)..sort();
    for (int i = 0; i < sortedA.length; i++) {
      if (sortedA[i] != sortedB[i]) return false;
    }
    return true;
  }

  bool _isDisposed = false;

  /// Clean up listeners when service is disposed
  @override
  void dispose() {
    _isDisposed = true;
    reset();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  /// ✅ NEW: Reset all session-specific state and listeners
  void reset() {
    debugPrint("🧹 Resetting OrderNotificationService...");
    for (final sub in _backupSubscriptions) {
      sub.cancel();
    }
    _backupSubscriptions.clear();
    _aggregatorConfigSubscription?.cancel();
    _aggregatorConfigSubscription = null;
    _aggregatorConfigs = const [];
    if (_scopeService != null && _scopeListener != null) {
      _scopeService!.removeListener(_scopeListener!);
    }
    if (_featureService != null && _featureListener != null) {
      _featureService!.removeListener(_featureListener!);
    }
    if (_branchFilterService != null && _branchFilterListener != null) {
      _branchFilterService!.removeListener(_branchFilterListener!);
    }
    _scopeListener = null;
    _featureListener = null;
    _branchFilterListener = null;
    _scopeService = null;
    _featureService = null;
    _branchFilterService = null;
    _criticalModalService = null;
    _criticalUnlockCancel?.call();
    _criticalUnlockCancel = null;
    _lastKnownBranchIds = [];
    _lastOrderAlertsEnabled = null;
    _orderQueue.clear();
    for (final timer in _activePosTimers.values) {
      timer.cancel();
    }
    _activePosTimers.clear();
    _backupRestartDebounceTimer?.cancel();
    _backupRestartDebounceTimer = null;
    _currentOrderId = null;
    _isDialogOpen = false;
    _isProcessingQueue = false; // ✅ reset mutex
    // Clear init-guard so post-reset re-init is never blocked
    _lastInitKey = null;
    _lastInitScopeId = null;
    notifyListeners();
  }

  void _startAggregatorConfigListener() {
    if (_isDisposed) return;
    _aggregatorConfigSubscription?.cancel();
    _aggregatorConfigSubscription =
        AggregatorService().streamConfigs().listen((configs) {
      if (_isDisposed) return;
      _aggregatorConfigs = configs;
    }, onError: (error) {
      debugPrint('⚠️ Aggregator config listener error: $error');
    });
  }

  Future<List<AggregatorConfig>> _getAggregatorConfigs() async {
    if (_aggregatorConfigs.isNotEmpty) return _aggregatorConfigs;
    _aggregatorConfigs = await AggregatorService().getConfigsOnce();
    return _aggregatorConfigs;
  }

  bool _isAlertPendingStatus(String? status) {
    final normalized = (status ?? '').toLowerCase().trim().replaceAll('-', '_');
    return _alertStatuses.contains(normalized);
  }

  bool _isQrTableOrder(Map<String, dynamic> data) {
    String normalize(dynamic value) => (value ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    return normalize(data['orderSource']) == 'qr_table' ||
        normalize(data['Order_source']) == 'qr_table' ||
        normalize(data['source']) == 'qr_table' ||
        data['qrSessionId'] != null;
  }

  static List<String> _branchIdsFromOrderData(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    if (raw is Iterable) {
      return raw
          .map((value) => value.toString().trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }
    final legacy = data['branchId']?.toString().trim();
    return legacy == null || legacy.isEmpty ? const [] : <String>[legacy];
  }

  void _startBackupListener(UserScopeService scopeService) {
    // Cancel all existing backup subscriptions
    for (final sub in _backupSubscriptions) {
      sub.cancel();
    }
    _backupSubscriptions.clear();
    _orderQueue.clear();

    _lastOrderAlertsEnabled = _orderAlertsEnabled(scopeService);
    if (_lastOrderAlertsEnabled != true) {
      _aggregatorConfigSubscription?.cancel();
      _aggregatorConfigSubscription = null;
      _aggregatorConfigs = const [];
      if (_isDialogOpen) {
        final context = _navigatorKey?.currentContext;
        if (context != null && context.mounted) {
          Navigator.of(context, rootNavigator: true).maybePop();
        }
      }
      _isDialogOpen = false;
      _isProcessingQueue = false;
      _currentOrderId = null;
      notifyListeners();
      return;
    }

    _startAggregatorConfigListener();

    try {
      final branchFilter = _branchFilterService;
      final branchIds = branchFilter != null
          ? branchFilter.getFilterBranchIds(scopeService.branchIds)
          : scopeService.branchIds;
      final bool isSuperAdmin = scopeService.isSuperAdmin;

      if (branchIds.isEmpty) {
        if (isSuperAdmin) {
          debugPrint(
              "👑 OrderNotificationService: SuperAdmin detected with no branch restriction. Listening to ALL orders.");
          _backupSubscriptions.add(FirebaseFirestore.instance
              .collection('Orders')
              .where('status', whereIn: _alertStatuses)
              .orderBy('timestamp', descending: true)
              .limit(100)
              .snapshots()
              .listen((s) => _handleOrderSnapshot(s, scopeService),
                  onError: (error) =>
                      debugPrint("⚠️ Order backup listener error: $error")));
          return;
        } else {
          debugPrint(
              "⚠️ OrderNotificationService: No branch IDs in scope, skipping backup listener.");
          return;
        }
      }

      debugPrint(
          "📡 OrderNotificationService: Starting backup listener for branches: $branchIds");

      // Firestore array-contains-any is limited to 10 items.
      for (var i = 0; i < branchIds.length; i += 10) {
        final chunk = branchIds.sublist(
            i, i + 10 > branchIds.length ? branchIds.length : i + 10);
        _backupSubscriptions.add(FirebaseFirestore.instance
            .collection('Orders')
            .where('branchIds', arrayContainsAny: chunk)
            .where('status', whereIn: _alertStatuses)
            .orderBy('timestamp', descending: true)
            .limit(100)
            .snapshots()
            .listen((s) => _handleOrderSnapshot(s, scopeService),
                onError: (error) =>
                    debugPrint("⚠️ Order backup listener error: $error")));
      }
    } catch (e) {
      debugPrint(
          "❌ OrderNotificationService: Failed to start backup listener: $e");
    }
  }

  void _handleOrderSnapshot(
      QuerySnapshot snapshot, UserScopeService scopeService) {
    if (_isDisposed) return;
    for (var change in snapshot.docChanges) {
      if (change.type == DocumentChangeType.added) {
        final String orderId = change.doc.id;

        // ✅ Age check: ignore orders older than 12 hours (ghost orders)
        try {
          final Timestamp? ts = change.doc['timestamp'] as Timestamp?;
          if (ts != null) {
            final Duration diff = DateTime.now().difference(ts.toDate());
            if (diff.inHours > 12) {
              debugPrint(
                  "👻 Ghost order skipped: $orderId (${diff.inHours}h old)");
              continue;
            }
          }
        } catch (e) {
          debugPrint("⚠️ Date parse error: $e");
        }

        // ✅ Seen-ID guard: never re-queue an order we already processed
        if (_seenOrderIds.contains(orderId)) continue;

        if (orderId != _currentOrderId && !_orderQueue.contains(orderId)) {
          // ✅ Mark seen without queuing/alerting while THIS device runs Kiosk.
          if (_isCustomerKioskActive) {
            if (_seenOrderIds.length >= _maxSeenIds) {
              _seenOrderIds.remove(_seenOrderIds.first);
            }
            _seenOrderIds.add(orderId);
            continue;
          }
          debugPrint("📥 Backup Listener queuing order: $orderId");
          // ✅ Evict oldest IDs when cap is reached
          if (_seenOrderIds.length >= _maxSeenIds) {
            _seenOrderIds.remove(_seenOrderIds.first);
          }
          _seenOrderIds.add(orderId);
          _orderQueue.add(orderId);
          _processOrderQueue(scopeService);
        }
      }
    }
  }

  void handleFCMOrder(Map<String, dynamic> data, UserScopeService scope) {
    if (_isDisposed) return;
    if (_isCustomerKioskActive) {
      final skippedId = data['orderId']?.toString() ??
          data['id']?.toString() ??
          data['order_id']?.toString();
      if (skippedId != null && skippedId.isNotEmpty) {
        if (_seenOrderIds.length >= _maxSeenIds) {
          _seenOrderIds.remove(_seenOrderIds.first);
        }
        _seenOrderIds.add(skippedId);
      }
      _orderQueue.clear();
      return;
    }
    if (!_orderAlertsEnabled(scope)) {
      debugPrint("⏭️ FCM order ignored because order alerts are disabled.");
      return;
    }
    // Robustly extract orderId from data payload
    final String? orderId = data['orderId']?.toString() ??
        data['id']?.toString() ??
        data['order_id']?.toString();

    if (orderId == null) {
      debugPrint("⚠️ FCM Message received but no orderId found in data: $data");
      return;
    }

    debugPrint("🔔 FCM Order received: $orderId");
    if (_seenOrderIds.contains(orderId)) {
      debugPrint("⏭️ FCM Order $orderId already seen, skipping.");
      return;
    }

    if (_seenOrderIds.length >= _maxSeenIds) {
      _seenOrderIds.remove(_seenOrderIds.first);
    }
    _seenOrderIds.add(orderId);
    _orderQueue.add(orderId);
    _processOrderQueue(scope);
  }

  void _processOrderQueue(UserScopeService scopeService) async {
    if (_isDisposed) return;
    if (_isCustomerKioskActive) {
      _orderQueue.clear();
      return;
    }
    // ✅ Mutex: prevent concurrent queue processing (race condition fix)
    if (_isDialogOpen || _orderQueue.isEmpty || _isProcessingQueue) return;
    if (!_orderAlertsEnabled(scopeService)) {
      _orderQueue.clear();
      return;
    }
    if (_deferOrderQueueForCriticalModal(scopeService)) return;
    _isProcessingQueue = true;

    final String nextOrderId = _orderQueue.removeFirst();

    try {
      // ✅ Check if order is still pending before showing popup (skip if already handled)
      // Web connections can be slower — use a generous timeout to avoid false skips.
      final orderSnap = await FirebaseFirestore.instance
          .collection('Orders')
          .doc(nextOrderId)
          .get()
          .timeout(const Duration(seconds: 15));

      if (orderSnap.exists) {
        final data = orderSnap.data() as Map<String, dynamic>;
        final status = data['status']?.toString() ?? '';

        // ✅ Skip if already handled by another user while in queue
        if (!_isAlertPendingStatus(status)) {
          debugPrint("⏭️ Skipping order $nextOrderId — already $status");
          _isProcessingQueue = false;
          _processOrderQueue(scopeService);
          return;
        }

        // Branch filter check
        final branchFilter = _branchFilterService;
        if (branchFilter != null) {
          final filterBranchIds = branchFilter.getFilterBranchIds(scopeService.branchIds);
          final orderBranchIds = _branchIdsFromOrderData(data);
          if (orderBranchIds.isNotEmpty &&
              !orderBranchIds.any((b) => filterBranchIds.contains(b))) {
            debugPrint("⏭️ Skipping order $nextOrderId — branch not in active filters");
            _isProcessingQueue = false;
            _processOrderQueue(scopeService);
            return;
          }
        }

        // Unpaid kiosk orders stay strictly pending until the cashier takes
        // payment and releases them to preparing — never trigger the kitchen
        // accept/auto-accept popup or timer.
        if (PosOrderLifecycle.isUnpaidKioskOrder(data) ||
            PosOrderLifecycle.isKioskOrder(data)) {
          debugPrint(
              "⏭️ Skipping kitchen auto-accept popup for kiosk order $nextOrderId (managed at cashier POS).");
          _isProcessingQueue = false;
          _processOrderQueue(scopeService);
          return;
        }

        final configs = await _getAggregatorConfigs();
        final String source = AggregatorService.sourceFromOrder(data);
        final bool isAggregator = AggregatorService.isAggregatorOrderData(
          data,
          configs: configs,
        );
        final bool isQrOrder = _isQrTableOrder(data);
        final bool showPopup = isQrOrder || isAggregator
            ? true
            : ((data['showPopupAlert'] as bool?) ?? (source != 'pos'));

        if (!showPopup) {
          debugPrint(
              "🚫 Skipping popup for order $nextOrderId (Source: $source)");
          _startPosAutoAcceptTimer(nextOrderId, orderData: data);
          _isProcessingQueue = false;
          _processOrderQueue(scopeService);
          return;
        }
      } else {
        // Order document doesn't exist — skip silently
        debugPrint("⚠️ Order $nextOrderId not found in Firestore, skipping.");
        _isProcessingQueue = false;
        _processOrderQueue(scopeService);
        return;
      }
    } catch (e) {
      debugPrint("⚠️ Error pre-checking order $nextOrderId: $e");
      // On error, still show the dialog — let it handle the error state
    }

    _isProcessingQueue = false;
    _showRobustOrderDialog(nextOrderId, scopeService);
  }

  bool _deferOrderQueueForCriticalModal(UserScopeService scopeService) {
    final critical = _criticalModalService;
    if (critical == null || !critical.blocksOperationalPopups) return false;
    _criticalUnlockCancel ??= critical.runAfterUnblocked(() {
      _criticalUnlockCancel = null;
      final latestScope = _scopeService ?? scopeService;
      _processOrderQueue(latestScope);
    });
    debugPrint('⏸️ New-order popup queued until critical POS flow finishes.');
    return true;
  }

  void _startPosAutoAcceptTimer(
    String orderId, {
    Map<String, dynamic>? orderData,
  }) {
    if (_isDisposed) return;
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return;

    if (orderData != null) {
      final status = (orderData['status'] ?? '').toString().trim().toLowerCase();
      if (status.isNotEmpty && status != AppConstants.statusPending) {
        return;
      }
      if (orderData['autoAcceptEnabled'] == false ||
          PosOrderLifecycle.isKioskOrder(orderData) ||
          PosOrderLifecycle.isUnpaidKioskOrder(orderData)) {
        return;
      }
    }

    // Guard: never start a second timer for the same order (stream rebuilds
    // can call this method multiple times for the same orderId).
    if (_activePosTimers.containsKey(cleanId)) {
      debugPrint("⏭️ Auto-accept timer already running for POS order $cleanId — skipping duplicate");
      return;
    }

    Duration delay = const Duration(seconds: 15);
    if (orderData != null) {
      final remaining = PosOrderLifecycle.kitchenResponseTimeRemaining(orderData);
      if (remaining != null) {
        delay = remaining < const Duration(seconds: 1)
            ? const Duration(seconds: 1)
            : (remaining > const Duration(minutes: 15)
                ? const Duration(minutes: 15)
                : remaining);
      }
    }
    debugPrint("⏳ Starting ${delay.inSeconds}s auto-accept timer for POS order $cleanId");
    final timer = Timer(delay, () async {
      _activePosTimers.remove(cleanId);
      if (_isDisposed) return;
      try {
        final doc = await FirebaseFirestore.instance
            .collection('Orders')
            .doc(cleanId)
            .get();
        if (!doc.exists) return;
        final data = doc.data();
        if (data == null) return;
        final status = data['status']?.toString() ?? '';
        final decision = data['kitchenDecisionStatus']?.toString() ?? '';

        // Hard guard: kiosk orders must never auto-accept from pending to preparing.
        if (PosOrderLifecycle.isKioskOrder(data) ||
            PosOrderLifecycle.isUnpaidKioskOrder(data) ||
            data['autoAcceptEnabled'] == false) {
          debugPrint(
              "⏭️ Skipping auto-accept timer for kiosk order $cleanId");
          return;
        }

        if (status == AppConstants.statusPending && decision == PosOrderLifecycle.kitchenDecisionPending) {
          final scope = _scopeService;
          final actor = scope != null
              ? PosMutationActor.current(
                  fallbackId: scope.userIdentifier.isNotEmpty
                      ? scope.userIdentifier
                      : (scope.userEmail.isNotEmpty ? scope.userEmail : 'system'),
                  role: scope.role,
                  branchIds: scope.branchIds,
                )
              : PosMutationActor.current(fallbackId: 'system');

          final operationId = 'kds_auto_accept_${cleanId}_${DateTime.now().microsecondsSinceEpoch}';

          await PosFirestoreMutationService.instance.transitionOrder(
            orderId: cleanId,
            action: AppConstants.statusPreparing,
            operationId: operationId,
            actor: actor,
            isAutoAccepted: true,
          );
          debugPrint("✅ Auto-accepted POS order $cleanId after 15s");
          unawaited(_printAcceptedOrderSafely(cleanId));
        } else {
          debugPrint("ℹ️ POS order $cleanId was already handled (status: $status, decision: $decision)");
        }
      } catch (e) {
        debugPrint("❌ Failed to auto-accept POS order $cleanId: $e");
      }
    });
    _activePosTimers[cleanId] = timer;
  }

  Future<void> _printAcceptedOrderSafely(String orderId) async {
    try {
      // Let the popup close and the accepted status settle first. Printing is a
      // convenience, not part of the critical accept transaction.
      await Future.delayed(const Duration(milliseconds: 600));
      final orderDoc = await FirebaseFirestore.instance
          .collection('Orders')
          .doc(orderId)
          .get()
          .timeout(const Duration(seconds: 8));
      if (!orderDoc.exists) return;

      var printContext = _navigatorKey?.currentContext;
      if (printContext == null || !printContext.mounted) {
        await Future.delayed(const Duration(milliseconds: 500));
        printContext = _navigatorKey?.currentContext;
      }
      if (printContext == null || !printContext.mounted) {
        debugPrint("⚠️ [OrderNotificationService] Cannot auto-print KOT: navigator context not mounted");
        return;
      }

      final config = PrinterConfigService.instance;
      // 1. Auto-print KOT to Kitchen Printer (defaults to true)
      if (config.autoPrintKotOnAccept) {
        final round = (orderDoc.data()?['addOnRound'] as num?)?.toInt() ?? 1;
        if (PrintingService.hasRecentlyPrintedKot(orderId, round: round)) {
          debugPrint("🖨️ [OrderNotificationService] Skipping duplicate auto-print KOT for $orderId (already printed recently)");
        } else {
          debugPrint("🖨️ [OrderNotificationService] Auto-printing KOT for accepted order $orderId");
          await PrintingService.printKOT(printContext, orderDoc, targetRound: round)
              .timeout(const Duration(seconds: 25));
          debugPrint("✅ Auto-printed KOT for accepted order $orderId");
        }
      }

      // 2. Auto-print Receipt to Receipt Printer (defaults to false on accept, only if explicitly enabled)
      if (config.autoPrintReceiptOnAccept) {
        // Re-check context after the KOT print await — it may have become
        // unmounted while we were waiting (BuildContext async-gap safety).
        final receiptContext = _navigatorKey?.currentContext;
        if (receiptContext == null || !receiptContext.mounted) {
          debugPrint("⚠️ [OrderNotificationService] Cannot auto-print Receipt: navigator context not mounted after KOT print");
          return;
        }
        debugPrint("🖨️ [OrderNotificationService] Auto-printing Receipt for accepted order $orderId");
        await PrintingService.printReceipt(receiptContext, orderDoc)
            .timeout(const Duration(seconds: 25));
        debugPrint("✅ Auto-printed Receipt for accepted order $orderId");
      }
    } catch (printError) {
      debugPrint("⚠️ Accepted order print skipped safely: $printError");
    }
  }

  void _showRobustOrderDialog(String orderId, UserScopeService scopeService,
      {int retryCount = 0}) {
    if (_isDisposed) return;
    if (_deferOrderQueueForCriticalModal(scopeService)) {
      if (!_orderQueue.contains(orderId)) {
        _orderQueue.addFirst(orderId);
      }
      return;
    }

    final context = _navigatorKey?.currentContext;

    // ✅ Context null-safety: retry once after 800ms if context isn't ready
    if (context == null || !context.mounted) {
      if (retryCount < 2) {
        debugPrint(
            "⏳ Navigator context unavailable for order $orderId, retrying (attempt ${retryCount + 1})...");
        Future.delayed(const Duration(milliseconds: 800), () {
          _showRobustOrderDialog(orderId, scopeService,
              retryCount: retryCount + 1);
        });
      } else {
        debugPrint(
            "❌ Dropping order $orderId — navigator context permanently unavailable after retries");
        // Remove from seen so FCM can retry via another channel
        _seenOrderIds.remove(orderId);
        _isDialogOpen = false;
        _currentOrderId = null;
        _processOrderQueue(scopeService);
      }
      return;
    }

    if (context.mounted) {
      _isDialogOpen = true;
      _currentOrderId = orderId;

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          return NewOrderDialog(
            orderId: orderId,
            scopeService: scopeService,
            aggregatorConfigs: _aggregatorConfigs,
            playSound: _playSound,
            vibrate: _vibrate,
            pendingQueueCount: _orderQueue.length,
            onClose: () {
              _isDialogOpen = false;
              _currentOrderId = null;
              Future.delayed(const Duration(milliseconds: 300), () {
                _processOrderQueue(scopeService);
              });
            },
            onAccept: () async {
              try {
                final scope = scopeService;
                final actor = PosMutationActor.current(
                  fallbackId: scope.userIdentifier.isNotEmpty
                      ? scope.userIdentifier
                      : (scope.userEmail.isNotEmpty ? scope.userEmail : 'system'),
                  role: scope.role,
                  branchIds: scope.branchIds,
                );
                final operationId = 'kds_accept_${orderId}_${DateTime.now().microsecondsSinceEpoch}';
                await PosFirestoreMutationService.instance.transitionOrder(
                  orderId: orderId,
                  action: AppConstants.statusPreparing,
                  operationId: operationId,
                  actor: actor,
                );

                // Auto-print is deliberately detached from the accept path. A
                // printer/plugin/browser issue must never block or blank the app.
                unawaited(_printAcceptedOrderSafely(orderId));
              } catch (e) {
                debugPrint("❌ CRITICAL: Failed to accept order $orderId: $e");
                if (context.mounted) {
                  String msg = e.toString().contains("MissingPluginException")
                      ? "Plugin error: Please restart the app completely."
                      : e.toString().replaceAll("Exception:", "").trim();
                  final messenger = ScaffoldMessenger.maybeOf(context);
                  messenger?.showSnackBar(
                    SnackBar(content: Text(msg), backgroundColor: Colors.red),
                  );
                }
                rethrow;
              }
            },
            onReject: (reason) async {
              try {
                final scope = scopeService;
                final actor = PosMutationActor.current(
                  fallbackId: scope.userIdentifier.isNotEmpty
                      ? scope.userIdentifier
                      : (scope.userEmail.isNotEmpty ? scope.userEmail : 'system'),
                  role: scope.role,
                  branchIds: scope.branchIds,
                );
                final operationId = 'kds_reject_${orderId}_${DateTime.now().microsecondsSinceEpoch}';
                await PosFirestoreMutationService.instance.transitionOrder(
                  orderId: orderId,
                  action: '__kds_reject_pending__',
                  reason: reason,
                  operationId: operationId,
                  actor: actor,
                );
              } catch (e) {
                debugPrint("❌ Failed to reject order: $e");
                if (context.mounted) {
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(
                        content: const Text('Could not reject order. Please try again.'),
                        backgroundColor: Colors.red),
                  );
                }
              }
            },
            // ✅ AUTO-ACCEPT LOGIC with 15s timeout + status check
            onAutoAccept: () async {
              try {
                debugPrint(
                    "⏳ Timer expired. Attempting to Auto-Accept order $orderId...");
                final snap = await FirebaseFirestore.instance
                    .collection('Orders')
                    .doc(orderId)
                    .get();
                final currentData = snap.data();
                if (currentData != null &&
                    (PosOrderLifecycle.isKioskOrder(currentData) ||
                        PosOrderLifecycle.isUnpaidKioskOrder(currentData) ||
                        currentData['autoAcceptEnabled'] == false)) {
                  debugPrint(
                      "⏭️ Refusing auto-accept for kiosk order $orderId — awaits cashier.");
                  return;
                }
                final scope = scopeService;
                final actor = PosMutationActor.current(
                  fallbackId: scope.userIdentifier.isNotEmpty
                      ? scope.userIdentifier
                      : (scope.userEmail.isNotEmpty ? scope.userEmail : 'system'),
                  role: scope.role,
                  branchIds: scope.branchIds,
                );
                final operationId = 'kds_auto_accept_${orderId}_${DateTime.now().microsecondsSinceEpoch}';

                await PosFirestoreMutationService.instance.transitionOrder(
                  orderId: orderId,
                  action: AppConstants.statusPreparing,
                  operationId: operationId,
                  actor: actor,
                  isAutoAccepted: true,
                );
                debugPrint("✅ Auto-accepted order $orderId");
                unawaited(_printAcceptedOrderSafely(orderId));
              } catch (e) {
                debugPrint("❌ Auto-accept failed: $e");
              }
            },
          );
        },
      ).then((_) {
        _isDialogOpen = false;
        _currentOrderId = null;
        _processOrderQueue(scopeService);
      });
    }
  }

  /// ✅ Expose pending queue count for badge display in the dialog
  int get pendingQueueCount => _orderQueue.length;
}

class NewOrderDialog extends StatefulWidget {
  final String orderId;
  final UserScopeService scopeService;
  final List<AggregatorConfig> aggregatorConfigs;
  final bool playSound;
  final bool vibrate;
  final int pendingQueueCount; // ✅ how many more orders are waiting
  final Future<void> Function() onAccept;
  final Function(String) onReject;
  final VoidCallback onAutoAccept;
  final VoidCallback onClose;

  const NewOrderDialog({
    super.key,
    required this.orderId,
    required this.scopeService,
    this.aggregatorConfigs = const [],
    required this.playSound,
    required this.vibrate,
    this.pendingQueueCount = 0,
    required this.onAccept,
    required this.onReject,
    required this.onAutoAccept,
    required this.onClose,
  });

  @override
  NewOrderDialogState createState() => NewOrderDialogState();
}

class NewOrderDialogState extends State<NewOrderDialog>
    with WidgetsBindingObserver {
  Timer? _timer;
  Timer? _vibrationTimer;
  Timer? _loadTimeoutTimer; // ✅ NEW: guards against infinite load
  int _countdown = 60;
  bool _isStale = false;

  final AudioPlayer _player = AudioPlayer();
  bool _isAudioPlaying = false;
  bool _isProcessing = false;
  bool _isClosing = false;
  Route<dynamic>? _dialogRoute;
  int _streamErrorCount = 0; // ✅ NEW: max retries on stream error

  Map<String, dynamic>? _orderData;
  bool _isLoading = true;
  bool _hasError = false; // ✅ NEW: separate error flag
  String? _errorMessage;
  int _autoDismissCountdown = 3; // ✅ NEW: shows countdown before dismiss
  bool _canPop = false; // ✅ NEW: allows programmatic popping of PopScope

  String get orderNumber =>
      _orderData?['dailyOrderNumber']?.toString() ?? '---';
  String get customerName => _orderData?['customerName']?.toString() ?? 'Guest';
  String get orderType => _orderData?['Order_type']?.toString() ?? 'Delivery';

  String get address {
    try {
      return OrderAddressFormatter.fromOrder(_orderData, emptyFallback: 'N/A');
    } catch (e) {
      debugPrint('⚠️ Failed to parse order address: $e');
    }
    return 'N/A';
  }

  String get sourcePlatform {
    final data = _orderData;
    if (data != null &&
        AggregatorService.isAggregatorOrderData(
          data,
          configs: widget.aggregatorConfigs,
        )) {
      final label = AggregatorService.displayNameForSource(
        AggregatorService.sourceFromOrder(data),
        configs: widget.aggregatorConfigs,
        orderData: data,
      ).toUpperCase();
      return label.isEmpty ? 'APP' : label;
    }
    final src = data?['source']?.toString().toUpperCase() ?? 'APP';
    return src.isEmpty ? 'APP' : src;
  }

  List<Map<String, dynamic>> get items {
    try {
      final list = _orderData?['items'];
      if (list is List) {
        return list.map((item) {
          final itemMap = Map<String, dynamic>.from(item as Map);
          return {
            'name': itemMap['name']?.toString() ?? 'Item',
            'qty': int.tryParse(itemMap['quantity']?.toString() ?? '1') ?? 1,
            'price':
                double.tryParse(itemMap['price']?.toString() ?? '0') ?? 0.0,
            'discountedPrice': itemMap['discountedPrice'],
            'finalPrice': itemMap['finalPrice'],
          };
        }).toList();
      }
    } catch (e) {
      debugPrint("Error parsing items: $e");
    }
    return [];
  }

  double get totalAmount =>
      double.tryParse(_orderData?['totalAmount']?.toString() ?? '0') ?? 0.0;

  double get subTotal {
    double sum = 0;
    for (var item in items) {
      double price = double.tryParse(item['price']?.toString() ?? '0') ?? 0.0;
      int qty = item['qty'] as int? ?? 0;
      sum += price * qty;
    }
    return sum;
  }

  double get discountTotal {
    double totalD = 0;
    for (var item in items) {
      final double price =
          double.tryParse(item['price']?.toString() ?? '0') ?? 0.0;
      final double? dPrice =
          (item['discountedPrice'] ?? item['finalPrice']) != null
              ? double.tryParse(
                  (item['discountedPrice'] ?? item['finalPrice']).toString())
              : null;

      if (dPrice != null && dPrice < price) {
        int qty = item['qty'] as int? ?? 0;
        totalD += (price - dPrice) * qty;
      }
    }
    return totalD;
  }

  double get deliveryFee =>
      double.tryParse(
          (_orderData?['riderPaymentAmount'] ?? _orderData?['deliveryFee'])
                  ?.toString() ??
              '0') ??
      0.0;
  String get specialInstructions =>
      _orderData?['specialInstructions']?.toString() ?? '';

  StreamSubscription? _orderSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startListeningToOrder();
    // ✅ NEW: 8-second timeout — if Firestore hasn't responded, show error
    _loadTimeoutTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && _isLoading && !_hasError) {
        debugPrint("⏰ Order ${widget.orderId} load timed out after 8s");
        _triggerError(
            "Order details are taking too long to load. Check your connection.");
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dialogRoute ??= ModalRoute.of(context);
  }

  void _startListeningToOrder() {
    _orderSubscription?.cancel();
    _orderSubscription = FirebaseFirestore.instance
        .collection('Orders')
        .doc(widget.orderId)
        .snapshots()
        .listen((snapshot) {
      if (!mounted) return;

      if (!snapshot.exists) {
        _triggerError("Order not found — it may have been deleted.");
        return;
      }

      final data = snapshot.data();
      if (data == null) return;
      data['orderId'] = widget.orderId;

      // Access control
      if (!_isUserAuthorized(data)) {
        _safePop();
        return;
      }

      final status = (data['status'] as String? ?? '').toLowerCase();

      // ✅ Order was accepted/cancelled by someone else — close gracefully
      if (status != 'pending' &&
          status != 'placed' &&
          status != 'new') {
        if (!_isClosing) {
          _isClosing = true;
          _loadTimeoutTimer?.cancel();
          _stopAlarm();
          final acceptedBy = data['acceptedBy'] as String? ?? 'another user';
          final friendlyStatus =
              status == 'cancelled' ? 'cancelled' : 'accepted';
          if (mounted) {
            _showSafeSnackBar(
              Row(
                children: [
                  const Icon(Icons.info_outline, color: Colors.white, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Order $friendlyStatus by $acceptedBy')),
                ],
              ),
              backgroundColor: Colors.blue.shade700,
            );
            _safePop();
          }
        }
        return;
      }

      // ✅ Data loaded — cancel load timeout, update UI
      _loadTimeoutTimer?.cancel();
      _streamErrorCount = 0;
      setState(() {
        _orderData = data;
        _isLoading = false;
        _hasError = false;
        _errorMessage = null;
      });

      if (_timer == null) {
        _initializeCountdown();
        startTimer();
        _startAlarm();
      }
    }, onError: (e) {
      debugPrint("❌ Order stream error (attempt $_streamErrorCount): $e");
      _streamErrorCount++;
      if (_streamErrorCount >= 3) {
        _triggerError("Lost connection to order. Please check your network.");
      } else {
        // Retry after brief delay
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted && !_hasError) _startListeningToOrder();
        });
      }
    });
  }

  bool _isUserAuthorized(Map<String, dynamic> data) {
    // ✅ SuperAdmins always see all orders regardless of branchIds
    if (widget.scopeService.isSuperAdmin) return true;

    final orderBranchIds = data['branchIds'];
    if (orderBranchIds is List && orderBranchIds.isNotEmpty) {
      return orderBranchIds
          .any((id) => widget.scopeService.branchIds.contains(id.toString()));
    }

    // If no branchIds on the order, allow all authenticated users to see it
    return true;
  }

  /// ✅ FIXED: Proper error state — separate from loading state
  void _triggerError(String msg) {
    if (!mounted || _isClosing) return;
    _isClosing = true;
    _loadTimeoutTimer?.cancel();
    _stopAlarm();
    _orderSubscription?.cancel();
    setState(() {
      _isLoading = false;
      _hasError = true;
      _errorMessage = msg;
      _autoDismissCountdown = 4;
    });
    // Count down 4→0 then pop
    Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_autoDismissCountdown <= 1) {
        t.cancel();
        _safePop();
      } else {
        setState(() => _autoDismissCountdown--);
      }
    });
  }

  void _safePop() {
    if (mounted) {
      setState(() => _canPop = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        try {
          final navigator = Navigator.maybeOf(context);
          final route = _dialogRoute;
          if (navigator == null || route == null) return;
          if (route.isCurrent && navigator.canPop()) {
            navigator.pop();
          } else if (route.isActive) {
            navigator.removeRoute(route);
          }
        } catch (e) {
          debugPrint('⚠️ Failed to close new-order dialog safely: $e');
        }
      });
    }
  }

  void _showSafeSnackBar(
    Widget content, {
    required Color backgroundColor,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!mounted) return;
    try {
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: content,
            backgroundColor: backgroundColor,
            duration: duration,
          ),
        );
    } catch (e) {
      debugPrint('⚠️ Failed to show order popup snackbar: $e');
    }
  }

  void _initializeCountdown() {
    if (_orderData == null) return;
    try {
      dynamic timestamp = _orderData!['timestamp'];
      DateTime? orderTime;

      if (timestamp is Timestamp) {
        orderTime = timestamp.toDate();
      } else if (timestamp is String) {
        orderTime = DateTime.tryParse(timestamp);
      } else if (timestamp is int) {
        orderTime = DateTime.fromMillisecondsSinceEpoch(timestamp);
      }

      if (orderTime != null) {
        final now = DateTime.now();
        final elapsedSeconds =
            now.difference(orderTime).inSeconds.clamp(0, 1 << 31).toInt();

        if (elapsedSeconds > 300) {
          _isStale = true;
          _countdown = 0;
        } else {
          _isStale = false;
          final remaining = 60 - elapsedSeconds;
          _countdown = remaining.clamp(0, 60).toInt();
        }
      }
    } catch (e) {
      debugPrint("Error initializing countdown: $e");
      _isStale = false;
      _countdown = 60;
    }
  }

  Future<void> _startAlarm() async {
    if (widget.playSound) {
      try {
        await _player.setReleaseMode(ReleaseMode.loop);
        await _player.play(AssetSource('notification.mp3'));
        _isAudioPlaying = true;
      } catch (e) {
        debugPrint("Audio Error: $e");
      }
    }

    if (widget.vibrate) {
      try {
        final hasVibrator = await Vibration.hasVibrator();
        if (hasVibrator) {
          _vibrationTimer?.cancel();
          _vibrationTimer =
              Timer.periodic(const Duration(seconds: 3), (timer) async {
            try {
              await Vibration.vibrate(pattern: [500, 1000, 500, 1000]);
            } catch (e) {
              debugPrint("⚠️ Periodic vibration error: $e");
              timer.cancel();
            }
          });
          // Initial vibration
          await Vibration.vibrate(pattern: [500, 1000, 500, 1000]);
        }
      } catch (e) {
        debugPrint("Vibration Error: $e");
      }
    }
  }

  Future<void> _stopAlarm() async {
    try {
      if (_isAudioPlaying) {
        await _player.stop();
        await _player.release();
        _isAudioPlaying = false;
      }
      _vibrationTimer?.cancel();
      _vibrationTimer = null;
      try {
        await Vibration.cancel();
      } catch (e) {
        debugPrint("Vibration Cancel Error: $e");
      }
    } catch (e) {
      debugPrint("Stop Audio Error: $e");
    }
  }

  void startTimer() {
    _timer?.cancel();
    _timer = null;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_countdown <= 0) {
        timer.cancel();
        _timer = null;
        if (_isStale) {
          _stopAlarm();
        } else {
          _handleAutoAction();
        }
      } else {
        if (mounted) setState(() => _countdown--);
      }
    });
  }

  void _handleAutoAction() {
    // ✅ Guard: if user already tapped Accept at the same moment timer fired, abort
    if (_isClosing || _isProcessing) {
      debugPrint("⚠️ Auto-action aborted — dialog already closing/processing");
      return;
    }
    _isClosing = true;
    _stopAlarm();
    widget.onAutoAccept();
    _safePop();
  }

  @override
  void dispose() {
    _orderSubscription?.cancel();
    _loadTimeoutTimer?.cancel();
    _stopAlarm();
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _player.dispose();
    widget.onClose();
    super.dispose();
  }

  Future<void> _handleRejectPress() async {
    if (_isProcessing || _isClosing) return;
    // ✅ Don't stop alarm until user confirms rejection — they might cancel
    _timer?.cancel(); // Pause countdown while choosing reason
    _timer = null;
    final String? reason = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const CancellationReasonDialog(),
    );
    if (reason == null || !mounted || _isClosing) {
      // ✅ User cancelled the rejection dialog — resume countdown + alarm
      if (mounted && !_isClosing) {
        startTimer(); // Resume countdown
        _startAlarm(); // Restart alarm
      }
      return;
    }
    _isClosing = true;
    setState(() => _isProcessing = true);
    await _stopAlarm();
    await _orderSubscription?.cancel();
    try {
      await widget.onReject(reason).timeout(const Duration(seconds: 15),
          onTimeout: () {
        throw Exception("Rejection timed out. Please try again.");
      });
      _safePop();
    } catch (e) {
      // ✅ Rejection failed — reset so user can retry
      debugPrint("❌ Reject failed: $e");
      _isClosing = false;
      if (mounted) {
        setState(() => _isProcessing = false);
        _startListeningToOrder();
        _startAlarm();
        startTimer();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'Failed to reject: ${e.toString().replaceAll("Exception: ", "")}'),
          backgroundColor: Colors.red.shade700,
          duration: const Duration(seconds: 4),
        ));
      }
    }
  }

  Future<void> _handleAcceptPress() async {
    if (_isProcessing || _isClosing) return;
    _timer?.cancel();
    _timer = null;
    _isClosing = true;
    setState(() => _isProcessing = true);
    await _stopAlarm();
    await _orderSubscription?.cancel();
    _orderSubscription = null;
    try {
      await widget.onAccept();
      _loadTimeoutTimer?.cancel();
      _safePop();
    } catch (e) {
      // ✅ FIXED: fully reset state so user can retry
      debugPrint("❌ Accept failed: $e");
      if (mounted) {
        _isClosing = false;
        setState(() => _isProcessing = false);
        // Restart alarm + listener so dialog stays usable
        _startListeningToOrder();
        _startAlarm();
        startTimer();
        _showSafeSnackBar(
          Row(
            children: [
              const Icon(Icons.error_outline, color: Colors.white, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(AppErrorDialog.friendlyMessage(e))),
            ],
          ),
          backgroundColor: Colors.red.shade700,
          duration: const Duration(seconds: 5),
        );
      }
    }
  }

  Color _getHeaderColor() {
    if (_orderData == null) return const Color(0xFF8AB4F8);
    switch (orderType.toLowerCase()) {
      case 'delivery':
        return Colors.blue.shade800;
      case 'takeaway':
        return Colors.orange.shade800;
      case 'pickup':
        return Colors.green.shade800;
      case 'dine_in':
        return Colors.purple.shade800;
      default:
        return const Color(0xFF8AB4F8);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isLargeScreen = ResponsiveHelper.isLargeWorkspace(context);

    return PopScope(
      canPop: _canPop,
      child: (_isLoading || _hasError)
          ? _buildLoadingOrErrorDialog(context)
          : isLargeScreen
              ? _buildLargeScreenDialog(context)
              : _buildSmallScreenDialog(context),
    );
  }

  /// ✅ NEW: Unified loading + error dialog — no more infinite spinner
  Widget _buildLoadingOrErrorDialog(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      elevation: 10,
      backgroundColor: theme.colorScheme.surface,
      insetPadding: const EdgeInsets.all(32),
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_hasError) ...[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: Colors.red.withOpacity(0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.error_outline,
                    color: Colors.red, size: 28),
              ),
              const SizedBox(height: 16),
              Text(
                'Order Unavailable',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                _errorMessage ?? 'An error occurred.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: Colors.red.shade700),
              ),
              const SizedBox(height: 12),
              Text(
                'Closing in $_autoDismissCountdown...',
                style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
              ),
            ] else ...[
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text(
                'Order #${widget.orderId.substring(0, 8).toUpperCase()}',
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                'Fetching order details...',
                style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLargeScreenDialog(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final primaryColor = colorScheme.primary;

    List<OrderItem> mappedItems = items.map((item) {
      final double price =
          double.tryParse(item['price']?.toString() ?? '0') ?? 0.0;
      final double? dPrice =
          (item['discountedPrice'] ?? item['finalPrice']) != null
              ? double.tryParse(
                  (item['discountedPrice'] ?? item['finalPrice']).toString())
              : null;

      final bool hasDiscount = dPrice != null && dPrice < price;

      return OrderItem(
        name: item['name'].toString(),
        quantity: item['qty'] as int,
        price: 'QAR ${item['price']}',
        originalPrice: hasDiscount ? 'QAR ${item['price']}' : null,
        discountedPrice: hasDiscount ? 'QAR $dPrice' : null,
        note: null,
      );
    }).toList();

    final screenH = MediaQuery.of(context).size.height;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        // ✅ Prevent dialog from overflowing screen on large screens
        constraints: BoxConstraints(maxWidth: 520, maxHeight: screenH * 0.9),
        child: Container(
          decoration: BoxDecoration(
            color: colorScheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colorScheme.primary.withOpacity(0.2)),
            boxShadow: const [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 15,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: primaryColor,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: [
                              BoxShadow(
                                color: primaryColor.withOpacity(0.4),
                                blurRadius: 15,
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                          child: Icon(
                            Icons.shopping_bag,
                            color: colorScheme.onPrimary,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  'NEW ORDER',
                                  style: GoogleFonts.inter(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.5,
                                    color: primaryColor,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: primaryColor.withOpacity(0.2),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    orderNumber,
                                    style: GoogleFonts.inter(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: primaryColor,
                                    ),
                                  ),
                                ),
                                // ✅ Queue badge: shows when more orders are waiting
                                if (widget.pendingQueueCount > 0) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 7, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: Colors.orange.shade600,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '+${widget.pendingQueueCount} waiting',
                                      style: GoogleFonts.inter(
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            Text(
                              'Incoming Transmission',
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.5,
                                color: primaryColor.withOpacity(0.7),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.timer,
                              color: _isStale ? Colors.red : primaryColor,
                              size: 18,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _isStale ? 'LATE' : '${_countdown}s',
                              style: GoogleFonts.inter(
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.5,
                                color: _isStale ? Colors.red : primaryColor,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (!_isStale)
                          SizedBox(
                            width: 100,
                            child: LinearProgressIndicator(
                              value:
                                  (_countdown / 60).clamp(0.0, 1.0).toDouble(),
                              backgroundColor: primaryColor.withOpacity(0.2),
                              color: primaryColor,
                              minHeight: 4,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, thickness: 0.5),

              // Customer Details
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'CUSTOMER IDENTITY',
                            style: GoogleFonts.inter(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            customerName,
                            style: GoogleFonts.inter(
                              fontSize: 24,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.5,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          // Only show address for delivery orders — QR/dine-in
                          // orders have no delivery address.
                          if (orderType.toLowerCase() == 'delivery') ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Icon(
                                  Icons.location_on,
                                  size: 16,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    address,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                      fontSize: 12,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        border: Border.all(
                            color: colorScheme.outline.withOpacity(0.1)),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        children: [
                          Text(
                            'SOURCE PLATFORM',
                            style: GoogleFonts.inter(
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(
                                Icons.bolt,
                                size: 16,
                                color: colorScheme.primary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                sourcePlatform,
                                style: GoogleFonts.inter(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: colorScheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, thickness: 0.5),

              // Items List
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'PAYLOAD MANIFEST',
                      style: GoogleFonts.inter(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: SingleChildScrollView(
                        child: Column(
                          children: mappedItems
                              .map(
                                (item) => Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Row(
                                          children: [
                                            Container(
                                              width: 32,
                                              height: 32,
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                border: Border.all(
                                                  color: colorScheme.outline
                                                      .withOpacity(0.1),
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                '${item.quantity}x',
                                                style: GoogleFonts.inter(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w900,
                                                  color: colorScheme.primary,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    item.name,
                                                    style: GoogleFonts.inter(
                                                      fontSize: 16,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color:
                                                          colorScheme.onSurface,
                                                    ),
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                  if (item.note != null)
                                                    Text(
                                                      item.note!,
                                                      style: GoogleFonts.inter(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        letterSpacing: 0.5,
                                                        color: colorScheme
                                                            .onSurfaceVariant,
                                                      ),
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          if (item.originalPrice != null)
                                            Text(
                                              item.originalPrice!,
                                              style: GoogleFonts.inter(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                                color: colorScheme
                                                    .onSurfaceVariant
                                                    .withOpacity(0.5),
                                                decoration:
                                                    TextDecoration.lineThrough,
                                              ),
                                            ),
                                          Text(
                                            item.discountedPrice ?? item.price,
                                            style: GoogleFonts.inter(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w700,
                                              color:
                                                  item.discountedPrice != null
                                                      ? Colors.green
                                                      : colorScheme.onSurface,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'SUBTOTAL',
                          style: GoogleFonts.inter(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.5,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          'QAR ${subTotal.toStringAsFixed(2)}',
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                    if (discountTotal > 0) ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'DISCOUNT',
                            style: GoogleFonts.inter(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                              color: Colors.green,
                            ),
                          ),
                          Text(
                            '- QAR ${discountTotal.toStringAsFixed(2)}',
                            style: GoogleFonts.inter(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Colors.green,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (deliveryFee > 0) ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'DELIVERY FEE',
                            style: GoogleFonts.inter(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            'QAR ${deliveryFee.toStringAsFixed(2)}',
                            style: GoogleFonts.inter(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              // Note section if specialInstructions exists
              if (specialInstructions.isNotEmpty) ...[
                Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 24, vertical: 0),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                          color: Colors.yellow[50],
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.yellow[200]!)),
                      child: Text("Note: $specialInstructions",
                          style: GoogleFonts.inter(
                              color: Colors.brown,
                              fontStyle: FontStyle.italic)),
                    )),
                const SizedBox(height: 12),
              ],

              // Total Section
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(
                        color: colorScheme.outline.withOpacity(0.1),
                        width: 0.5),
                    bottom: BorderSide(
                        color: colorScheme.outline.withOpacity(0.1),
                        width: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'TOTAL RECEIVABLE',
                          style: GoogleFonts.inter(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.5,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          'Includes delivery',
                          style: GoogleFonts.inter(
                            fontSize: 10,
                            color:
                                colorScheme.onSurfaceVariant.withOpacity(0.6),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'QAR ${totalAmount.toStringAsFixed(2)}',
                      style: GoogleFonts.inter(
                        fontSize: 32,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),

              // Action Buttons
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isProcessing ? null : _handleRejectPress,
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(
                              color: colorScheme.outline.withOpacity(0.1)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.close,
                                size: 18, color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 8),
                            Text(
                              'REJECT',
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _isProcessing ? null : _handleAcceptPress,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: colorScheme.primary,
                          foregroundColor: colorScheme.onPrimary,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          elevation: 0,
                          shadowColor: colorScheme.primary.withOpacity(0.3),
                        ),
                        child: _isProcessing
                            ? SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                    color: colorScheme.onPrimary,
                                    strokeWidth: 2),
                              )
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.check_circle,
                                    size: 18,
                                    color: colorScheme.onPrimary,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'ACCEPT ORDER',
                                    style: GoogleFonts.inter(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5,
                                      color: colorScheme.onPrimary,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ), // ConstrainedBox
    );
  }

  Widget _buildSmallScreenDialog(BuildContext context) {
    return Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        elevation: 10,
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // HEADER
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              decoration: BoxDecoration(
                color: _getHeaderColor(),
                borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(20),
                    topRight: Radius.circular(20)),
              ),
              child: Row(
                children: [
                  if (_isProcessing)
                    const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2))
                  else
                    const Icon(Icons.notifications_active,
                        color: Colors.white, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'NEW ${orderType.toUpperCase()}',
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 18),
                        ),
                        Text(
                          'Order #$orderNumber',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                        color: _isStale ? Colors.red : Colors.white24,
                        borderRadius: BorderRadius.circular(20)),
                    child: Text(
                      _isStale ? 'LATE' : '$_countdown s',
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold),
                    ),
                  )
                ],
              ),
            ),

            // BODY
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.person, color: Colors.grey, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Text(customerName,
                                style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold))),
                      ],
                    ),
                    if (orderType.toLowerCase() == 'delivery') ...[
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.location_on,
                              color: Colors.grey, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(address,
                                  style: const TextStyle(
                                      fontSize: 14, color: Colors.black87),
                                  maxLines: 2)),
                        ],
                      ),
                    ],
                    const Divider(height: 24),
                    ...items.map((item) => Padding(
                          padding: const EdgeInsets.only(bottom: 8.0),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                    color: Colors.grey[200],
                                    borderRadius: BorderRadius.circular(4)),
                                child: Text('${item['qty']}x',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold)),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(item['name']?.toString() ?? '',
                                    style: const TextStyle(fontSize: 15)),
                              ),
                              // ✅ FIXED: null-safe discount comparison (no force-unwrap)
                              Builder(builder: (_) {
                                final rawPrice = double.tryParse(
                                        item['price']?.toString() ?? '') ??
                                    0.0;
                                final discountRaw = item['discountedPrice'] ??
                                    item['finalPrice'];
                                final discounted = discountRaw != null
                                    ? double.tryParse(discountRaw.toString())
                                    : null;
                                final hasDiscount =
                                    discounted != null && discounted < rawPrice;
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    if (hasDiscount)
                                      Text(
                                        'QAR ${rawPrice.toStringAsFixed(2)}',
                                        style: const TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey,
                                            decoration:
                                                TextDecoration.lineThrough),
                                      ),
                                    Text(
                                      'QAR ${hasDiscount ? discounted.toStringAsFixed(2) : rawPrice.toStringAsFixed(2)}',
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          color: hasDiscount
                                              ? Colors.green
                                              : Colors.black),
                                    ),
                                  ],
                                );
                              }),
                            ],
                          ),
                        )),
                    if (specialInstructions.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                            color: Colors.yellow[50],
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.yellow[200]!)),
                        child: Text("Note: $specialInstructions",
                            style: const TextStyle(
                                color: Colors.brown,
                                fontStyle: FontStyle.italic)),
                      )
                    ],
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text("Subtotal",
                            style:
                                TextStyle(fontSize: 14, color: Colors.black54)),
                        Text("QAR ${subTotal.toStringAsFixed(2)}",
                            style: const TextStyle(
                                fontSize: 14, color: Colors.black87)),
                      ],
                    ),
                    if (discountTotal > 0) ...[
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text("Discount",
                              style:
                                  TextStyle(fontSize: 14, color: Colors.green)),
                          Text("- QAR ${discountTotal.toStringAsFixed(2)}",
                              style: const TextStyle(
                                  fontSize: 14, color: Colors.green)),
                        ],
                      ),
                    ],
                    if (deliveryFee > 0) ...[
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text("Delivery Fee",
                              style: TextStyle(
                                  fontSize: 14, color: Colors.black54)),
                          Text("QAR ${deliveryFee.toStringAsFixed(2)}",
                              style: const TextStyle(
                                  fontSize: 14, color: Colors.black87)),
                        ],
                      ),
                    ],
                    const Divider(height: 20),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text("Total Amount",
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                        Text("QAR ${totalAmount.toStringAsFixed(2)}",
                            style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Colors.green)),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // ACTIONS
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isProcessing ? null : _handleRejectPress,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        side: const BorderSide(color: Colors.red),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: const Text("REJECT"),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: _isProcessing ? null : _handleAcceptPress,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        elevation: 5,
                      ),
                      child: const Text("ACCEPT ORDER",
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ));
  }
}

class CancellationReasonDialog extends StatefulWidget {
  const CancellationReasonDialog({super.key});

  @override
  State<CancellationReasonDialog> createState() =>
      _CancellationReasonDialogState();
}

class _CancellationReasonDialogState extends State<CancellationReasonDialog> {
  String? _selectedReason;
  final TextEditingController _otherReasonController = TextEditingController();
  final FocusNode _otherFocusNode = FocusNode();

  final List<String> _reasons = [
    'Items Out of Stock',
    'Kitchen Too Busy',
    'Closing Soon / Closed',
    'Invalid Address',
    'Cannot Fulfill Special Request',
    'Other'
  ];

  @override
  void dispose() {
    _otherReasonController.dispose();
    _otherFocusNode.dispose();
    super.dispose();
  }

  void _onReasonSelected(String? value) {
    setState(() {
      _selectedReason = value;
    });

    if (value == 'Other') {
      Future.delayed(const Duration(milliseconds: 100), () {
        if (mounted) FocusScope.of(context).requestFocus(_otherFocusNode);
      });
    } else {
      _otherFocusNode.unfocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isOther = _selectedReason == 'Other';
    final bool isValid = _selectedReason != null &&
        (!isOther || _otherReasonController.text.trim().isNotEmpty);

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 5,
      backgroundColor: Colors.white,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.report_problem_rounded,
                      color: Colors.red.shade700),
                  const SizedBox(width: 12),
                  Text(
                    'Reject Order',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.red.shade900),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Please select a reason:",
                      style: TextStyle(
                          fontWeight: FontWeight.w500, color: Colors.grey),
                    ),
                    const SizedBox(height: 10),
                    ..._reasons.map((reason) {
                      final bool isSelected = _selectedReason == reason;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8.0),
                        child: InkWell(
                          onTap: () => _onReasonSelected(reason),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(
                                  color: isSelected
                                      ? Colors.red
                                      : Colors.grey.shade300,
                                  width: isSelected ? 2 : 1),
                              borderRadius: BorderRadius.circular(8),
                              color: isSelected
                                  ? Colors.red.shade50
                                  : Colors.white,
                            ),
                            child: RadioListTile<String>(
                              title: Text(
                                reason,
                                style: TextStyle(
                                    fontWeight: isSelected
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    color: isSelected
                                        ? Colors.red.shade900
                                        : Colors.black87),
                              ),
                              value: reason,
                              groupValue: _selectedReason,
                              onChanged: _onReasonSelected,
                              activeColor: Colors.red,
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                            ),
                          ),
                        ),
                      );
                    }),
                    AnimatedCrossFade(
                      firstChild:
                          const SizedBox(width: double.infinity, height: 0),
                      secondChild: Padding(
                        padding: const EdgeInsets.only(top: 8.0, bottom: 8.0),
                        child: TextField(
                          controller: _otherReasonController,
                          focusNode: _otherFocusNode,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'Specify reason...',
                            hintText: 'e.g. Ingredient missing',
                            filled: true,
                            fillColor: Colors.grey.shade50,
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8)),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide:
                                  const BorderSide(color: Colors.red, width: 2),
                            ),
                          ),
                          maxLines: 2,
                        ),
                      ),
                      crossFadeState: isOther
                          ? CrossFadeState.showSecond
                          : CrossFadeState.showFirst,
                      duration: const Duration(milliseconds: 200),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(null),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        foregroundColor: Colors.grey.shade700,
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: isValid
                          ? () {
                              String finalReason = _selectedReason!;
                              if (finalReason == 'Other') {
                                finalReason =
                                    _otherReasonController.text.trim();
                              }
                              Navigator.of(context).pop(finalReason);
                            }
                          : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                        disabledBackgroundColor: Colors.red.shade100,
                      ),
                      child: const Text('Confirm Rejection'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
