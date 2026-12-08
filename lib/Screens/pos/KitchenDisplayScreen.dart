// lib/Screens/pos/KitchenDisplayScreen.dart
// Odoo-style KDS — Exact Odoo Kitchen Display replica
// Tabs: All | To Cook | Ready | Completed | Recall | Close
// Grid: 3-col responsive, color-coded cards, add-on pink border, green = fresh

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/app_scroll_behavior.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../theme/app_theme_tokens.dart';
import '../../../../utils/responsive_helper.dart';
import '../../../../Widgets/Authorization.dart';
import '../../../../providers/kiosk_mode_provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/RiderAssignment.dart';
import '../../../../Widgets/BranchFilterService.dart';
import '../../../../Widgets/notification.dart' hide CancellationReasonDialog;
import '../../../../Widgets/mobile/qore_mobile_branch_selector.dart';
import '../../../../Widgets/CancellationDialog.dart';
import '../../../../Widgets/RafeeqDeliveryStatusCard.dart';
import '../../../../Widgets/TimeUtils.dart';
import 'components/kds_constants.dart';
import 'components/kds_utils.dart';
import 'components/StaleOrdersPanel.dart';
import '../../../../services/pos/pos_order_lifecycle.dart';
import '../../../../services/pos/pos_service.dart';
import '../../../../services/pos/pos_order_query_service.dart';
import '../../../../services/integrations/rafeeq_delivery_service.dart';
import '../../../../services/aggregators/aggregator_service.dart';
import '../../../../Widgets/PrintingService.dart';
import '../../services/print/printer_config_service.dart';
import '../../utils/industry_context_extension.dart';
import '../../utils/app_logger.dart';
import '../core/ConnectionUtils.dart';

// KDS Tab definition
enum _KdsTab { all, toCook, ready, scheduled, recall }

const String _kdsRejectPendingAction = '__kds_reject_pending__';
const String _kdsCancelOrderAction = '__kds_cancel_order__';
const String _kdsApproveCancellationAction = '__kds_approve_cancellation__';
const String _kdsRejectCancellationAction = '__kds_reject_cancellation__';
/// Directly cancels a stale order from KDS without prompting for a reason.
/// Only shown on orders that are 24 h+ old (critically stale).
const String _kdsForceStaleCancel = '__kds_force_stale_cancel__';
/// Manually fires a future-scheduled / bulk order immediately to the active kitchen queue.
const String _kdsFireNowAction = '__kds_fire_now__';

class KitchenDisplayScreen extends StatefulWidget {
  const KitchenDisplayScreen({super.key});

  @override
  State<KitchenDisplayScreen> createState() => _KitchenDisplayScreenState();
}

class _KitchenDisplayScreenState extends State<KitchenDisplayScreen>
    with WidgetsBindingObserver {
  static const String _kdsSoundPreferenceKey = 'kds_sound_enabled';
  final AudioPlayer _audioPlayer = AudioPlayer();
  Timer? _refreshTimer;
  DateTime _kdsNow = TimeUtils.nowQatar();
  int _previousOrderCount = -1;
  bool _isAudioEnabled = true;
  String _dateRange = 'today';
  String _selectedStation = 'All Stations';
  final Map<String, bool> _processingOrders = {};
  final Set<String> _processedOrderIds = {};
  final Set<String> _alertedOrderIds = {};
  final Set<String> _autoAcceptingOrderIds = {};
  final Set<String> _printedKotOrderIds = {};
  final Map<String, String> _processedAddOnRevisions = {};
  /// Guards against double-tapping Force Cancel on a stale order before the
  /// first write has a chance to complete and remove the card.
  final Set<String> _staleCancellingOrderIds = {};
  /// Optimistic-UI bridge: after a successful KDS write, the orderId stays
  /// here until the Firestore stream delivers the server-confirmed snapshot.
  /// The card shows a spinner while this set contains the orderId so the
  /// action buttons stay disabled during the 200-1500ms network round-trip
  /// (on web, persistence is disabled so there is no instant local cache).
  final Set<String> _confirmedTransitions = {};
  final Map<String, Timer> _confirmedTransitionTimers = {};
  /// Optimistic UI status overrides: immediately reflects new order status
  /// on button tap, allowing background writes without blocking or freezing KDS.
  final Map<String, String> _optimisticOrderStatuses = {};
  final Set<String> _optimisticDismissedOrderIds = {};

  Map<String, dynamic> _effectiveOrderData(DocumentSnapshot<Map<String, dynamic>> doc) {
    final rawData = doc.data() ?? <String, dynamic>{};
    final isDismissed = rawData['isKdsDismissed'] == true ||
        _optimisticDismissedOrderIds.contains(doc.id);
    final overrideStatus = _optimisticOrderStatuses[doc.id];
    if (overrideStatus == null) {
      if (isDismissed) {
        return {
          ...rawData,
          'isKdsDismissed': true,
        };
      }
      return rawData;
    }
    final normalized = AppConstants.normalizeStatus(overrideStatus);
    final stage = PosOrderLifecycle.normalizeOrderStage(overrideStatus);
    return {
      ...rawData,
      'status': normalized,
      'orderStatus': stage,
      if (isDismissed) 'isKdsDismissed': true,
      if (normalized == AppConstants.statusPreparing)
        'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionAccepted,
      if (normalized == AppConstants.statusPrepared)
        'kitchenDecisionStatus': 'prepared',
    };
  }
  /// Current number of concurrent auto-accept writes in flight.
  /// Capped at [_maxConcurrentAutoAccepts] to prevent thundering-herd on reconnect.
  int _autoAcceptInFlight = 0;
  static const int _maxConcurrentAutoAccepts = 3;
  int _dismissedStaleCount = 0;

  // Active top tab
  _KdsTab _activeTab = _KdsTab.toCook;


  // ── View mode: false = grid (Odoo), true = list (kanban columns) ──
  bool _isListView = false;

  // Cached stream
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _ordersStream;
  String _lastCacheKey = '';
  String _lastSnapshotEffectSignature = '';
  bool _snapshotEffectsQueued = false;
  // H1 FIX: Suppress alert flood on stream reconnection. When the stream is
  // recreated (branch switch, date change, or network reconnect), all orders
  // appear as "new". This flag seeds the tracking sets silently on first load.
  bool _isInitialStreamLoad = true;

  DateTime _lastStreamBuiltAt = DateTime.now();
  bool? _wasOnline;
  ConnectivityService? _connectivityService;
  Timer? _retryTimer;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _latestToCookDocs = [];
  Timer? _autoAcceptTimer;
  StreamSubscription<List<AggregatorConfig>>? _aggregatorConfigSubscription;
  List<AggregatorConfig> _aggregatorConfigs = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSoundPreference();
    _aggregatorConfigSubscription = AggregatorService().streamConfigs().listen((configs) {
      if (!mounted) return;
      setState(() => _aggregatorConfigs = configs);
    }, onError: (error) {
      debugPrint('⚠️ KitchenDisplayScreen aggregator config error: $error');
    });
    _refreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _kdsNow = TimeUtils.nowQatar());
    });
    _autoAcceptTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && _latestToCookDocs.isNotEmpty) {
        final activeToCookDocs = _latestToCookDocs
            .where((doc) =>
                PosService.getOrderStatus(doc.data()) !=
                AppConstants.statusCancelled)
            .toList();
        _autoAcceptDueOrders(activeToCookDocs);
      }
    });
  }

  Future<void> _loadSoundPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() =>
          _isAudioEnabled = prefs.getBool(_kdsSoundPreferenceKey) ?? true);
    } catch (_) {}
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    
    // Subscribe to ConnectivityService
    final nextConnectivityService = Provider.of<ConnectivityService>(context);
    if (_connectivityService != nextConnectivityService) {
      _connectivityService?.removeListener(_onConnectivityChanged);
      _connectivityService = nextConnectivityService;
      _connectivityService?.addListener(_onConnectivityChanged);
    }
    _wasOnline ??= _connectivityService?.isOnline;

    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    _ensureStreamTarget(userScope, branchFilter);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final branchFilter = Provider.of<BranchFilterService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      setState(() {
        _ensureStreamTarget(userScope, branchFilter, force: true, clearTracking: false);
      });
    }
  }

  void _onConnectivityChanged() {
    if (!mounted) return;
    final isOnline = _connectivityService?.isOnline ?? true;
    if (_wasOnline != null && !_wasOnline! && isOnline) {
      final branchFilter = Provider.of<BranchFilterService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      setState(() {
        _ensureStreamTarget(userScope, branchFilter, force: true, clearTracking: false);
      });
    }
    _wasOnline = isOnline;
  }

  /// Checks whether the Firestore stream needs to be recreated.
  /// Safe to call from didChangeDependencies, build, and explicit refresh
  /// triggers because it only swaps cached stream references when the target
  /// branch/date key has actually changed.
  void _ensureStreamTarget(
    UserScopeService userScope,
    BranchFilterService branchFilter, {
    bool force = false,
    bool clearTracking = true,
  }) {
    final branchIds = _effectiveKitchenBranchIds(userScope, branchFilter);
    if (branchIds.isEmpty) {
      _ordersStream = null;
      _lastCacheKey = '';
      _processedOrderIds.clear();
      _alertedOrderIds.clear();
      _autoAcceptingOrderIds.clear();
      _processingOrders.clear();
      _latestToCookDocs.clear();
      _previousOrderCount = -1;
      return;
    }

    final cacheKey = '${branchIds.join(',')}_$_dateRange';
    final now = DateTime.now();
    final isPeriodicRebuild = _ordersStream != null &&
        now.difference(_lastStreamBuiltAt).inMinutes >= 5;

    // Save the previous cache key BEFORE overwriting it so the tracking-set
    // clear condition below can compare correctly.
    final previousCacheKey = _lastCacheKey;

    if (cacheKey != previousCacheKey || force || isPeriodicRebuild) {
      _retryTimer?.cancel();
      _lastCacheKey = cacheKey;
      _ordersStream = _buildOrdersStream(branchIds);
      _lastStreamBuiltAt = now;

      // Only wipe tracking state when the query itself changed (branch/date
      // switch) or the caller explicitly requested a full reset. Periodic
      // self-healing rebuilds should preserve tracking state so that already-
      // processed orders don't trigger sounds/auto-accepts again.
      final queryChanged = cacheKey != previousCacheKey;
      if (queryChanged || (force && clearTracking)) {
        _processedOrderIds.clear();
        _alertedOrderIds.clear();
        _autoAcceptingOrderIds.clear();
        _processingOrders.clear();
        _confirmedTransitions.clear(); // Reset optimistic UI state on stream reset
        for (final timer in _confirmedTransitionTimers.values) {
          timer.cancel();
        }
        _confirmedTransitionTimers.clear();
        _latestToCookDocs.clear();
        _previousOrderCount = -1;
        _isInitialStreamLoad = true; // H1 FIX: Next snapshot seeds silently
        // Bug 8 fix: reset the banner dismissal counter whenever the stream
        // query changes so the stale alert reappears after a branch/date switch.
        _dismissedStaleCount = 0;
      }
    }
  }


  List<String> _effectiveKitchenBranchIds(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    final assignedBranchIds = userScope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final selectedBranchId = branchFilter.selectedBranchId?.trim();

    if (selectedBranchId != null &&
        selectedBranchId.isNotEmpty &&
        selectedBranchId != BranchFilterService.allBranchesValue &&
        assignedBranchIds.contains(selectedBranchId)) {
      return [selectedBranchId];
    }

    // The global branch selector is hidden for one-branch users, so KDS must
    // use that single assigned branch automatically instead of blocking them.
    if (assignedBranchIds.length == 1) {
      return [assignedBranchIds.first];
    }

    return const <String>[];
  }

  DateTime get _dateStart {
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    switch (_dateRange) {
      case 'yesterday':
        return today.subtract(const Duration(days: 1));
      case 'week':
        return today.subtract(const Duration(days: 7));
      default:
        return today;
    }
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _buildOrdersStream(
      List<String> branchIds) {
    // Client-side sorting is used by the StreamBuilder so KDS does not require
    // fragile per-environment composite indexes.
    return PosOrderQueryService.kitchenOrdersStream(
      branchIds: branchIds,
      dateStart: _dateStart,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivityService?.removeListener(_onConnectivityChanged);
    _audioPlayer.dispose();
    _refreshTimer?.cancel();
    _retryTimer?.cancel();
    _autoAcceptTimer?.cancel();
    _aggregatorConfigSubscription?.cancel();
    for (final timer in _confirmedTransitionTimers.values) {
      timer.cancel();
    }
    _confirmedTransitionTimers.clear();
    _inFlightKdsTransitions.clear();
    super.dispose();
  }

  Future<bool> _playNewOrderSound({bool force = false, bool isAggregator = false}) async {
    if (!_isAudioEnabled && !force) return false;
    try {
      if (isAggregator) {
        for (int i = 0; i < 3; i++) {
          if (!mounted) return false;
          await _audioPlayer.stop();
          await _audioPlayer.play(AssetSource('notification.mp3'));
          if (i < 2) await Future.delayed(const Duration(milliseconds: 1500));
        }
      } else {
        await _audioPlayer.stop();
        await _audioPlayer.play(AssetSource('notification.mp3'));
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _toggleKdsSound() async {
    final next = !_isAudioEnabled;
    setState(() => _isAudioEnabled = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kdsSoundPreferenceKey, next);
    } catch (_) {}
    if (!mounted) return;
    if (next) {
      final played = await _playNewOrderSound(force: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(played
            ? 'KDS sound enabled.'
            : 'KDS sound is enabled. Tap again if your browser blocks audio.'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('KDS sound muted.'),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 1),
      ));
    }
  }

  /// Find table IDs that appear more than once (add-on scenario → pink border)
  Set<String> _findDuplicateTableIds(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final seen = <String>{};
    final dups = <String>{};
    for (final doc in docs) {
      final tableId = doc.data()['tableId']?.toString() ?? '';
      if (tableId.isNotEmpty) {
        if (!seen.add(tableId)) dups.add(tableId);
      }
    }
    return dups;
  }

  bool _shouldShowCancelledTicket(Map<String, dynamic> data) {
    if (data['isKdsDismissed'] == true) return false;
    final cancelledAt = KdsData.dateTime(data['cancelledAt']) ??
        KdsData.dateTime(data['timestamp']);
    if (cancelledAt == null) return false;
    return _kdsNow.difference(cancelledAt).inMinutes < 10;
  }

  void _handleSnapshotEffects(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> toCookDocs,
  ) {
    final currentIds = allDocs.map((doc) => doc.id).toSet();
    _processedOrderIds.removeWhere((id) => !currentIds.contains(id));
    _alertedOrderIds.removeWhere((id) => !currentIds.contains(id));
    _autoAcceptingOrderIds.removeWhere((id) => !currentIds.contains(id));
    _processedAddOnRevisions.removeWhere((id, _) => !currentIds.contains(id));
    // H3 FIX: Each new snapshot from Firestore represents server-confirmed
    // state. Clear optimistic-UI locks so cards reflect the real status.
    // We clear ALL confirmed transitions on each snapshot because if Firestore
    // delivered any update, all in-flight writes have been sequenced.
    if (_confirmedTransitions.isNotEmpty) {
      _confirmedTransitions.removeWhere((id) {
        if (currentIds.contains(id)) {
          _confirmedTransitionTimers[id]?.cancel();
          _confirmedTransitionTimers.remove(id);
          return true;
        }
        return false;
      });
    }

    // H1 FIX: On initial load after stream recreation, seed the tracking
    // sets from the first snapshot WITHOUT triggering sounds or alerts.
    // This prevents the flood of notifications when KDS reconnects.
    if (_isInitialStreamLoad) {
      _isInitialStreamLoad = false;
      _processedOrderIds.addAll(currentIds);
      _previousOrderCount = allDocs.length;

      // Seed _alertedOrderIds with ALL already-stale orders and seed add-on revisions
      for (final doc in allDocs) {
        final addOnRev = doc.data()['addOnRevision']?.toString() ?? '';
        if (addOnRev.isNotEmpty) {
          _processedAddOnRevisions[doc.id] = addOnRev;
        }
        final elapsed = KdsData.elapsedMinutes(
          doc.data()['timestamp'],
          now: _kdsNow,
        );
        if (elapsed >= KDSConfig.delayedAlertMinutes) {
          _alertedOrderIds.add(doc.id);
        }
      }

      // Still run auto-accept for pending orders — those are time-critical
      final activeToCookDocs = toCookDocs
          .where((doc) =>
              PosService.getOrderStatus(doc.data()) !=
              AppConstants.statusCancelled)
          .toList();
      _autoAcceptDueOrders(activeToCookDocs);
      return;
    }

    if (_previousOrderCount >= 0) {
      final newIds = currentIds.difference(_processedOrderIds);
      bool hasNewAddOn = false;
      for (final doc in allDocs) {
        final addOnRev = doc.data()['addOnRevision']?.toString() ?? '';
        final hasActiveAddOns = doc.data()['hasActiveAddOns'] == true;
        if (hasActiveAddOns && addOnRev.isNotEmpty) {
          final previousRev = _processedAddOnRevisions[doc.id];
          if (previousRev != null && previousRev != addOnRev) {
            hasNewAddOn = true;
          }
          _processedAddOnRevisions[doc.id] = addOnRev;
        } else if (addOnRev.isNotEmpty) {
          _processedAddOnRevisions[doc.id] = addOnRev;
        }
      }

      if (newIds.isNotEmpty || hasNewAddOn) {
        bool hasAggregator = false;
        bool hasImmediateOrder = hasNewAddOn;
        for (final doc in allDocs) {
          if (newIds.contains(doc.id)) {
            final isFuture = PosOrderLifecycle.isFutureScheduled(doc.data(), now: _kdsNow);
            if (!isFuture) {
              hasImmediateOrder = true;
              if (doc.data()['isAggregatorOrder'] == true) {
                hasAggregator = true;
              }
            }
          }
        }
        if (hasImmediateOrder) {
          _playNewOrderSound(isAggregator: hasAggregator);
        }
      }
    }

    _processedOrderIds.addAll(currentIds);
    _previousOrderCount = allDocs.length;
    final activeToCookDocs = toCookDocs
        .where((doc) =>
            PosService.getOrderStatus(doc.data()) !=
            AppConstants.statusCancelled)
        .toList();
    _checkDelayedAlerts(activeToCookDocs);
    _autoAcceptDueOrders(activeToCookDocs);
  }

  void _queueSnapshotEffects(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> toCookDocs,
  ) {
    if (allDocs.any((doc) => doc.metadata.hasPendingWrites)) {
      return;
    }
    final signature = allDocs.map((doc) {
      final data = doc.data();
      final status = data['status']?.toString() ?? '';
      final updated =
          data['lastUpdated'] ?? data['lastUpdatedAt'] ?? data['updatedAt'];
      final updatedMs = KdsData.dateTime(updated)?.millisecondsSinceEpoch ??
          (updated is Timestamp ? updated.millisecondsSinceEpoch : 0);
      final items = KdsData.mapList(data['items'] ?? data['orderItems']);
      final addOnRevision = data['addOnRevision']?.toString() ?? '';
      final addOnRound = data['addOnRound']?.toString() ?? '';
      return '${doc.id}:$status:$updatedMs:${items.length}:$addOnRevision:$addOnRound';
    }).join('|');
    if (signature == _lastSnapshotEffectSignature || _snapshotEffectsQueued) {
      return;
    }
    _snapshotEffectsQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapshotEffectsQueued = false;
      if (!mounted || signature == _lastSnapshotEffectSignature) return;
      _lastSnapshotEffectSignature = signature;
      _handleSnapshotEffects(allDocs, toCookDocs);
    });
  }

  void _autoAcceptDueOrders(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final dueDocs = docs.where((doc) {
      final data = doc.data();
      return PosService.shouldAutoAcceptPending(data) &&
          !_autoAcceptingOrderIds.contains(doc.id) &&
          // H4 FIX: Skip orders that a chef is already manually accepting to
          // prevent concurrent writes from the 2-second polling timer.
          !_inFlightKdsTransitions.contains(doc.id) &&
          _processingOrders[doc.id] != true;
    }).toList();
    if (dueDocs.isEmpty) return;
    _autoAcceptingOrderIds.addAll(dueDocs.map((doc) => doc.id));

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final posService = context.read<PosService>();
      final userScope = context.read<UserScopeService>();
      for (final doc in dueDocs) {
        if (!mounted) break;

        // ── Concurrency rate-limit ─────────────────────────────────────────
        // Cap at _maxConcurrentAutoAccepts parallel Firestore writes to avoid
        // a thundering-herd of batch writes when KDS reconnects after downtime
        // and many orders have expired auto-accept deadlines simultaneously.
        if (_autoAcceptInFlight >= _maxConcurrentAutoAccepts) {
          // Re-queue this doc: remove from in-progress so it will be retried
          // on the next timer tick (every 2 s).
          _autoAcceptingOrderIds.remove(doc.id);
          continue;
        }

        _autoAcceptInFlight++;
        try {
          OrderNotificationService.cancelPosAutoAcceptTimer(doc.id);
          await posService.acceptKitchenPendingOrder(
            orderId: doc.id,
            userScope: userScope,
            isAutoAccepted: true,
          );

          // ── Auto-print KOT on 20s auto-accept (guarded against duplicate) ──
          if (PrinterConfigService.instance.autoPrintKotOnAccept && mounted) {
            unawaited(_autoPrintKotForKdsOrder(doc.id, doc.data(), docSnapshot: doc));
          }
        } catch (e) {
          debugPrint('KDS: auto-accept failed for ${doc.id}: $e');
        } finally {
          _autoAcceptInFlight = (_autoAcceptInFlight - 1).clamp(0, 999);
          _autoAcceptingOrderIds.remove(doc.id);
        }
      }
    });
  }

  Future<void> _autoPrintKotForKdsOrder(
    String orderId,
    Map<String, dynamic>? orderData, {
    DocumentSnapshot<Map<String, dynamic>>? docSnapshot,
  }) async {
    final int round = (orderData?['addOnRound'] as num?)?.toInt() ?? 1;
    if (_printedKotOrderIds.contains(orderId) ||
        PrintingService.hasRecentlyPrintedKot(orderId, round: round)) {
      debugPrint('🖨️ [KDS] Skipping auto-print KOT for $orderId: already printed recently');
      return;
    }
    _printedKotOrderIds.add(orderId);

    try {
      DocumentSnapshot? doc = docSnapshot;
      if (doc == null || !doc.exists) {
        doc = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .get();
      }

      if (doc.exists && mounted) {
        debugPrint('🖨️ [KDS] Auto-printing KOT for accepted order $orderId (R$round)');
        await PrintingService.printKOT(context, doc, targetRound: round);
      }
    } catch (e) {
      debugPrint('⚠️ [KDS] Error auto-printing KOT for $orderId: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    // Watch for branch/user changes so didChangeDependencies fires
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final effectiveBranchIds =
        _effectiveKitchenBranchIds(userScope, branchFilter);
    final selectorHint = ResponsiveHelper.isMobile(context)
        ? 'Select a branch from the KDS branch selector above.'
        : 'Select a specific branch from the top App Bar.';

    if (effectiveBranchIds.isEmpty) {
      return Scaffold(
        backgroundColor: colors.pageBackground,
        body: Column(
          children: [
            _buildKitchenBranchBar(userScope),
            Expanded(
              child: Center(
                child: Container(
                  width: 480,
                  padding: const EdgeInsets.all(40),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: colors.border),
                    boxShadow: colors.panelShadow(blur: 20, y: 10),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: Colors.orange.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.kitchen,
                            size: 56, color: Colors.orange),
                      ),
                      const SizedBox(height: 32),
                      Text(
                        'Branch Selection Required',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Kitchen Display operations must be tied to a specific location to display correct orders.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 16,
                            height: 1.4),
                      ),
                      const SizedBox(height: 32),
                      Text(
                        selectorHint,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: colors.primary,
                            fontWeight: FontWeight.w700,
                            fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Defensive sync: provider changes normally hit didChangeDependencies, but
    // this prevents a stale stream if the app shell rebuilds KDS out of order.
    _ensureStreamTarget(userScope, branchFilter);

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: Column(
        children: [
          _buildKitchenBranchBar(userScope),
          Expanded(
            child: _ordersStream == null
                ? Center(
                    child: CircularProgressIndicator(color: colors.primary))
                : StreamBuilder<
                    List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                    stream: _ordersStream,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return _buildStreamError(snapshot.error);
                      }
                      if (snapshot.connectionState == ConnectionState.waiting &&
                          !snapshot.hasData) {
                        return Center(
                          child:
                              CircularProgressIndicator(color: colors.primary),
                        );
                      }

                      final allDocs = snapshot.data ?? const [];
                      for (final doc in allDocs) {
                        final rawStatus = doc.data()['status']?.toString();
                        final opt = _optimisticOrderStatuses[doc.id];
                        if (opt != null &&
                            (rawStatus == opt ||
                                (PosOrderLifecycle.isCancelled(doc.data()) &&
                                    (opt == AppConstants.statusCancelled ||
                                        opt == _kdsCancelOrderAction ||
                                        opt == _kdsRejectPendingAction ||
                                        opt == 'dismiss_cancelled' ||
                                        opt == 'acknowledge_cancelled')))) {
                          _optimisticOrderStatuses.remove(doc.id);
                        }
                        if (doc.data()['isKdsDismissed'] == true) {
                          _optimisticDismissedOrderIds.remove(doc.id);
                        }
                      }

                      // Bucket orders
                      // Cache effective order data once per doc for this build frame (P3 optimization)
                      final effectiveDataCache = <String, Map<String, dynamic>>{};
                      Map<String, dynamic> getEffective(QueryDocumentSnapshot<Map<String, dynamic>> d) {
                        return effectiveDataCache.putIfAbsent(d.id, () => _effectiveOrderData(d));
                      }

                      // 1. Scheduled & Future Bulk Orders
                      final scheduledDocs = allDocs.where((d) {
                        final data = getEffective(d);
                        if (data['kioskUnpaid'] == true) return false;
                        if (!KdsData.isOrderForStation(data, _selectedStation)) return false;
                        final os = PosService.getOrderStatus(data);
                        if (os == AppConstants.statusCancelled ||
                            os == AppConstants.statusServed ||
                            os == 'completed') {
                          return false;
                        }
                        if (data['kdsFiredEarly'] == true) return false;
                        return PosOrderLifecycle.isFutureScheduled(data, now: _kdsNow);
                      }).toList();

                      // 2. To Cook Orders (Live cooking queue)
                      final toCookDocs = allDocs.where((d) {
                        final data = getEffective(d);
                        if (data['kioskUnpaid'] == true) return false;
                        if (!KdsData.isOrderForStation(data, _selectedStation)) return false;
                        final os = PosService.getOrderStatus(data);
                        if (os == AppConstants.statusCancelled) {
                          return _shouldShowCancelledTicket(data);
                        }
                        // Future scheduled orders stay in Scheduled tab until prep window arrives or fired early
                        if (data['kdsFiredEarly'] != true &&
                            PosOrderLifecycle.isFutureScheduled(data, now: _kdsNow)) {
                          return false;
                        }
                        // If all dishes were pre-cooked from Central Kitchen and ready, they belong in Ready tab!
                        if (data['isPreCooked'] == true &&
                            (os == AppConstants.statusPrepared || data['status'] == AppConstants.statusPrepared)) {
                          return false;
                        }
                        if (os == AppConstants.statusPending ||
                            os == AppConstants.statusPreparing ||
                            os == AppConstants.statusRiderAssigned ||
                            os == AppConstants.statusNeedsAssignment ||
                            data['status'] == AppConstants.statusPending ||
                            data['status'] ==
                                AppConstants.statusNeedsAssignment) {
                          return PosOrderLifecycle.isDueForKitchen(data, now: _kdsNow);
                        }
                        return false;
                      }).toList();

                      _latestToCookDocs = toCookDocs;

                      // 3. Ready Orders (Ready for packing / warming / pickup)
                      final readyDocs = allDocs
                          .where((d) {
                            final data = getEffective(d);
                            if (data['kioskUnpaid'] == true) return false;
                            if (!KdsData.isOrderForStation(data, _selectedStation)) return false;
                            // Exclude future scheduled orders that haven't been fired early
                            if (data['kdsFiredEarly'] != true &&
                                PosOrderLifecycle.isFutureScheduled(data, now: _kdsNow)) {
                              return false;
                            }
                            return PosService.getOrderStatus(data) == AppConstants.statusPrepared;
                          })
                          .toList();

                      // 4. Recall / History Orders
                      final servedDocs = allDocs
                          .where((d) {
                            final data = getEffective(d);
                            if (data['kioskUnpaid'] == true) return false;
                            if (!KdsData.isOrderForStation(data, _selectedStation)) return false;
                            final os = PosService.getOrderStatus(data);
                            final rawStatus = data['status']?.toString();
                            final normalizedStatus =
                                AppConstants.normalizeStatus(rawStatus);
                            if (os == AppConstants.statusCancelled ||
                                normalizedStatus == AppConstants.statusCancelled) {
                              return false;
                            }
                            // Recall includes fulfilled orders:
                            // 1. Dine-In served
                            // 2. Takeaway paid/completed
                            // 3. Pickup collected
                            // 4. Delivery pickedUp
                            return os == AppConstants.statusServed ||
                                normalizedStatus == AppConstants.statusServed ||
                                normalizedStatus == AppConstants.statusPaid ||
                                normalizedStatus == AppConstants.statusCollected ||
                                normalizedStatus == AppConstants.statusPickedUp ||
                                os == 'completed';
                          })
                          .toList();

                      // 5. Live Active Orders (For "All" Tab: excludes future scheduled!)
                      final liveActiveDocs = allDocs.where((d) {
                        final data = getEffective(d);
                        if (data['kioskUnpaid'] == true) return false;
                        if (!KdsData.isOrderForStation(data, _selectedStation)) return false;
                        final os = PosService.getOrderStatus(data);

                        if (os == AppConstants.statusServed || os == 'completed') return false;
                        if (os == AppConstants.statusCancelled) {
                          return _shouldShowCancelledTicket(data);
                        }
                        // Exclude future scheduled orders from live active queue!
                        if (data['kdsFiredEarly'] != true &&
                            PosOrderLifecycle.isFutureScheduled(data, now: _kdsNow)) {
                          return false;
                        }
                        return true;
                      }).toList();

                      final duplicateTableIds = _findDuplicateTableIds(allDocs);
                      _queueSnapshotEffects(allDocs, toCookDocs);

                      // Which docs to show
                      List<QueryDocumentSnapshot<Map<String, dynamic>>>
                          visibleDocs;
                      switch (_activeTab) {
                        case _KdsTab.toCook:
                          visibleDocs = toCookDocs;
                          break;
                        case _KdsTab.ready:
                          visibleDocs = readyDocs;
                          break;
                        case _KdsTab.scheduled:
                          visibleDocs = scheduledDocs;
                          break;
                        case _KdsTab.recall:
                          visibleDocs = servedDocs;
                          break;
                        case _KdsTab.all:
                          visibleDocs = liveActiveDocs;
                          break;
                      }

                      // Sort: scheduled orders sort soonest first; other tabs sort oldest first
                      if (_activeTab == _KdsTab.scheduled) {
                        visibleDocs.sort((a, b) {
                          final sa = PosOrderLifecycle.scheduledTimeFromData(a.data()) ??
                              DateTime.now();
                          final sb = PosOrderLifecycle.scheduledTimeFromData(b.data()) ??
                              DateTime.now();
                          return sa.compareTo(sb);
                        });
                      } else {
                        visibleDocs.sort((a, b) {
                          final ta = KdsData.dateTime(a.data()['timestamp']) ??
                              DateTime.now();
                          final tb = KdsData.dateTime(b.data()['timestamp']) ??
                              DateTime.now();
                          return ta.compareTo(tb);
                        });
                      }

                      final staleBannerDocs = allDocs.where((d) => PosOrderLifecycle.isStaleOrder(d.data(), threshold: const Duration(minutes: 30))).toList();
                      final staleBannerCount = staleBannerDocs.length;
                      if (staleBannerCount == 0) {
                        _dismissedStaleCount = 0;
                      }

                      return Column(
                        children: [
                          _buildHeader(
                            toCookCount: toCookDocs.length,
                            readyCount: readyDocs.length,
                            scheduledCount: scheduledDocs.length,
                            totalCount: liveActiveDocs.length,
                            recallCount: servedDocs.length,
                            allDocs: allDocs,
                            branchIds: effectiveBranchIds,
                          ),
                          if (staleBannerCount > 0 && staleBannerCount != _dismissedStaleCount)
                            _buildStaleAlertBanner(context, allDocs, staleBannerCount, effectiveBranchIds),
                          Expanded(
                            child: _activeTab == _KdsTab.recall
                                ? _buildRecallGrid(servedDocs)
                                : _isListView
                                    ? _buildListView(
                                        visibleDocs,
                                        _activeTab,
                                        duplicateTableIds,
                                      )
                                    : _buildMainGrid(
                                        visibleDocs,
                                        duplicateTableIds,
                                      ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildKitchenBranchBar(UserScopeService userScope) {
    if (!ResponsiveHelper.isMobile(context) ||
        userScope.branchIds.length <= 1) {
      return const SizedBox.shrink();
    }
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: const Row(
        children: [
          QoreMobileBranchSelector(allowAllBranches: false),
        ],
      ),
    );
  }

  Widget _buildStreamError(Object? error) {
    if (_retryTimer == null || !_retryTimer!.isActive) {
      _retryTimer = Timer(const Duration(seconds: 10), () {
        if (!mounted) return;
        final branchFilter =
            Provider.of<BranchFilterService>(context, listen: false);
        final userScope =
            Provider.of<UserScopeService>(context, listen: false);
        setState(() {
          _ensureStreamTarget(userScope, branchFilter, force: true, clearTracking: false);
        });
      });
    }

    final colors = context.appColors;
    return Center(
      child: Container(
        width: 420,
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 18, y: 8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded,
                size: 52, color: Colors.redAccent),
            const SizedBox(height: 16),
            Text(
              context.industryStrings.kdsLostSync,
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary),
            ),
            const SizedBox(height: 10),
            Text(
              PosService.displayKdsError(error),
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () {
                final branchFilter =
                    Provider.of<BranchFilterService>(context, listen: false);
                final userScope =
                    Provider.of<UserScopeService>(context, listen: false);
                setState(() {
                  _lastCacheKey = '';
                  _ensureStreamTarget(userScope, branchFilter);
                });
              },
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry Stream'),
            ),
            const SizedBox(height: 12),
            Text(
              'Attempting auto-reconnect every 10 seconds...',
              style: TextStyle(
                fontSize: 12,
                color: colors.textMuted,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // ODOO-STYLE HEADER BAR
  // ═══════════════════════════════════════════════════════════════
  Widget _buildHeader({
    required int toCookCount,
    required int readyCount,
    required int scheduledCount,
    required int totalCount,
    required int recallCount,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    required List<String> branchIds,
  }) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final kioskMode = context.watch<KioskModeProvider>();

    final staleCount = allDocs.where((d) => PosOrderLifecycle.isStaleOrder(d.data(), threshold: const Duration(minutes: 30))).length;

    return Container(
      height: 52,
      color: colors.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 1060;
          final children = <Widget>[
            const SizedBox(width: 12),
            Icon(Icons.restaurant, size: 20, color: colors.textMuted),
            const SizedBox(width: 8),
            _buildTab(
                label: 'All',
                tab: _KdsTab.all,
                count: totalCount,
                countColor: null),
            _buildTab(
                label: context.industryStrings.toCookTab,
                tab: _KdsTab.toCook,
                count: toCookCount,
                countColor: colors.textMuted),
            _buildTab(
                label: context.industryStrings.readyTab,
                tab: _KdsTab.ready,
                count: readyCount,
                countColor: colors.info),
            _buildTab(
                label: 'Scheduled',
                tab: _KdsTab.scheduled,
                count: scheduledCount,
                countColor: Colors.deepPurpleAccent),
            if (compact) const SizedBox(width: 16) else const Spacer(),
            _buildStationSelector(colors, isDark),
            _buildRecallButton(recallCount: recallCount),
            Tooltip(
              message: 'Review and resolve stale orders',
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  showStaleOrdersPanel(
                    context,
                    activeOrdersStream: _ordersStream!,
                    initialOrders: allDocs
                        .where((d) => PosOrderLifecycle.isStaleOrder(
                            d.data(), threshold: const Duration(minutes: 30)))
                        .toList(),
                    branchIds: branchIds,
                  );
                },
                child: Container(
                  height: 32,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: staleCount > 0
                        ? Colors.amber.withValues(alpha: isDark ? 0.12 : 0.15)
                        : (isDark ? Colors.white.withValues(alpha: 0.1) : colors.surfaceSubtle),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: staleCount > 0 ? Colors.amber.withValues(alpha: 0.3) : colors.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: staleCount > 0 ? Colors.amber : colors.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Stale ($staleCount)',
                        style: TextStyle(
                          fontSize: 12,
                          color: staleCount > 0 ? (isDark ? Colors.amber[300] : Colors.amber[800]) : colors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Tooltip(
              message:
                  _isListView ? 'Switch to Grid View' : 'Switch to List View',
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() => _isListView = !_isListView),
                child: Container(
                  height: 32,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.1)
                        : colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                          _isListView
                              ? Icons.grid_view_rounded
                              : Icons.view_column_rounded,
                          size: 16,
                          color: colors.textSecondary),
                      const SizedBox(width: 5),
                      Text(_isListView ? 'Grid' : 'List',
                          style: TextStyle(
                              fontSize: 12,
                              color: colors.textSecondary,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ),
            _buildDateDropdown(),
            _buildConnectivityStatusIndicator(),
            _buildManualRefreshButton(),
            IconButton(
              icon: Icon(
                _isAudioEnabled ? Icons.volume_up : Icons.volume_off,
                size: 18,
                color: _isAudioEnabled ? colors.primary : colors.textMuted,
              ),
              onPressed: _toggleKdsSound,
              tooltip: _isAudioEnabled ? 'Mute sound' : 'Enable sound',
            ),
            if (kioskMode.isKioskModeActive) ...[
              const SizedBox(width: 8),
              if (kioskMode.isKioskUser &&
                  kioskMode.isBrowserFullscreenSupported &&
                  !kioskMode.isBrowserFullscreen) ...[
                Tooltip(
                  message: 'Enter Full Screen',
                  child: Container(
                    height: 32,
                    decoration: BoxDecoration(
                      color: colors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: colors.border),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => kioskMode.enterBrowserFullscreen(),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Icon(
                            Icons.fullscreen_rounded,
                            size: 16,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (!kioskMode.isKioskUser) ...[
                _buildKdsKioskExitButton(colors, kioskMode),
                const SizedBox(width: 8),
              ],
              _buildKdsKioskLogoutButton(colors, kioskMode),
            ],
            const SizedBox(width: 4),
          ];

          if (!compact) {
            return Row(children: children);
          }

          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              height: 52,
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStaleAlertBanner(
    BuildContext context,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    int staleCount,
    List<String> branchIds,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: isDark ? 0.12 : 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '$staleCount order(s) need attention (stale >30m)',
              style: GoogleFonts.outfit(
                fontWeight: FontWeight.bold,
                fontSize: 14,
                color: isDark ? Colors.amber[300] : Colors.amber[800],
              ),
            ),
          ),
          ElevatedButton.icon(
            onPressed: () {
              showStaleOrdersPanel(
                context,
                activeOrdersStream: _ordersStream!,
                initialOrders: allDocs
                    .where((d) => PosOrderLifecycle.isStaleOrder(
                        d.data(), threshold: const Duration(minutes: 30)))
                    .toList(),
                branchIds: branchIds,
              );
            },
            icon: const Icon(Icons.arrow_forward_rounded, size: 14),
            label: Text(
              'Resolve Now',
              style: GoogleFonts.outfit(
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              elevation: 0,
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            constraints: const BoxConstraints(),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.close, color: Colors.amber, size: 18),
            onPressed: () {
              setState(() {
                _dismissedStaleCount = staleCount;
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTab({
    required String label,
    required _KdsTab tab,
    required int count,
    required Color? countColor,
  }) {
    final isActive = _activeTab == tab;
    final colors = context.appColors;
    return GestureDetector(
      onTap: () => setState(() => _activeTab = tab),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: isActive
              ? colors.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: isActive ? colors.primary : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                color: isActive ? colors.primary : colors.textSecondary,
              ),
            ),
            if (countColor != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: countColor,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  count.toString(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStationSelector(AppThemeColors colors, bool isDark) {
    const stations = ['All Stations', 'Kitchen', 'Grill', 'Fryer', 'Bar', 'Pantry'];
    final isFiltered = _selectedStation != 'All Stations';
    return PopupMenuButton<String>(
      tooltip: 'Filter by Kitchen Station',
      initialValue: _selectedStation,
      onSelected: (station) {
        setState(() {
          _selectedStation = station;
        });
      },
      itemBuilder: (context) => stations.map((s) {
        return PopupMenuItem<String>(
          value: s,
          child: Row(
            children: [
              Icon(
                s == 'Bar'
                    ? Icons.local_bar_rounded
                    : s == 'Grill'
                        ? Icons.outdoor_grill_rounded
                        : s == 'Fryer'
                            ? Icons.lunch_dining_rounded
                            : s == 'Pantry'
                                ? Icons.bakery_dining_rounded
                                : s == 'Kitchen'
                                    ? Icons.soup_kitchen_rounded
                                    : Icons.all_inclusive_rounded,
                size: 16,
                color: _selectedStation == s ? colors.primary : colors.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                s,
                style: TextStyle(
                  fontWeight: _selectedStation == s ? FontWeight.bold : FontWeight.normal,
                  color: _selectedStation == s ? colors.primary : colors.textPrimary,
                ),
              ),
            ],
          ),
        );
      }).toList(),
      child: Container(
        height: 32,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: isFiltered
              ? colors.primary.withValues(alpha: isDark ? 0.2 : 0.12)
              : (isDark ? Colors.white.withValues(alpha: 0.1) : colors.surfaceSubtle),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isFiltered ? colors.primary : colors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _selectedStation == 'Bar'
                  ? Icons.local_bar_rounded
                  : _selectedStation == 'Grill'
                      ? Icons.outdoor_grill_rounded
                      : _selectedStation == 'Fryer'
                          ? Icons.lunch_dining_rounded
                          : _selectedStation == 'Pantry'
                              ? Icons.bakery_dining_rounded
                              : _selectedStation == 'Kitchen'
                                  ? Icons.soup_kitchen_rounded
                                  : Icons.tune_rounded,
              size: 16,
              color: isFiltered ? colors.primary : colors.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              _selectedStation,
              style: TextStyle(
                fontSize: 12,
                color: isFiltered ? colors.primary : colors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down, size: 16, color: isFiltered ? colors.primary : colors.textSecondary),
          ],
        ),
      ),
    );
  }

  Widget _buildRecallButton({int recallCount = 0}) {
    final isActive = _activeTab == _KdsTab.recall;
    final colors = context.appColors;
    return GestureDetector(
      onTap: () => setState(() => _activeTab = _KdsTab.recall),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: isActive
              ? colors.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: isActive ? colors.primary : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.history,
                size: 18, color: isActive ? colors.primary : colors.textMuted),
            const SizedBox(width: 6),
            Text(
              'Recall',
              style: TextStyle(
                fontSize: 14,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                color: isActive ? colors.primary : colors.textSecondary,
              ),
            ),
            if (recallCount > 0) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: colors.textMuted,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  recallCount.toString(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDateDropdown() {
    final colors = context.appColors;
    return Container(
      height: 32,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _dateRange,
          isDense: true,
          style: TextStyle(fontSize: 12, color: colors.textPrimary),
          dropdownColor: colors.surface,
          icon: Icon(Icons.keyboard_arrow_down,
              size: 16, color: colors.textMuted),
          items: const [
            DropdownMenuItem(value: 'today', child: Text('Today')),
            DropdownMenuItem(value: 'yesterday', child: Text('Yesterday')),
            DropdownMenuItem(value: 'week', child: Text('Last 7 Days')),
          ],
          onChanged: (v) {
            if (v == null) return;
            final branchFilter =
                Provider.of<BranchFilterService>(context, listen: false);
            final userScope =
                Provider.of<UserScopeService>(context, listen: false);
            setState(() {
              _dateRange = v;
              // Explicitly invalidate stream cache and recreate for new date
              // range. didChangeDependencies won't fire for local state changes.
              _lastCacheKey = '';
              _ensureStreamTarget(userScope, branchFilter);
            });
          },
        ),
      ),
    );
  }


  Widget _buildConnectivityStatusIndicator() {
    final connectivity = context.watch<ConnectivityService>();
    final isOnline = connectivity.isOnline;

    return Tooltip(
      message: isOnline ? 'Connected to internet' : 'Disconnected from internet (Offline)',
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isOnline 
              ? Colors.green.withValues(alpha: 0.1) 
              : Colors.red.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isOnline ? Colors.green.withValues(alpha: 0.3) : Colors.red.withValues(alpha: 0.3),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _BlinkingDot(color: isOnline ? Colors.green : Colors.red),
            const SizedBox(width: 4),
            Text(
              isOnline ? 'Online' : 'Offline',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: isOnline ? Colors.green : Colors.red,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildManualRefreshButton() {
    final colors = context.appColors;
    return Tooltip(
      message: 'Force refresh KDS orders',
      child: IconButton(
        icon: Icon(Icons.refresh_rounded, size: 18, color: colors.textSecondary),
        onPressed: () {
          final branchFilter =
              Provider.of<BranchFilterService>(context, listen: false);
          final userScope =
              Provider.of<UserScopeService>(context, listen: false);
          setState(() {
            _lastCacheKey = '';
            _ensureStreamTarget(userScope, branchFilter, force: true, clearTracking: true);
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('KDS connection hard refreshed.'),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 1),
              backgroundColor: colors.primary,
            ),
          );
        },
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // MAIN GRID
  // ═══════════════════════════════════════════════════════════════
  Widget _buildMainGrid(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    Set<String> duplicateTableIds,
  ) {
    final colors = context.appColors;
    if (docs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.restaurant_menu, size: 64, color: colors.textMuted),
            const SizedBox(height: 16),
            Text(
              _activeTab == _KdsTab.all
                  ? 'No active orders'
                  : _activeTab == _KdsTab.scheduled
                      ? 'No scheduled or bulk orders'
                      : 'Nothing to show',
              style: TextStyle(
                  fontSize: 18,
                  color: colors.textSecondary,
                  fontWeight: FontWeight.w500),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // Larger cards for clear visibility in kitchen environments
        int crossAxisCount = 3;
        if (constraints.maxWidth > 1850) {
          crossAxisCount = 5;
        } else if (constraints.maxWidth > 1400) {
          crossAxisCount = 4;
        } else if (constraints.maxWidth < 600) {
          crossAxisCount = 1;
        } else if (constraints.maxWidth < 950) {
          crossAxisCount = 2;
        }

        // Distribute docs in round-robin order across columns to preserve
        // left-to-right chronological order (most urgent tickets top-left).
        final columns = List.generate(
          crossAxisCount,
          (_) => <QueryDocumentSnapshot<Map<String, dynamic>>>[],
        );
        for (int i = 0; i < docs.length; i++) {
          columns[i % crossAxisCount].add(docs[i]);
        }

        return ScrollConfiguration(
          behavior: const PosTouchScrollBehavior(),
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int col = 0; col < crossAxisCount; col++) ...[
                  if (col > 0) const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final doc in columns[col]) ...[
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: RepaintBoundary(
                              key: ValueKey(doc.id),
                              child: OdooKdsCard(
                                orderDoc: doc,
                                dataOverride: _effectiveOrderData(doc),
                                isDuplicate: (doc.data()['tableId']?.toString().isNotEmpty ?? false) &&
                                    duplicateTableIds.contains(doc.data()['tableId']?.toString() ?? ''),
                                isProcessing: (_processingOrders[doc.id] ?? false) ||
                                    _confirmedTransitions.contains(doc.id),
                                now: _kdsNow,
                                selectedStation: _selectedStation,
                                isGrid: false, // Height is dynamically based on items length
                                aggregatorConfigs: _aggregatorConfigs,
                                onStatusUpdate: (newStatus) async {
                                  await _updateOrderStatus(doc.id, newStatus,
                                      orderData: doc.data());
                                },
                                onTap: () => _showDetailDialog(doc),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // LIST VIEW — 3-column kanban (New Orders / Preparing / Ready)
  // ═══════════════════════════════════════════════════════════════
  Widget _buildListView(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    _KdsTab activeTab,
    Set<String> duplicateTableIds,
  ) {
    final newOrders = docs.where((d) {
      final data = _effectiveOrderData(d);
      final os = PosService.getOrderStatus(data);
      final isDismissed = data['isKdsDismissed'] == true;

      // EC-KDS-3 FIX: Cancelled or dismissed orders must NOT appear in the New Orders column
      if (os == AppConstants.statusCancelled || isDismissed) return false;

      if (os == AppConstants.statusPending ||
          data['status'] == AppConstants.statusNeedsAssignment ||
          data['status'] == AppConstants.statusPending) {
        return true;
      }

      return false;
    }).toList();

    final preparing = docs.where((d) {
      final data = _effectiveOrderData(d);
      final os = PosService.getOrderStatus(data);
      return os == AppConstants.statusPreparing;
    }).toList();

    final ready = docs
        .where((d) =>
            PosService.getOrderStatus(_effectiveOrderData(d)) == AppConstants.statusPrepared)
        .toList();
    final columnCount = activeTab == _KdsTab.all
        ? 3
        : (activeTab == _KdsTab.ready || activeTab == _KdsTab.scheduled)
            ? 1
            : 2;
    final minWidth = columnCount * 280.0 + (columnCount - 1) * 10.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth =
            (constraints.maxWidth - 24).clamp(0.0, double.infinity);
        final contentWidth =
            availableWidth < minWidth ? minWidth : availableWidth;
        return Padding(
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: contentWidth,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (activeTab == _KdsTab.scheduled)
                    _listColumn(
                        'Scheduled / Bulk Orders',
                        docs,
                        Colors.deepPurpleAccent,
                        Icons.event_note_rounded,
                        duplicateTableIds),
                  // If "Ready" tab is active, only show the Ready column
                  if (activeTab == _KdsTab.all ||
                      activeTab == _KdsTab.toCook) ...[
                    _listColumn(
                        'New Orders',
                        newOrders,
                        const Color(0xFF2196F3),
                        Icons.pending_actions,
                        duplicateTableIds),
                    const SizedBox(width: 12),
                    _listColumn('Preparing', preparing, const Color(0xFFF57C00),
                        Icons.local_fire_department, duplicateTableIds),
                  ],
                  if (activeTab == _KdsTab.all) const SizedBox(width: 12),
                  if (activeTab == _KdsTab.all || activeTab == _KdsTab.ready)
                    _listColumn(
                        'Ready to Serve',
                        ready,
                        const Color(0xFF4CAF50),
                        Icons.check_circle_outline,
                        duplicateTableIds),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _listColumn(
    String title,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    Color color,
    IconData icon,
    Set<String> duplicateTableIds,
  ) {
    final colors = context.appColors;
    return Expanded(
      child: Column(
        children: [
          // Column header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Text(title,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: color)),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                      color: color, borderRadius: BorderRadius.circular(12)),
                  child: Text(docs.length.toString(),
                      style: TextStyle(
                          color: AppThemeColors.readableOn(color),
                          fontWeight: FontWeight.bold,
                          fontSize: 13)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Orders
          Expanded(
            child: docs.isEmpty
                ? Center(child: Icon(icon, size: 48, color: colors.textMuted))
                : ScrollConfiguration(
                    behavior: const PosTouchScrollBehavior(),
                    child: ListView.builder(
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.only(bottom: 20),
                      itemCount: docs.length,
                      itemBuilder: (context, index) {
                        final doc = docs[index];
                        final tableId = doc.data()['tableId']?.toString() ?? '';
                        final isDup = tableId.isNotEmpty &&
                            duplicateTableIds.contains(tableId);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: RepaintBoundary(
                            key: ValueKey('list_${doc.id}'),
                            child: OdooKdsCard(
                                orderDoc: doc,
                                dataOverride: _effectiveOrderData(doc),
                              isDuplicate: isDup,
                              isProcessing: (_processingOrders[doc.id] ?? false) ||
                                  _confirmedTransitions.contains(doc.id),
                              now: _kdsNow,
                              selectedStation: _selectedStation,
                              isGrid: false,
                              aggregatorConfigs: _aggregatorConfigs,
                              onStatusUpdate: (s) async {
                                await _updateOrderStatus(doc.id, s,
                                    orderData: doc.data());
                              },
                              onTap: () => _showDetailDialog(doc),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // RECALL GRID (read-only)
  // ═══════════════════════════════════════════════════════════════
  Widget _buildRecallGrid(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final colors = context.appColors;
    DateTime getFulfillmentTime(Map<String, dynamic> d) {
      return KdsData.dateTime(d['servedAt']) ??
          KdsData.dateTime(d['completedAt']) ??
          KdsData.dateTime(d['collectedAt']) ??
          KdsData.dateTime(d['paidAt']) ??
          KdsData.dateTime(d['lastUpdated']) ??
          KdsData.dateTime(d['timestamp']) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }

    final sortedDocs = [...docs]..sort((a, b) {
        return getFulfillmentTime(b.data()).compareTo(getFulfillmentTime(a.data()));
      });

    if (sortedDocs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.history, size: 64, color: colors.textMuted),
            const SizedBox(height: 16),
            Text('No completed orders to recall',
                style: TextStyle(fontSize: 18, color: colors.textSecondary)),
          ],
        ),
      );
    }

    return Column(
      children: [
        Container(
          color: colors.primary.withValues(alpha: 0.08),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Icon(Icons.info_outline, size: 16, color: colors.primary),
              const SizedBox(width: 8),
              Text(
                  '${sortedDocs.length} served & completed order${sortedDocs.length == 1 ? '' : 's'} — tap RECALL TO COOK to send back',
                  style: TextStyle(fontSize: 13, color: colors.textSecondary)),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(builder: (context, constraints) {
            int cols = 3;
            if (constraints.maxWidth > 1850) {
              cols = 5;
            } else if (constraints.maxWidth > 1400) {
              cols = 4;
            } else if (constraints.maxWidth < 600) {
              cols = 1;
            } else if (constraints.maxWidth < 950) {
              cols = 2;
            }

            final columns = List.generate(
              cols,
              (_) => <QueryDocumentSnapshot<Map<String, dynamic>>>[],
            );
            for (int i = 0; i < sortedDocs.length; i++) {
              columns[i % cols].add(sortedDocs[i]);
            }

            return ScrollConfiguration(
              behavior: const PosTouchScrollBehavior(),
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (int col = 0; col < cols; col++) ...[
                      if (col > 0) const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final doc in columns[col]) ...[
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: RepaintBoundary(
                                  key: ValueKey('recall_${doc.id}'),
                                  child: OdooKdsCard(
                                orderDoc: doc,
                                dataOverride: _effectiveOrderData(doc),
                                    isDuplicate: false,
                                    isProcessing:
                                        (_processingOrders[doc.id] ?? false) ||
                                            _confirmedTransitions.contains(doc.id),
                                    now: _kdsNow,
                                    selectedStation: _selectedStation,
                                    isGrid: false,
                                    aggregatorConfigs: _aggregatorConfigs,
                                    onStatusUpdate: (newStatus) async {
                                      await _updateOrderStatus(doc.id, newStatus,
                                          orderData: doc.data());
                                    },
                                    onTap: () => _showDetailDialog(doc),
                                    isRecall: true,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  void _showDetailDialog(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final colors = context.appColors;
    bool dialogOpen = true;
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: LayoutBuilder(
          builder: (dialogCtx, constraints) {
            final modalConstraints = ResponsiveHelper.dialogConstraints(
              dialogCtx,
              maxWidth: 650,
              maxHeight: 700,
              minWidth: 320,
              minHeight: 300,
            );
            return StatefulBuilder(
              builder: (ctx, setDialogState) {
                return ConstrainedBox(
                  constraints: modalConstraints,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Align(
                        alignment: Alignment.topRight,
                        child: IconButton(
                          icon: const Icon(Icons.close, color: Color(0xFF888888)),
                          onPressed: () {
                            if (dialogOpen && ctx.mounted) {
                              dialogOpen = false;
                              Navigator.of(ctx).pop();
                            }
                          },
                        ),
                      ),
                      Flexible(
                        child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                          stream: doc.reference.snapshots(),
                          builder: (context, snapshot) {
                            if (snapshot.hasError) {
                              return Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'Order details could not refresh. Close and reopen the ticket.',
                                  style: TextStyle(color: colors.textSecondary),
                                ),
                              );
                            }
                            final liveDoc = snapshot.data;
                            if (liveDoc == null) {
                              return const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: CircularProgressIndicator(),
                                ),
                              );
                            }
                            if (!liveDoc.exists) {
                              return Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'This order is no longer available.',
                                  style: TextStyle(color: colors.textSecondary),
                                ),
                              );
                            }
                            return SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                              child: OdooKdsCard(
                                key: ValueKey('detail_${doc.id}'),
                                orderDoc: liveDoc,
                                isDuplicate: false,
                                isProcessing: (_processingOrders[doc.id] ?? false) ||
                                    _confirmedTransitions.contains(doc.id),
                                now: _kdsNow,
                                selectedStation: _selectedStation,
                                aggregatorConfigs: _aggregatorConfigs,
                                onStatusUpdate: (newStatus) async {
                                  setDialogState(() {});
                                  final didUpdate = await _updateOrderStatus(
                                    doc.id,
                                    newStatus,
                                    orderData: liveDoc.data() ?? doc.data(),
                                  );
                                  if (ctx.mounted) setDialogState(() {});
                                  if (didUpdate && dialogOpen && ctx.mounted) {
                                    dialogOpen = false;
                                    Navigator.of(ctx).pop();
                                  }
                                },
                                onTap: () {},
                                isGrid: false,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    ).then((_) {
      dialogOpen = false;
    });
  }

  void _checkDelayedAlerts(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    bool soundPlayed = false;
    for (final doc in docs) {
      final elapsed = KdsData.elapsedMinutes(
        doc.data()['timestamp'],
        now: _kdsNow,
      );
      if (elapsed >= KDSConfig.delayedAlertMinutes &&
          !_alertedOrderIds.contains(doc.id)) {
        _alertedOrderIds.add(doc.id);
        if (!soundPlayed) {
          _playNewOrderSound();
          soundPlayed = true;
        }
      }
    }
  }

  Future<String?> _promptKitchenCancellationReason({
    String title = 'Cancel Order?',
    String confirmText = 'Cancel Order',
    List<String>? reasons,
  }) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => CancellationReasonDialog(
        title: title,
        confirmText: confirmText,
        cancelText: 'Keep Order',
        reasons: reasons ?? CancellationReasons.orderReasons,
      ),
    );
  }

  // C1 FIX: Non-static instance field to avoid cross-tab/multi-window state leaks
  final Set<String> _inFlightKdsTransitions = {};

  Future<bool> _updateOrderStatus(
    String orderId,
    String newStatus, {
    Map<String, dynamic>? orderData,
  }) async {
    if (_inFlightKdsTransitions.contains(orderId) ||
        _processingOrders[orderId] == true ||
        _confirmedTransitions.contains(orderId)) {
      debugPrint('🛡️ [KDS] Blocked duplicate transition click for $orderId (target: $newStatus)');
      return false;
    }
    bool writeSucceeded = false;
    _inFlightKdsTransitions.add(orderId);
    _processingOrders[orderId] = true;
    _autoAcceptingOrderIds.add(orderId);
    OrderNotificationService.cancelPosAutoAcceptTimer(orderId);
    if (mounted) setState(() {});

    // Capture context-dependent services synchronously before any await.
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();

    // ── Extra idempotency guard for Force Cancel ───────────────────────────
    // _processingOrders is set after setState, but _staleCancellingOrderIds is
    // set immediately — prevents a rapid double-tap from firing two writes.
    if (newStatus == _kdsForceStaleCancel) {
      if (_staleCancellingOrderIds.contains(orderId)) return false;
      _staleCancellingOrderIds.add(orderId);
    }

    try {
      var effectiveStatus = newStatus;
      String? reason;
      // Allow mutating the action to redirect stale-cancel into normal cancel.
      if (effectiveStatus == _kdsFireNowAction) {
        final isPreCooked = orderData?['isPreCooked'] == true;
        final targetStatus = isPreCooked
            ? AppConstants.statusPrepared
            : AppConstants.statusPending;
        await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .update({
          'kdsFiredEarly': true,
          'status': targetStatus,
          'orderStatus': PosOrderLifecycle.normalizeOrderStage(targetStatus),
          'lastUpdated': FieldValue.serverTimestamp(),
        });
        if (PrinterConfigService.instance.autoPrintKotOnAccept && mounted) {
          unawaited(_autoPrintKotForKdsOrder(orderId, orderData));
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(isPreCooked
                ? 'Pre-cooked order moved to Ready tab!'
                : '🔥 Order fired to active kitchen queue!'),
            backgroundColor: Colors.deepOrange.shade700,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ));
        }
        return true;
      }

      if (effectiveStatus == _kdsForceStaleCancel) {
        // SEC-3 FIX: Verify branch permission before allowing force cancellation
        final orderBranchId = (orderData?['branchId'] ?? '').toString().trim();
        final hasBranchAccess = userScope.isSuperAdmin ||
            userScope.isDevAdmin ||
            userScope.branchIds.isEmpty ||
            orderBranchId.isEmpty ||
            userScope.branchIds.contains(orderBranchId);
        if (!hasBranchAccess) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Access denied: You do not have permission to force-cancel orders for this branch.'),
              backgroundColor: Colors.red,
            ));
          }
          return false;
        }

        // Stale order: skip the reason dialog; use a hardcoded audit reason.
        // This is only shown after a 24 h+ age check in the card UI.

        // ── Terminal state early-exit ──────────────────────────────────────
        // If the order was already cancelled or completed by another device
        // between the card rendering and this tap, skip the write entirely
        // rather than letting it fail through transitionKdsOrder.
        final currentStage = PosService.getOrderStatus(orderData ?? {});
        if (currentStage == AppConstants.statusCancelled ||
            currentStage == 'completed') {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Order was already resolved on another device.'),
              backgroundColor: Colors.green,
              behavior: SnackBarBehavior.floating,
              duration: Duration(seconds: 2),
            ));
          }
          return true;
        }

        effectiveStatus = _kdsCancelOrderAction;
        reason = 'Stale order force-cancelled from KDS';
      } else if (effectiveStatus == _kdsRejectPendingAction ||
          effectiveStatus == _kdsCancelOrderAction) {
        final canCancelDirectly = PosService.canApproveCancellation(userScope);
        final isAggregatorReject = effectiveStatus == _kdsRejectPendingAction &&
            (orderData?['isAggregatorOrder'] == true);
        reason = await _promptKitchenCancellationReason(
          title: isAggregatorReject
              ? 'Reject Aggregator Order?'
              : canCancelDirectly
                  ? 'Cancel Order?'
                  : 'Request Cancellation?',
          confirmText: isAggregatorReject
              ? 'Reject Order'
              : canCancelDirectly
                  ? 'Cancel Order'
                  : 'Send Request',
          reasons: isAggregatorReject
              ? CancellationReasons.aggregatorRejectReasons
              : CancellationReasons.orderReasons,
        );
        if (!mounted) return false;
        if (reason == null || reason.trim().isEmpty) {
          return false;
        }
      } else if (effectiveStatus == _kdsRejectCancellationAction) {
        reason = await _promptKitchenCancellationReason(
          title: 'Reject Cancellation Request?',
          confirmText: 'Reject Request',
        );
        if (!mounted) return false;
        if (reason == null || reason.trim().isEmpty) {
          return false;
        }
      }

      final canApprove = PosService.canApproveCancellation(userScope);
      final isCancelAction = effectiveStatus == _kdsCancelOrderAction ||
          effectiveStatus == _kdsRejectPendingAction ||
          effectiveStatus == _kdsApproveCancellationAction ||
          effectiveStatus == AppConstants.statusCancelled ||
          effectiveStatus == 'cancelled';
      final requestCancellationOnly = !canApprove &&
          effectiveStatus == _kdsCancelOrderAction;
      final isDismissAction = effectiveStatus == 'dismiss_cancelled' ||
          effectiveStatus == 'acknowledge_cancelled';

      if (isDismissAction ||
          effectiveStatus == _kdsCancelOrderAction ||
          effectiveStatus == _kdsRejectPendingAction) {
        _optimisticDismissedOrderIds.add(orderId);
      }

      if (isDismissAction) {
        _optimisticOrderStatuses.remove(orderId);
      } else {
        // Optimistically update KDS status immediately so the card moves with 0ms delay
        _optimisticOrderStatuses[orderId] = (isCancelAction && !requestCancellationOnly)
            ? AppConstants.statusCancelled
            : effectiveStatus;
      }
      _processingOrders.remove(orderId);
      if (mounted) setState(() {});

      final successMessage = await posService.transitionKdsOrder(
        orderId: orderId,
        action: effectiveStatus,
        reason: reason?.trim(),
        userScope: userScope,
        requestCancellationOnly: requestCancellationOnly,
        isManagerAuthorized: canApprove,
      );

      debugPrint('KDS: Updated $orderId -> $newStatus');

      // ── Auto-print KOT on manual Chef Accept ──
      // EC-KDS-10 FIX: Only check normalizedEffective status, not newStatus
      final normalizedEffective = effectiveStatus.trim().toLowerCase();
      final isAcceptAction = normalizedEffective == AppConstants.statusPreparing ||
          normalizedEffective == 'preparing' ||
          normalizedEffective == 'accept' ||
          normalizedEffective == 'accepted';

      if (isAcceptAction &&
          PrinterConfigService.instance.autoPrintKotOnAccept &&
          mounted) {
        debugPrint('🖨️ [KDS] Manual Accept triggered for order $orderId -> Printing KOT...');
        unawaited(_autoPrintKotForKdsOrder(orderId, orderData));
      }

      if (effectiveStatus == AppConstants.statusNeedsAssignment ||
          newStatus == AppConstants.statusNeedsAssignment) {
        unawaited(
          RiderAssignmentService.autoAssignRider(
            orderId: orderId,
          ).catchError((e) {
            debugPrint('KDS: Auto-assign rider failed for $orderId: $e');
            return false;
          }),
        );
      }

      if (mounted) {
        final isBulk = orderData?['bulkOrderId'] != null &&
            orderData!['bulkOrderId'].toString().trim().isNotEmpty;
        final isCancelAction = newStatus == _kdsRejectPendingAction ||
            newStatus == _kdsCancelOrderAction ||
            newStatus == _kdsApproveCancellationAction ||
            newStatus == _kdsForceStaleCancel;

        final displayMessage = isBulk && isCancelAction
            ? 'Bulk Order cancelled. Stock and table holds released.'
            : successMessage;

        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(displayMessage),
          backgroundColor: isCancelAction
              ? Colors.red.shade700
              : newStatus == _kdsRejectCancellationAction
                  ? Colors.orange.shade700
                  : Colors.green.shade700,
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: isBulk && isCancelAction ? 3 : 1),
        ));
      }
      writeSucceeded = true;
      return true;
    } catch (e, stackTrace) {
      _optimisticDismissedOrderIds.remove(orderId);
      _optimisticOrderStatuses.remove(orderId);
      if (mounted) setState(() {});
      debugPrint('⛔ KDS _updateOrderStatus error for $orderId (target: $newStatus): $e');
      AppLogger.error(
        'KDS: Failed to update order status',
        error: e,
        stackTrace: stackTrace,
        context: {'orderId': orderId, 'newStatus': newStatus},
      );
      if (mounted) {
        final isCurrentRoute = ModalRoute.of(context)?.isCurrent ?? true;
        if (isCurrentRoute) {
          showAppErrorDialog(context, Exception(PosService.displayKdsError(e)));
        } else {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(PosService.displayKdsError(e)),
            backgroundColor: Colors.red.shade700,
            behavior: SnackBarBehavior.floating,
          ));
        }
      }
      return false;
    } finally {
      _inFlightKdsTransitions.remove(orderId);
      _processingOrders.remove(orderId);
      if (writeSucceeded) {
        // H3 FIX: Keep card in spinner state until the Firestore stream confirms.
        // On web (no offline persistence), removing _processingOrders before the
        // stream update arrives re-enables the button 200-1500ms early, causing
        // "need to press twice" and duplicate writes. _confirmedTransitions bridges
        // this gap and auto-expires after 3s as a safety net for slow networks.
        _confirmedTransitions.add(orderId);
        _confirmedTransitionTimers[orderId]?.cancel();
        _confirmedTransitionTimers[orderId] = Timer(const Duration(seconds: 3), () {
          _confirmedTransitionTimers.remove(orderId);
          if (_confirmedTransitions.remove(orderId) && mounted) {
            setState(() {});
          }
        });
      }
      if (mounted) setState(() {});
      // Release the Force Cancel guard so a retry is possible if the write failed.
      _staleCancellingOrderIds.remove(orderId);
    }
  }

  Widget _buildKdsKioskExitButton(AppThemeColors colors, KioskModeProvider kioskMode) {
    return Tooltip(
      message: 'Exit Fullscreen',
      child: Container(
        height: 32,
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.border),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              kioskMode.exitAllFullscreen();
            },
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.fullscreen_exit_rounded, size: 16, color: colors.textSecondary),
                  const SizedBox(width: 5),
                  Text(
                    'Exit Kiosk',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKdsKioskLogoutButton(
      AppThemeColors colors, KioskModeProvider kioskMode) {
    final isCloseOnly = kioskMode.isKioskUser;
    return Tooltip(
      message: isCloseOnly ? 'Close Kitchen Display' : 'Logout',
      child: Container(
        height: 32,
        decoration: BoxDecoration(
          color: colors.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.danger.withValues(alpha: 0.2)),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const Key('kds_kiosk_close_or_logout_btn'),
            onTap: () {
              final authService = context.read<AuthService>();
              _showLogoutDialog(
                context,
                authService,
                kioskMode,
                closeMode: isCloseOnly,
              );
            },
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isCloseOnly ? Icons.close_rounded : Icons.logout_rounded,
                    size: 16,
                    color: colors.danger,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    isCloseOnly ? 'Close' : 'Logout',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.danger,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showLogoutDialog(
    BuildContext context,
    AuthService authService,
    KioskModeProvider kioskMode, {
    bool closeMode = false,
  }) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(closeMode ? 'Close Kitchen Display' : 'Sign Out'),
        content: Text(
          closeMode
              ? 'Close Kitchen Display session and sign out?'
              : 'Are you sure you want to sign out?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              await authService.signOut();
              if (closeMode) {
                await kioskMode.attemptCloseWindow();
              }
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(closeMode ? 'Close' : 'Sign Out'),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// ODOO KDS CARD — exact replica of the Odoo Kitchen Display card
// ═══════════════════════════════════════════════════════════════
enum _KdsCardStatus { toCook, ready, completed, cancelled }

class OdooKdsCard extends StatefulWidget {
  final DocumentSnapshot<Map<String, dynamic>> orderDoc;
  final bool isDuplicate; // Pink border for same-table add-on
  final bool isProcessing;
  final bool isRecall;
  final bool isGrid;
  final DateTime now;
  final List<AggregatorConfig> aggregatorConfigs;
  final Future<void> Function(String status) onStatusUpdate;
  final VoidCallback onTap;
  final String selectedStation;
  final Map<String, dynamic>? dataOverride;

  const OdooKdsCard({
    super.key,
    required this.orderDoc,
    required this.isDuplicate,
    required this.isProcessing,
    required this.onStatusUpdate,
    required this.onTap,
    required this.now,
    this.isRecall = false,
    this.isGrid = false,
    this.aggregatorConfigs = const [],
    this.selectedStation = 'All Stations',
    this.dataOverride,
  });

  @override
  State<OdooKdsCard> createState() => _OdooKdsCardState();
}

class _OdooKdsCardState extends State<OdooKdsCard> {
  late Map<String, dynamic> _data;
  final Set<int> _bumpedItems = {};
  final Set<String> _bumpedLineIds = {};
  final Set<String> _syncingItems = {};

  @override
  void initState() {
    super.initState();
    _data = widget.dataOverride ?? widget.orderDoc.data() ?? <String, dynamic>{};
    _loadBumpedItems();
  }

  @override
  void didUpdateWidget(OdooKdsCard old) {
    super.didUpdateWidget(old);
    final previousData = _data;
    _data = widget.dataOverride ?? widget.orderDoc.data() ?? <String, dynamic>{};
    final prevItems = previousData['items'] as List? ?? previousData['orderItems'] as List?;
    final newItems = _data['items'] as List? ?? _data['orderItems'] as List?;
    final itemsChanged = !listEquals(prevItems, newItems) ||
        !listEquals(previousData['cancelledItems'] as List?, _data['cancelledItems'] as List?) ||
        previousData['addOnRound'] != _data['addOnRound'] ||
        previousData['addOnRevision'] != _data['addOnRevision'] ||
        previousData['hasActiveAddOns'] != _data['hasActiveAddOns'];
    final completedChanged =
        !listEquals(previousData['completedItems'] as List?, _data['completedItems'] as List?) ||
        !listEquals(previousData['completedItemLineIds'] as List?, _data['completedItemLineIds'] as List?);
    final statusChanged = previousData['status'] != _data['status'] ||
        previousData['orderStatus'] != _data['orderStatus'];
    if (widget.orderDoc.id != old.orderDoc.id ||
        completedChanged ||
        itemsChanged ||
        statusChanged) {
      _loadBumpedItems();
    }
  }

  void _loadBumpedItems() {
    _bumpedItems.clear();
    _bumpedLineIds.clear();
    final completed = KdsData.list(_data['completedItems']);
    for (final idx in completed) {
      final parsed = KdsData.intValue(idx, fallback: -1);
      if (parsed >= 0) _bumpedItems.add(parsed);
    }
    final completedLineIds = KdsData.list(_data['completedItemLineIds']);
    for (final id in completedLineIds) {
      final clean = id.toString().trim();
      if (clean.isNotEmpty) _bumpedLineIds.add(clean);
    }

    // Scan individual items for completion status (robustness sync)
    final itemsList = KdsData.mapList(_data['items'] ?? _data['orderItems']);
    for (int i = 0; i < itemsList.length; i++) {
      final item = itemsList[i];
      if (KdsData.isItemCancelled(item)) {
        // EC-KDS-5 FIX: Ensure cancelled items are never tracked as bumped
        _bumpedItems.remove(i);
        final lineId = _lineIdForItem(item);
        if (lineId != null) _bumpedLineIds.remove(lineId);
        continue;
      }
      final isItemCompleted = item['kdsCompleted'] == true || item['completed'] == true;
      if (isItemCompleted) {
        _bumpedItems.add(i);
        final lineId = _lineIdForItem(item);
        if (lineId != null && lineId.isNotEmpty) {
          _bumpedLineIds.add(lineId);
        }
      }
    }
  }

  String? _lineIdForItem(Map<String, dynamic> item) {
    for (final key in const [
      'lineId',
      'itemLineId',
      'orderLineId',
      'cartLineId',
    ]) {
      final value = item[key]?.toString().trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  String _itemSyncKey(int index, Map<String, dynamic> item) {
    final lineId = _lineIdForItem(item);
    if (lineId != null) return lineId;
    final itemName = (item['name'] ?? item['title'] ?? 'item').toString().trim();
    return '${itemName}_index:$index';
  }

  bool _isItemBumped(int index, Map<String, dynamic> item) {
    // EC-KDS-5 FIX: Cancelled items must NEVER show as bumped
    if (KdsData.isItemCancelled(item)) return false;
    if (item['kdsCompleted'] == true || item['completed'] == true) return true;
    final lineId = _lineIdForItem(item);
    if (lineId != null) return _bumpedLineIds.contains(lineId);
    return _bumpedItems.contains(index);
  }

  Future<void> _bumpItem(int index, Map<String, dynamic> item) async {
    final syncKey = _itemSyncKey(index, item);
    if (_syncingItems.contains(syncKey)) return;
    if (KdsData.isItemCancelled(item) ||
        index >= KdsData.mapList(_data['items'] ?? _data['orderItems']).length) {
      return;
    }
    final lineId = _lineIdForItem(item);
    final bool wasBumped = _isItemBumped(index, item);

    // Optimistic UI update
    setState(() {
      _syncingItems.add(syncKey);
      if (lineId != null) {
        wasBumped ? _bumpedLineIds.remove(lineId) : _bumpedLineIds.add(lineId);
      } else {
        wasBumped ? _bumpedItems.remove(index) : _bumpedItems.add(index);
      }
    });

    try {
      final userScope = context.read<UserScopeService>();
      await context.read<PosService>().updateKdsItemStatus(
            orderId: widget.orderDoc.id,
            itemIndex: index,
            lineId: lineId,
            completed: !wasBumped,
            userScope: userScope,
          );
    } catch (e) {
      if (ConnectionUtils.isOfflineError(e)) {
        // Edge-first resilience: preserve optimistic bump state during weak Wi-Fi or timeout.
        // Never block line cooks with a modal error dialog.
        AppLogger.warning('KDS: Item bump succeeded locally (weak Wi-Fi/offline, will sync automatically): $e');
        if (mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Dish marked ${!wasBumped ? "completed" : "active"} (offline mode — syncing in background)',
                style: const TextStyle(fontSize: 12),
              ),
              duration: const Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
              backgroundColor: const Color(0xFF333333),
            ),
          );
        }
      } else {
        // Revert only on fatal/structural validation failure
        if (mounted) {
          setState(() {
            _loadBumpedItems();
          });
          showAppErrorDialog(
            context,
            Exception(
                'Could not update dish status: ${PosService.displayDishStatusError(e)}'),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _syncingItems.remove(syncKey));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final rawStatus = _data['status']?.toString() ?? 'pending';
    final stage = PosService.getOrderStatus(_data);
    final items = KdsData.mapList(_data['items'] ?? _data['orderItems']);
    final cancelledItems = KdsData.mapList(_data['cancelledItems']);
    final orderNotes = _data['notes']?.toString() ?? _data['specialInstructions']?.toString() ?? '';

    int elapsed;
    if (widget.isRecall && KdsData.dateTime(_data['servedAt']) != null) {
      elapsed = KdsData.elapsedMinutes(_data['servedAt'], now: widget.now);
    } else if (_data['hasActiveAddOns'] == true && _data['lastUpdated'] != null) {
      // EC-KDS-4 FIX: For add-on rounds, measure from lastUpdated instead of original timestamp
      elapsed = KdsData.elapsedMinutes(_data['lastUpdated'], now: widget.now);
    } else {
      elapsed = KdsData.elapsedMinutes(_data['timestamp'], now: widget.now);
    }

    // Order metadata
    final orderNum = OrderNumberHelper.getDisplayNumber(
      _data,
      orderId: widget.orderDoc.id,
    );
    final orderNumLabel =
        orderNum == OrderNumberHelper.loadingText || orderNum.startsWith('#')
            ? orderNum
            : '#$orderNum';
    final tableName = _data['tableName']?.toString() ?? '';
    final tablePrefix = tableName.isNotEmpty ? tableName : 'Order';
    final previousTableName = _data['previousTableName']?.toString() ?? '';
    // Display name: prefer displayName > name split, never show email
    final rawCreatedBy =
        _data['createdBy']?.toString() ?? _data['staffName']?.toString() ?? '';
    final createdBy = _cleanName(rawCreatedBy);
    final guestCount = KdsData.intValue(
      _data['guestCount'] ?? _data['numberOfGuests'],
      fallback: 1,
    );
    // Order type + source
    final orderType =
        (_data['Order_type'] ?? _data['orderType'] ?? '').toString();
    final source = KdsData.source(_data);
    final orderSource = _data['orderSource']?.toString();
    final bool isQrOrder = orderSource == 'qr_table' || source == 'qr_table';
    final hasActiveAddOns = _data['hasActiveAddOns'] == true;
    final addOnRound = KdsData.intValue(_data['addOnRound']);
    final previousItemCount = hasActiveAddOns
        ? KdsData.intValue(_data['previousItemCount'], fallback: 0)
        : 0;
    final isOfflineQueued = _data['offlineSyncStatus'] == 'pending_upload' ||
        _data['requiresOrderNumberReconciliation'] == true;

    // Card visual state
    final isCancelled = stage == AppConstants.statusCancelled;
    final cardStatus = _cardStatus(stage, _data);
    final awaitingChefDecision = PosService.requiresKitchenDecision(_data);
    final decisionSecondsRemaining =
        PosService.getKitchenDecisionSecondsRemaining(_data, now: widget.now);

    final scheduledDateTime = PosOrderLifecycle.scheduledTimeFromData(_data);
    final isFutureScheduled = PosOrderLifecycle.isFutureScheduled(_data, now: widget.now);
    final bool isPreCooked = _data['isPreCooked'] == true;
    final bool isBulkOrder = _data['bulkOrderId'] != null &&
        _data['bulkOrderId'].toString().trim().isNotEmpty;

    String scheduledCountdown = '';
    if (scheduledDateTime != null) {
      final diff = scheduledDateTime.difference(widget.now);
      if (diff.isNegative) {
        scheduledCountdown = 'Due now';
      } else if (diff.inDays >= 1) {
        scheduledCountdown = 'In ${diff.inDays}d';
      } else if (diff.inHours >= 1) {
        scheduledCountdown = 'In ${diff.inHours}h';
      } else {
        scheduledCountdown = 'In ${diff.inMinutes}m';
      }
    }

    final isNew = cardStatus == _KdsCardStatus.toCook &&
        (stage == AppConstants.statusPending ||
            rawStatus == AppConstants.statusNeedsAssignment ||
            rawStatus == 'placed' ||
            rawStatus == 'ready');

    final isFresh = elapsed < 5 &&
        !hasActiveAddOns &&
        !widget.isDuplicate &&
        !isCancelled &&
        !isNew;

    // Border color
    final Color borderColor;
    final double borderWidth;
    if (isCancelled) {
      borderColor = Colors.red;
      borderWidth = 3.0;
    } else if (isOfflineQueued) {
      borderColor = Colors.amber.shade700;
      borderWidth = 2.5;
    } else if (widget.isDuplicate || hasActiveAddOns) {
      borderColor = const Color(0xFFE91E8C); // Magenta/Pink — add-on
      borderWidth = 2.5;
    } else if (isFutureScheduled) {
      borderColor = Colors.deepPurpleAccent;
      borderWidth = 2.0;
    } else if (isNew) {
      borderColor = const Color(0xFF2196F3); // Blue — New order
      borderWidth = 2.5; // Slightly thicker to stand out
    } else {
      borderColor = colors.border;
      borderWidth = 1;
    }

    // Header BG color
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color headerBg;
    if (isCancelled) {
      headerBg =
          isDark ? Colors.red.withValues(alpha: 0.2) : Colors.red.shade50;
    } else if (isOfflineQueued) {
      headerBg = isDark
          ? Colors.amber.withValues(alpha: 0.18)
          : const Color(0xFFFFF7E0);
    } else if (widget.isDuplicate || hasActiveAddOns) {
      headerBg = isDark
          ? const Color(0xFFE91E8C).withValues(alpha: 0.2)
          : const Color(0xFFFCE4F0);
    } else if (isFutureScheduled) {
      headerBg = isDark
          ? Colors.deepPurple.withValues(alpha: 0.18)
          : const Color(0xFFF3E5F5);
    } else if (isNew) {
      headerBg =
          isDark ? Colors.blue.withValues(alpha: 0.2) : const Color(0xFFE3F2FD);
    } else if (isFresh) {
      headerBg = isDark
          ? Colors.green.withValues(alpha: 0.2)
          : const Color(0xFFE6F4EA);
    } else {
      headerBg = colors.surfaceSubtle;
    }

    final cardBodyContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
            // ─── CARD HEADER (row 1): Table · Staff · Guests ─────────
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: headerBg,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(7),
                  topRight: Radius.circular(7),
                ),
                border: Border(
                    bottom: BorderSide(
                        color: borderColor.withValues(alpha: 0.4), width: 0.5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Row 1: Table + order number + source badge + guest count
                  Row(
                    children: [
                      // Table + order number (bold)
                      Expanded(
                        child: Text(
                          isCancelled
                              ? '$tablePrefix ($orderNumLabel) CANCELLED'
                              : '$tablePrefix ($orderNumLabel)',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: isCancelled
                                ? Colors.red
                                : (isNew ? colors.primary : colors.textPrimary),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        flex: 2,
                        child: _buildHeaderBadges(
                          isNew: isNew,
                          isOfflineQueued: isOfflineQueued,
                          source: source,
                          isQrOrder: isQrOrder,
                          guestCount: guestCount,
                          isBulkOrder: isBulkOrder,
                          isPreCooked: isPreCooked,
                          isScheduled: isFutureScheduled,
                          scheduledCountdown: scheduledCountdown,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  // Row 2: Staff name + order type
                  Row(
                    children: [
                      Icon(Icons.person_outline,
                          size: 13, color: colors.textMuted),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          createdBy,
                          style: TextStyle(
                              fontSize: 12, color: colors.textSecondary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (orderType.isNotEmpty)
                        Flexible(
                          child: Text(
                            _orderTypeLabel(orderType),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11,
                                color: colors.textMuted,
                                fontWeight: FontWeight.w600),
                          ),
                        ),
                    ],
                  ),
                  // ── Table transfer indicator ──
                  if (previousTableName.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          Icon(Icons.swap_horiz,
                              size: 12, color: Colors.orange[700]),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              '← from $previousTableName',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.orange[700],
                                fontStyle: FontStyle.italic,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),

            // ─── SUB-HEADER (row 2): Status badge + Timer ────────────
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildStatusBadge(cardStatus),
                          if (awaitingChefDecision) ...[
                            const SizedBox(width: 6),
                            _buildChefDecisionBadge(decisionSecondsRemaining),
                          ],
                          if (hasActiveAddOns && addOnRound > 0) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE91E8C)
                                    .withValues(alpha: 0.12),
                                border:
                                    Border.all(color: const Color(0xFFE91E8C)),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '+R$addOnRound',
                                style: const TextStyle(
                                    fontSize: 10,
                                    color: Color(0xFFE91E8C),
                                    fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _buildTimerBadge(elapsed),
                ],
              ),
            ),

            if (RafeeqDeliveryService.isRafeeqOrder(_data)) ...[
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: RafeeqDeliveryStatusCard(
                  orderId: widget.orderDoc.id,
                  orderData: _data,
                  compact: true,
                ),
              ),
            ],

            if (orderNotes.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                        color: Colors.amber.shade700.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.notes, size: 14, color: Colors.amber[800]),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          orderNotes,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Colors.amber[900],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            if (scheduledDateTime != null && isFutureScheduled)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.deepPurple.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                        color: Colors.deepPurple.shade400.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.event_note_rounded, size: 14, color: Colors.deepPurple),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Scheduled for ${scheduledDateTime.day.toString().padLeft(2, '0')}/${scheduledDateTime.month.toString().padLeft(2, '0')}/${scheduledDateTime.year} ${scheduledDateTime.hour.toString().padLeft(2, '0')}:${scheduledDateTime.minute.toString().padLeft(2, '0')} ($scheduledCountdown). Tap "Fire to Kitchen Now" below to start prep immediately.',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.deepPurple.shade800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            if (isPreCooked)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.teal.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                        color: Colors.teal.shade400.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.inventory_2_outlined, size: 14, color: Colors.teal),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Pre-cooked dishes from Central Kitchen stored at branch. Warming & packing only (no raw cooking needed).',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.teal.shade800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

        // ─── DIVIDER ─────────────────────────────────────────────
        Divider(height: 1, thickness: 1, color: colors.border),

        // ─── ITEMS LIST ──────────────────────────────────────────
        if (widget.isGrid)
          Expanded(
            child: _buildItemsList(items, cancelledItems, hasActiveAddOns,
                previousItemCount, stage),
          )
        else
          _buildItemsList(items, cancelledItems, hasActiveAddOns,
              previousItemCount, stage),
      ],
    );

    final tappableBody = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: cardBodyContent,
    );

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: borderWidth),
        boxShadow: colors.panelShadow(blur: 8, y: 3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ─── TAPPABLE BODY (Header + Items) ─────────────────────
          if (widget.isGrid)
            Expanded(child: tappableBody)
          else
            tappableBody,

          // ─── ACTION BUTTON ───────────────────────────────────────
          // Direct sibling: zero gesture competition, single-tap instant!
          _buildActionButton(),
        ],
      ),
    );
  }

  /// Whether the order is stale (active but ≥4 h of inactivity). Uses the
  /// most recent of all known activity timestamps — not just creation time.
  /// Excludes paid orders to prevent showing Force Cancel on paid tickets.
  bool get _isStaleOrder {
    return PosService.isStaleOrderData(
      _data,
      now: widget.now.toUtc(),
    );
  }

  bool get _isCriticallyStaleOrder {
    return PosService.isCriticallyStaleOrderData(
      _data,
      now: widget.now.toUtc(),
    );
  }

  String _staleAgeLabel() {
    // Use the same multi-timestamp basis as _isStaleOrder for consistency.
    final elapsed = PosService.staleElapsedMinutes(
      _data,
      now: widget.now.toUtc(),
    );
    if (elapsed >= 1440) {
      final days = elapsed ~/ 1440;
      final hours = (elapsed % 1440) ~/ 60;
      return hours > 0 ? '${days}d ${hours}h' : '${days}d';
    }
    final hours = elapsed ~/ 60;
    final minutes = elapsed % 60;
    return minutes > 0 ? '${hours}h ${minutes}m' : '${hours}h';
  }

  Widget _buildHeaderBadges({
    required bool isNew,
    required bool isOfflineQueued,
    required String source,
    required bool isQrOrder,
    required int guestCount,
    required bool isBulkOrder,
    bool isPreCooked = false,
    bool isScheduled = false,
    String scheduledCountdown = '',
  }) {
    final colors = context.appColors;
    return Align(
      alignment: Alignment.centerRight,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        physics: const ClampingScrollPhysics(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isScheduled && scheduledCountdown.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.deepPurple.withValues(alpha: 0.15),
                  border:
                      Border.all(color: Colors.deepPurple, width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'SCHEDULED: $scheduledCountdown',
                  style: const TextStyle(
                    color: Colors.deepPurple,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            if (isPreCooked)
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.teal.withValues(alpha: 0.15),
                  border:
                      Border.all(color: Colors.teal, width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'PRE-COOKED (CK)',
                  style: TextStyle(
                    color: Colors.teal,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            if (isBulkOrder)
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFE040FB).withValues(alpha: 0.15),
                  border:
                      Border.all(color: const Color(0xFFE040FB), width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'BULK ORDER',
                  style: TextStyle(
                    color: Color(0xFFC51162),
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            if (isNew)
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF2196F3).withValues(alpha: 0.15),
                  border:
                      Border.all(color: const Color(0xFF2196F3), width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text(
                  'NEW ORDER',
                  style: TextStyle(
                    color: Color(0xFF1976D2),
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            if (isOfflineQueued)
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.18),
                  border: Border.all(color: Colors.amber.shade700, width: 1.3),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_upload_outlined,
                        size: 10, color: Colors.amber.shade900),
                    const SizedBox(width: 3),
                    Text(
                      'SYNCING',
                      style: TextStyle(
                        color: Colors.amber.shade900,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ],
                ),
              ),
            if (source.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(left: 4),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color:
                      KDSConfig.getSourceColor(source).withValues(alpha: 0.12),
                  border: Border.all(color: KDSConfig.getSourceColor(source)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  KDSConfig.getSourceLabel(source),
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    color: KDSConfig.getSourceColor(source),
                  ),
                ),
              ),
            if (isQrOrder)
              Container(
                margin: const EdgeInsets.only(left: 4),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.cyan.withValues(alpha: 0.15),
                  border: Border.all(color: Colors.cyan),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.phone_android, size: 9, color: Colors.cyan),
                    SizedBox(width: 2),
                    Text(
                      'QR TABLE',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: Colors.cyan,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(width: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.group_outlined, size: 14, color: colors.textMuted),
                const SizedBox(width: 2),
                Text('$guestCount',
                    style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                        fontWeight: FontWeight.w600)),
              ],
            ),
            // STALE ORDER BADGE — shown for active orders older than 4 hours.
            // Critical (24h+) badge blinks to demand attention.
            if (_isStaleOrder) ...[
              const SizedBox(width: 4),
              Container(
                margin: const EdgeInsets.only(right: 4),
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: _isCriticallyStaleOrder
                      ? Colors.red.withValues(alpha: 0.18)
                      : Colors.deepOrange.withValues(alpha: 0.15),
                  border: Border.all(
                    color: _isCriticallyStaleOrder
                        ? Colors.red
                        : Colors.deepOrange,
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 10,
                      color: _isCriticallyStaleOrder
                          ? Colors.red
                          : Colors.deepOrange,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      'STALE ${_staleAgeLabel()}',
                      style: TextStyle(
                        color: _isCriticallyStaleOrder
                            ? Colors.red
                            : Colors.deepOrange,
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(width: 8),
            Tooltip(
              message: 'Print KOT',
              child: InkWell(
                onTap: () async {
                  try {
                    await PrintingService.printKOT(context, widget.orderDoc,
                        forceReprint: true);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('KOT sent to printer'),
                        backgroundColor: Colors.green,
                        duration: Duration(seconds: 1),
                      ),
                    );
                  } catch (e) {
                    if (!mounted) return;
                    showAppErrorDialog(
                      context,
                      Exception(
                        'Could not print KOT: ${PosService.displayError(e)}',
                      ),
                    );
                  }
                },
                borderRadius: BorderRadius.circular(4),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(4),
                    border:
                        Border.all(color: Colors.green.withValues(alpha: 0.2)),
                  ),
                  child: const Icon(Icons.print, size: 16, color: Colors.green),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItemsList(
      List<Map<String, dynamic>> items,
      List<Map<String, dynamic>> cancelledItems,
      bool hasActiveAddOns,
      int previousItemCount,
      String status) {
    final colors = context.appColors;
    final isCancelled = status == AppConstants.statusCancelled;
    final isOrderServed = status == AppConstants.statusServed ||
        status == 'completed' ||
        status == AppConstants.statusPaid ||
        status == AppConstants.statusCollected ||
        status == AppConstants.statusPickedUp;

    // Combine active and cancelled items for display
    final allItems = <Map<String, dynamic>>[...items, ...cancelledItems];

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      shrinkWrap: !widget.isGrid,
      physics: widget.isGrid ? null : const NeverScrollableScrollPhysics(),
      itemCount: allItems.length,
      itemBuilder: (context, idx) {
        final item = allItems[idx];
        final name = item['name']?.toString() ?? 'Item';
        final qty = (item['quantity'] ?? 1).toString();
        final bool isItemCancelled =
            KdsData.isItemCancelled(item) || idx >= items.length;

        final isBumped = _isItemBumped(idx, item);
        final syncKey = _itemSyncKey(idx, item);
        final isSyncingItem = _syncingItems.contains(syncKey);
        final isCurrentAddOn =
            !isItemCancelled && hasActiveAddOns && idx >= previousItemCount;
        final isPreviousRoundDish =
            hasActiveAddOns && previousItemCount > 0 && idx < previousItemCount;
        final bool isPreparing = status == AppConstants.statusPreparing ||
            status == AppConstants.statusPending;
        final bool isDishServed = isOrderServed || (!isPreparing && isBumped);
        final bool isCrossed = isPreviousRoundDish || isDishServed;
        final bool isStationFilterActive =
            widget.selectedStation != 'All Stations' &&
            widget.selectedStation != 'All';
        final bool isItemForSelectedStation = !isStationFilterActive ||
            KdsData.isItemForStation(item, widget.selectedStation);
        final canBumpItem = !isItemCancelled &&
            !isCancelled &&
            !isOrderServed &&
            !isSyncingItem &&
            !isPreviousRoundDish &&
            (!isStationFilterActive || isItemForSelectedStation);
        final String itemStationLabel = (item['station'] ??
                item['kitchenStation'] ??
                item['category'] ??
                '')
            .toString()
            .trim();

        final itemRowWidget = GestureDetector(
          onTap: canBumpItem ? () => _bumpItem(idx, item) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Qty — bigger, bolder
                SizedBox(
                  width: 44,
                  child: Text(
                    '${qty}x',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: isItemCancelled
                          ? Colors.red.shade300
                          : (isCrossed ? colors.textMuted : colors.textSecondary),
                      decoration: (isCrossed || isItemCancelled)
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isItemCancelled ? '$name (CANCELLED)' : name,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: isCurrentAddOn
                              ? FontWeight.w800
                              : FontWeight.w600,
                          color: (isCancelled || isItemCancelled)
                              ? Colors.red.shade400
                              : isCrossed
                                  ? colors.textMuted
                                  : isCurrentAddOn
                                      ? const Color(0xFFE91E8C)
                                      : colors.textPrimary,
                          decoration: (isCrossed || isCancelled || isItemCancelled)
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                      if (item['isPreCooked'] == true)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: Colors.teal.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: Colors.teal.withValues(alpha: 0.35),
                                width: 0.8,
                              ),
                            ),
                            child: const Text(
                              'PRE-COOKED (CENTRAL KITCHEN) - WARMING ONLY',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: Colors.teal,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ),
                        ),
                      if (isStationFilterActive && isItemForSelectedStation)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: colors.primary.withValues(alpha: 0.35),
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              widget.selectedStation.toUpperCase(),
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: colors.primary,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ),
                        ),
                      if (isStationFilterActive && !isItemForSelectedStation)
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Text(
                            itemStationLabel.isNotEmpty
                                ? '[Station: $itemStationLabel] (Other Station — Read Only)'
                                : '[Other Station — Read Only]',
                            style: TextStyle(
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                      // ── Kitchen Notes ──
                      if (item['notes'] != null &&
                          item['notes'].toString().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            '⚠ ${item['notes']}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFFFF8F00),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      // ── Add-ons Display ──
                      if (KdsData.addonLabels(item['addons']).isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4, left: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: KdsData.addonLabels(item['addons'])
                                .map((addon) {
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 3,
                                      height: 3,
                                      decoration: BoxDecoration(
                                        color: Theme.of(context).brightness ==
                                                Brightness.dark
                                            ? colors.textMuted
                                            : colors.textSecondary,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        addon,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Theme.of(context).brightness ==
                                                  Brightness.dark
                                              ? colors.textSecondary
                                              : colors.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                    ],
                  ),
                ),
                // Bumped checkmark
                if (isSyncingItem) ...[
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.primary,
                    ),
                  ),
                ] else if (isBumped && !isItemCancelled) ...[
                  const SizedBox(width: 4),
                  const Icon(Icons.check_circle,
                      size: 16, color: Color(0xFF4CAF50)),
                ],
                // NEW badge for add-on items
                if (isCurrentAddOn && !isBumped && !isItemCancelled)
                  Container(
                    margin: const EdgeInsets.only(left: 4, top: 2),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE91E8C).withValues(alpha: 0.1),
                      border: Border.all(color: const Color(0xFFE91E8C)),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text('NEW',
                        style: TextStyle(
                            fontSize: 9,
                            color: Color(0xFFE91E8C),
                            fontWeight: FontWeight.w800)),
                  ),
              ],
            ),
          ),
        );

        if (isStationFilterActive && !isItemForSelectedStation) {
          return Opacity(opacity: 0.40, child: itemRowWidget);
        }
        return itemRowWidget;
      },
    );
  }

  Widget _buildStatusBadge(_KdsCardStatus cs) {
    String label;
    Color bg;
    switch (cs) {
      case _KdsCardStatus.toCook:
        label = 'To cook';
        bg = const Color(0xFFE0E0E0);
        break;
      case _KdsCardStatus.ready:
        label = 'Ready';
        bg = const Color(0xFFBBDEFB);
        break;
      case _KdsCardStatus.completed:
        label = 'Served';
        bg = const Color(0xFFC8E6C9);
        break;
      case _KdsCardStatus.cancelled:
        label = 'CANCELLED';
        bg = Colors.red.shade200;
        break;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Text(label,
          style: TextStyle(
              fontSize: 12,
              color: ThemeData.estimateBrightnessForColor(bg) == Brightness.dark
                  ? Colors.white
                  : const Color(0xFF1F2937),
              fontWeight: FontWeight.w500)),
    );
  }

  Widget _buildTimerBadge(int elapsed) {
    final String timeText;
    if (elapsed >= 60) {
      final hours = elapsed ~/ 60;
      final mins = elapsed % 60;
      timeText = mins > 0 ? '${hours}h $mins\'' : '${hours}h';
    } else {
      timeText = "$elapsed'";
    }

    if (elapsed >= 10) {
      // Red urgent pill
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
            color: Colors.red, borderRadius: BorderRadius.circular(12)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.schedule, size: 12, color: Colors.white),
            const SizedBox(width: 4),
            Text(timeText,
                style: const TextStyle(
                    fontSize: 12,
                    color: Colors.white,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      );
    } else {
      // Normal clock icon + text
      final Color iconColor =
          elapsed >= 5 ? const Color(0xFFF57C00) : const Color(0xFF888888);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.schedule, size: 14, color: iconColor),
          const SizedBox(width: 4),
          Text(
            timeText,
            style: TextStyle(
                fontSize: 13, color: iconColor, fontWeight: FontWeight.w500),
          ),
        ],
      );
    }
  }

  Widget _buildChefDecisionBadge(int? secondsRemaining) {
    final label = secondsRemaining == null
        ? 'AWAITING CHEF'
        : 'AUTO IN ${secondsRemaining.clamp(0, 999)}s';
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.12),
        border: Border.all(color: colors.primary),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          color: colors.primary,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildActionButton() {
    final userScope = context.watch<UserScopeService>();
    final canApproveCancellation = PosService.canApproveCancellation(userScope);
    final hasPendingCancellation =
        PosService.hasPendingCancellationRequest(_data);
    if (hasPendingCancellation) {
      return _buildCancellationRequestActions(canApproveCancellation);
    }

    final isFutureScheduled = PosOrderLifecycle.isFutureScheduled(_data, now: widget.now);
    if (!widget.isRecall && isFutureScheduled) {
      final isPreCooked = _data['isPreCooked'] == true;
      return _decisionBtn(
        label: isPreCooked ? '🔥 Move to Ready / Warming' : '🔥 Fire to Kitchen Now',
        icon: Icons.local_fire_department_rounded,
        color: Colors.deepOrange.shade800,
        action: _kdsFireNowAction,
      );
    }

    // Determine aggregator rider mode for this order.
    // This is needed to show the correct button label when the order is ready.
    final aggregatorCharge = AggregatorService.calculateOrderCharge(
      _data,
      configs: widget.aggregatorConfigs,
    );
    final usesAggregatorRider = aggregatorCharge.isThirdPartyRiderFlow;

    // Aggregator orders in 'pending' need manual kitchen acceptance (when
    // auto-accept is off). They use the same Reject / Accept decision UI.
    final isAggregatorPending = _data['isAggregatorOrder'] == true &&
        PosOrderLifecycle.stageFromData(_data) == AppConstants.statusPending;

    if (!widget.isRecall &&
        (PosService.requiresKitchenDecision(_data) || isAggregatorPending)) {
      return _buildPendingDecisionActions();
    }

    // CRITICALLY STALE ORDER (24h+): show a Force Cancel button for managers.
    // This gives a zero-friction way to clear completely abandoned orders
    // without going through the normal cancel-reason dialog.
    // canApproveCancellation already covers manager / admin / super-admin roles.
    if (_isCriticallyStaleOrder && canApproveCancellation && !widget.isRecall) {
      final isPaid = PosOrderLifecycle.isPaymentCaptured(_data);
      if (isPaid) {
        final type = PosOrderLifecycle.orderTypeFromData(_data);
        final terminalStatus = PosOrderLifecycle.terminalStatusForOrderType(type);
        return _decisionBtn(
          label: 'Mark Complete (Stale)',
          icon: Icons.check_circle_outline,
          color: Colors.green.shade900,
          action: terminalStatus,
        );
      } else {
        return _decisionBtn(
          label: 'Force Cancel (Stale)',
          icon: Icons.delete_sweep_rounded,
          color: Colors.red.shade900,
          action: _kdsForceStaleCancel,
        );
      }
    }

    // Resolve the primary action label/state from lifecycle.
    Map<String, String>? action = PosService.getKdsPrimaryAction(
      _data,
      isRecall: widget.isRecall,
    );

    // PosOrderLifecycle provides the central single source of truth for
    // action labels and states across all order types (including aggregator handoffs).

    final canRequestCancellation =
        !widget.isRecall &&
        !PosOrderLifecycle.isCancelled(_data) &&
        (PosService.canCreateCancellationRequest(_data) || canApproveCancellation);
    if (action == null) {
      return canRequestCancellation
          ? _actionBtn(
              canApproveCancellation ? 'Cancel Order' : 'Request Cancel',
              Colors.red.shade700,
              _kdsCancelOrderAction,
            )
          : const SizedBox.shrink();
    }

    final actionState = action['state'] ?? 'primary';
    final isDisabled = actionState == 'disabled';
    final colors = context.appColors;
    Color color;
    switch (actionState) {
      case 'danger':
        color = Colors.red.shade700;
        break;
      case 'warning':
        color = const Color(0xFFF57C00);
        break;
      case 'success':
        color = const Color(0xFF28A745);
        break;
      case 'disabled':
        color = const Color(0xFF9E9E9E);
        break;
      default:
        color = usesAggregatorRider &&
                action['nextStatus'] == AppConstants.statusPickedUp
            ? const Color(0xFF1565C0)   // Deep blue for aggregator handoff
            : colors.primary;
        break;
    }

    if (canRequestCancellation && !isDisabled) {
      return _buildPrimaryAndCancelActions(
        action: action,
        primaryColor: color,
        canApproveCancellation: canApproveCancellation,
      );
    }

    return _actionBtn(
      action['label'] ?? '',
      color,
      action['nextStatus'] ?? '',
      enabled: !isDisabled,
    );
  }

  Widget _buildPendingDecisionActions() {
    return Container(
      decoration: const BoxDecoration(
        borderRadius: BorderRadius.only(
          bottomLeft: Radius.circular(7),
          bottomRight: Radius.circular(7),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _decisionBtn(
              label: 'Reject',
              icon: Icons.close_rounded,
              color: Colors.red.shade700,
              action: _kdsRejectPendingAction,
            ),
          ),
          Expanded(
            child: _decisionBtn(
              label: 'Accept',
              icon: Icons.check_rounded,
              color: const Color(0xFF2E7D32),
              action: AppConstants.statusPreparing,
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionBtn(
    String label,
    Color color,
    String nextStatus, {
    bool enabled = true,
  }) {
    return Material(
      color: color,
      borderRadius: const BorderRadius.only(
        bottomLeft: Radius.circular(7),
        bottomRight: Radius.circular(7),
      ),
      child: InkWell(
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(7),
          bottomRight: Radius.circular(7),
        ),
        onTap: (!enabled || widget.isProcessing)
            ? null
            : () => widget.onStatusUpdate(nextStatus),
        child: Container(
          width: double.infinity,
          height: 38,
          alignment: Alignment.center,
          child: widget.isProcessing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      color: Colors.white, strokeWidth: 2))
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label,
                        maxLines: 1,
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            letterSpacing: 0.5)),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildCancellationRequestActions(bool canApproveCancellation) {
    if (!canApproveCancellation) {
      return _actionBtn(
        'Cancel Pending',
        Colors.orange.shade700,
        '',
        enabled: false,
      );
    }
    return Row(
      children: [
        Expanded(
          child: _decisionBtn(
            label: 'Reject',
            icon: Icons.close_rounded,
            color: Colors.orange.shade700,
            action: _kdsRejectCancellationAction,
          ),
        ),
        Expanded(
          child: _decisionBtn(
            label: 'Approve',
            icon: Icons.check_rounded,
            color: Colors.red.shade700,
            action: _kdsApproveCancellationAction,
          ),
        ),
      ],
    );
  }

  Widget _buildPrimaryAndCancelActions({
    required Map<String, dynamic> action,
    required Color primaryColor,
    required bool canApproveCancellation,
  }) {
    return Row(
      children: [
        Expanded(
          child: _decisionBtn(
            label: canApproveCancellation ? 'Cancel' : 'Request',
            icon: Icons.cancel_outlined,
            color: Colors.red.shade700,
            action: _kdsCancelOrderAction,
          ),
        ),
        Expanded(
          child: _decisionBtn(
            label: action['label']?.toString() ?? 'Update',
            icon: Icons.arrow_forward_rounded,
            color: primaryColor,
            action: action['nextStatus']?.toString() ?? '',
          ),
        ),
      ],
    );
  }

  Widget _decisionBtn({
    required String label,
    required IconData icon,
    required Color color,
    required String action,
  }) {
    return Material(
      color: color,
      borderRadius: const BorderRadius.only(
        bottomLeft: Radius.circular(7),
        bottomRight: Radius.circular(7),
      ),
      child: InkWell(
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(7),
          bottomRight: Radius.circular(7),
        ),
        onTap: widget.isProcessing ? null : () => widget.onStatusUpdate(action),
        child: SizedBox(
          height: 42,
          child: Center(
            child: widget.isProcessing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: Colors.white),
                      const SizedBox(width: 6),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            maxLines: 1,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  _KdsCardStatus _cardStatus(String stage, Map<String, dynamic> data) {
    if (stage == 'cancelled') return _KdsCardStatus.cancelled;
    if (stage == AppConstants.statusServed || stage == 'completed') {
      return _KdsCardStatus.completed;
    }
    if (stage == AppConstants.statusPrepared || data['preparedAt'] != null || data['timestamps']?['prepared'] != null) {
      return _KdsCardStatus.ready;
    }
    return _KdsCardStatus.toCook;
  }

  /// Clean staff name — strips email addresses, shortens to first name + last initial
  String _cleanName(String raw) {
    if (raw.isEmpty) return 'Staff';
    // If it's an email, extract the part before @
    if (raw.contains('@')) {
      raw = raw.split('@').first.replaceAll(RegExp(r'[._]'), ' ').trim();
    }
    // C1 FIX: Use single-escaped \s+ to match whitespace, not literal backslash-s
    final parts =
        raw.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'Staff';
    final first =
        parts[0][0].toUpperCase() + parts[0].substring(1).toLowerCase();
    if (parts.length >= 2) {
      return '$first ${parts[1][0].toUpperCase()}.';
    }
    return first.length > 16 ? '${first.substring(0, 14)}…' : first;
  }

  /// Human-readable label for order type
  String _orderTypeLabel(String raw) {
    switch (raw.toLowerCase().trim()) {
      case 'dine_in':
      case 'dinein':
      case 'dine in':
        return 'Dine-In';
      case 'takeaway':
      case 'take_away':
      case 'take away':
        return 'Takeaway';
      case 'delivery':
        return 'Delivery';
      case 'talabat':
        return 'Talabat';
      case 'rafeeq':
        return 'Qore Delivery';
      case 'keeta':
        return 'Keeta';
      case 'snoonu':
        return 'Snoonu';
      default:
        if (raw.isEmpty) return '';
        return raw[0].toUpperCase() + raw.substring(1).toLowerCase();
    }
  }
}

class _BlinkingDot extends StatefulWidget {
  final Color color;
  const _BlinkingDot({required this.color});

  @override
  State<_BlinkingDot> createState() => _BlinkingDotState();
}

class _BlinkingDotState extends State<_BlinkingDot> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.3, end: 1.0).animate(_controller),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: widget.color,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
