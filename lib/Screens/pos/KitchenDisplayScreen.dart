// lib/Screens/pos/KitchenDisplayScreen.dart
// Odoo-style KDS — Exact Odoo Kitchen Display replica
// Tabs: All | To Cook | Ready | Scheduled | Recall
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
import '../../Widgets/pos_touch_keyboard.dart';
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
  final Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> Function(
    List<String> branchIds,
    DateTime dateStart,
  )? ordersStreamBuilder;
  final Stream<List<AggregatorConfig>>? aggregatorConfigsStream;
  final DateTime Function()? nowBuilder;
  final Future<bool> Function(
    BuildContext context,
    DocumentSnapshot<Map<String, dynamic>> orderDoc, {
    int? targetRound,
    bool forceReprint,
  })? printKotFn;
  final bool enableAudio;
  final Future<bool> Function({bool isAggregator})? onPlaySoundOverride;

  const KitchenDisplayScreen({
    super.key,
    this.ordersStreamBuilder,
    this.aggregatorConfigsStream,
    this.nowBuilder,
    this.printKotFn,
    this.enableAudio = true,
    this.onPlaySoundOverride,
  });

  @override
  State<KitchenDisplayScreen> createState() => _KitchenDisplayScreenState();
}

class _KitchenDisplayScreenState extends State<KitchenDisplayScreen>
    with WidgetsBindingObserver {
  static const String _kdsSoundPreferenceKey = 'kds_sound_enabled';
  AudioPlayer? _audioPlayer;
  Timer? _refreshTimer;
  late DateTime _kdsNow;
  late final ValueNotifier<DateTime> _nowNotifier;
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  int _previousOrderCount = -1;
  bool _isAudioEnabled = true;
  bool _userToggledAudio = false;
  String _dateRange = 'today';
  String _selectedStation = 'All Stations';
  final Map<String, bool> _processingOrders = {};
  final Set<String> _processedOrderIds = {};
  final Set<String> _alertedOrderIds = {};
  final Set<String> _scheduledDueAlertedOrderIds = {};
  Future<void> _soundQueue = Future.value();
  int _timerTickCounter = 0;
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
  final Map<String, String> _confirmedTransitionTargets = {};
  final Map<String, Timer> _confirmedTransitionTimers = {};
  /// Optimistic UI status overrides: immediately reflects new order status
  /// on button tap, allowing background writes without blocking or freezing KDS.
  final Map<String, String> _optimisticOrderStatuses = {};
  final Set<String> _optimisticDismissedOrderIds = {};

  DateTime _currentNow() => widget.nowBuilder?.call() ?? TimeUtils.nowQatar();

  Map<String, dynamic> _effectiveOrderData(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final rawData = doc.data() ?? <String, dynamic>{};
    final isDismissed = rawData['isKdsDismissed'] == true ||
        _optimisticDismissedOrderIds.contains(doc.id);
    final overrideStatus = _optimisticOrderStatuses[doc.id];
    if (overrideStatus == null ||
        overrideStatus == _kdsRejectCancellationAction) {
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
    final isRecallOverride = normalized == AppConstants.statusPreparing &&
        !PosOrderLifecycle.isCancelled(rawData);
    final rawTimestamps = rawData['timestamps'] is Map
        ? Map<String, dynamic>.from(rawData['timestamps'] as Map)
        : null;
    if (isRecallOverride && rawTimestamps != null) {
      rawTimestamps.remove('prepared');
      rawTimestamps.remove(AppConstants.statusPrepared);
      rawTimestamps.remove('served');
      rawTimestamps.remove(AppConstants.statusServed);
    }
    final effective = <String, dynamic>{
      ...rawData,
      'status': normalized,
      'orderStatus': stage,
      if (isDismissed) 'isKdsDismissed': true,
      if (normalized == AppConstants.statusPreparing)
        'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionAccepted,
      if (normalized == AppConstants.statusPrepared)
        'kitchenDecisionStatus': 'prepared',
    };
    if (isRecallOverride) {
      effective.remove('preparedAt');
      effective.remove('servedAt');
      effective.remove('completedAt');
      effective['completedItems'] = const <dynamic>[];
      effective['completedItemLineIds'] = const <String>[];
      for (final listKey in const ['items', 'orderItems']) {
        final rawList = rawData[listKey];
        if (rawList is List) {
          effective[listKey] = rawList.map((entry) {
            if (entry is Map) {
              final cloned = Map<String, dynamic>.from(entry);
              if (!KdsData.isItemCancelled(cloned)) {
                cloned['kdsCompleted'] = false;
                cloned['completed'] = false;
              }
              return cloned;
            }
            return entry;
          }).toList();
        }
      }
      if (rawTimestamps != null) {
        effective['timestamps'] = rawTimestamps;
      }
    }
    return effective;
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
  int _snapshotEffectGeneration = 0;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _pendingSnapshotAllDocs =
      const [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>>
      _pendingSnapshotActiveDocs = const [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>>
      _pendingSnapshotToCookDocs = const [];
  // H1 FIX: Suppress alert flood on stream reconnection. When the stream is
  // recreated (branch switch, date change, or network reconnect), all orders
  // appear as "new". This flag seeds the tracking sets silently on first load.
  bool _isInitialStreamLoad = true;

  bool _streamSyncScheduled = false;
  bool? _wasOnline;
  ConnectivityService? _connectivityService;
  Timer? _retryTimer;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _latestToCookDocs = [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _latestScheduledDocs = [];
  Timer? _autoAcceptTimer;
  StreamSubscription<List<AggregatorConfig>>? _aggregatorConfigSubscription;
  List<AggregatorConfig> _aggregatorConfigs = const [];

  @override
  void initState() {
    super.initState();
    _kdsNow = _currentNow();
    _nowNotifier = ValueNotifier<DateTime>(_kdsNow);
    if (widget.enableAudio) {
      try {
        _audioPlayer = AudioPlayer();
      } catch (_) {
        _audioPlayer = null;
      }
    }
    WidgetsBinding.instance.addObserver(this);
    _loadSoundPreference();
    _aggregatorConfigSubscription =
        (widget.aggregatorConfigsStream ?? AggregatorService().streamConfigs())
            .listen((configs) {
      if (!mounted) return;
      setState(() => _aggregatorConfigs = configs);
    }, onError: (error) {
      debugPrint('⚠️ KitchenDisplayScreen aggregator config error: $error');
    });
    _refreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = _currentNow();
      _nowNotifier.value = now;
      _timerTickCounter++;
      if (_timerTickCounter % 5 == 0) {
        bool scheduledJustBecameDue = false;
        bool triggeredDueSound = false;
        for (final doc in _latestScheduledDocs) {
          final data = _effectiveOrderData(doc);
          if (PosService.getOrderStatus(data) == AppConstants.statusCancelled) {
            continue;
          }
          if (!PosOrderLifecycle.isFutureScheduled(data, now: now) &&
              PosOrderLifecycle.isDueForKitchen(data, now: now)) {
            scheduledJustBecameDue = true;
            if (_scheduledDueAlertedOrderIds.add(doc.id) && !triggeredDueSound) {
              _playNewOrderSound(isAggregator: data['isAggregatorOrder'] == true);
              triggeredDueSound = true;
            }
          }
        }
        if (_latestToCookDocs.isNotEmpty) {
          final activeToCook = _latestToCookDocs
              .where((doc) =>
                  PosService.getOrderStatus(_effectiveOrderData(doc)) !=
                  AppConstants.statusCancelled)
              .toList();
          _checkDelayedAlerts(activeToCook, now: now);
          for (final doc in activeToCook) {
            final data = _effectiveOrderData(doc);
            final hasScheduled = data['scheduledTime'] != null ||
                data['scheduledFor'] != null ||
                data['scheduledAt'] != null ||
                data['restaurantEventDate'] != null ||
                data['eventDate'] != null;
            if (!hasScheduled) continue;
            if (!PosOrderLifecycle.isFutureScheduled(data, now: now) &&
                PosOrderLifecycle.isDueForKitchen(data, now: now) &&
                _scheduledDueAlertedOrderIds.add(doc.id) &&
                !triggeredDueSound) {
              _playNewOrderSound(isAggregator: data['isAggregatorOrder'] == true);
              triggeredDueSound = true;
            }
          }
        }
        // Rebuild KDS buckets immediately when a scheduled ticket enters its due
        // prep window or on every 15s cadence (for cancelled ticket 10m expiry).
        if (scheduledJustBecameDue || _timerTickCounter % 15 == 0) {
          setState(() => _kdsNow = now);
        } else {
          _kdsNow = now;
        }
      } else {
        _kdsNow = now;
      }
    });
    _autoAcceptTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || _latestToCookDocs.isEmpty) return;
      if (_connectivityService?.isOnline == false) return;
      final activeToCookDocs = _latestToCookDocs
          .where((doc) =>
              PosService.getOrderStatus(_effectiveOrderData(doc)) !=
              AppConstants.statusCancelled)
          .toList();
      _autoAcceptDueOrders(activeToCookDocs);
    });
  }

  Future<void> _loadSoundPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || _userToggledAudio) return;
      setState(() =>
          _isAudioEnabled = prefs.getBool(_kdsSoundPreferenceKey) ?? true);
    } catch (e) {
      debugPrint('⚠️ KDS: Failed to load sound preference: $e');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    // Subscribe to ConnectivityService cleanly without adding duplicate dependencies
    ConnectivityService? nextConnectivityService;
    try {
      nextConnectivityService =
          Provider.of<ConnectivityService>(context, listen: false);
    } catch (_) {
      nextConnectivityService = null;
    }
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
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      setState(() {
        _ensureStreamTarget(userScope, branchFilter,
            force: true, clearTracking: false);
      });
    }
  }

  void _onConnectivityChanged() {
    if (!mounted) return;
    final isOnline = _connectivityService?.isOnline ?? true;
    if (_wasOnline != null && !_wasOnline! && isOnline) {
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      setState(() {
        _ensureStreamTarget(userScope, branchFilter,
            force: true, clearTracking: false);
      });
    }
    _wasOnline = isOnline;
  }

  void _resetTrackingState() {
    _processedOrderIds.clear();
    _alertedOrderIds.clear();
    _scheduledDueAlertedOrderIds.clear();
    _autoAcceptingOrderIds.clear();
    _processingOrders.clear();
    _confirmedTransitions.clear();
    _confirmedTransitionTargets.clear();
    for (final timer in _confirmedTransitionTimers.values) {
      timer.cancel();
    }
    _confirmedTransitionTimers.clear();
    _optimisticOrderStatuses.clear();
    _optimisticDismissedOrderIds.clear();
    _processedAddOnRevisions.clear();
    _printedKotOrderIds.clear();
    _latestToCookDocs = const [];
    _latestScheduledDocs = const [];
    _previousOrderCount = -1;
    _lastSnapshotEffectSignature = '';
    _snapshotEffectGeneration++;
    _snapshotEffectsQueued = false;
    _isInitialStreamLoad = true;
    _dismissedStaleCount = 0;
  }

  /// Checks whether the Firestore stream needs to be recreated.
  /// When called from [build] ([fromBuild] == true), stream swaps and retry
  /// timer cancellations are deferred to a post-frame callback so build() stays
  /// side-effect free.
  void _ensureStreamTarget(
    UserScopeService userScope,
    BranchFilterService branchFilter, {
    bool force = false,
    bool clearTracking = true,
    bool fromBuild = false,
  }) {
    final branchIds = _effectiveKitchenBranchIds(userScope, branchFilter);
    final qatarToday = TimeUtils.startOfRestaurantDay(_currentNow());
    final cacheKey = branchIds.isEmpty
        ? ''
        : '${branchIds.join(',')}_${_dateRange}_${qatarToday.year}-${qatarToday.month}-${qatarToday.day}';
    final previousCacheKey = _lastCacheKey;
    final needsEmptyReset = branchIds.isEmpty && _ordersStream != null;
    final needsRebuild = needsEmptyReset ||
        (branchIds.isNotEmpty && (cacheKey != previousCacheKey || force));

    if (!needsRebuild) {
      return;
    }

    if (fromBuild) {
      if (!_streamSyncScheduled) {
        _streamSyncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _streamSyncScheduled = false;
          if (!mounted) return;
          final bf = Provider.of<BranchFilterService>(context, listen: false);
          final us = Provider.of<UserScopeService>(context, listen: false);
          setState(() {
            _ensureStreamTarget(us, bf, force: force, clearTracking: clearTracking);
          });
        });
      }
      return;
    }

    if (branchIds.isEmpty) {
      _retryTimer?.cancel();
      _ordersStream = null;
      _lastCacheKey = '';
      _resetTrackingState();
      return;
    }

    _retryTimer?.cancel();
    _lastCacheKey = cacheKey;
    _ordersStream = _buildOrdersStream(branchIds);

    // Only wipe tracking state when the query itself changed (branch/date
    // switch) or the caller explicitly requested a full reset.
    final queryChanged = cacheKey != previousCacheKey;
    if (queryChanged || (force && clearTracking)) {
      _resetTrackingState();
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
    final today = TimeUtils.startOfRestaurantDay(_currentNow());
    switch (_dateRange) {
      case 'yesterday':
        return TimeUtils.restaurantDateTime(
            today.year, today.month, today.day - 1);
      case 'week':
        return TimeUtils.restaurantDateTime(
            today.year, today.month, today.day - 7);
      default:
        return today;
    }
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _buildOrdersStream(
      List<String> branchIds) {
    final customBuilder = widget.ordersStreamBuilder;
    if (customBuilder != null) {
      return customBuilder(branchIds, _dateStart);
    }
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
    _searchCtrl.dispose();
    _nowNotifier.dispose();
    try {
      _audioPlayer?.dispose();
    } catch (_) {}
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

  Future<bool> _playNewOrderSound({
    bool force = false,
    bool isAggregator = false,
  }) {
    if (!_isAudioEnabled && !force) return Future.value(false);
    final next = _soundQueue.then((_) async {
      if ((!_isAudioEnabled && !force) || !mounted) return false;
      final override = widget.onPlaySoundOverride;
      if (override != null) {
        try {
          return await override(isAggregator: isAggregator);
        } catch (e) {
          debugPrint('⚠️ KDS custom sound override failed: $e');
          return false;
        }
      }
      final player = _audioPlayer;
      if (player == null) return false;
      try {
        if (isAggregator) {
          for (int i = 0; i < 3; i++) {
            if (!mounted || (!_isAudioEnabled && !force)) return false;
            await player.stop();
            await player.play(AssetSource('notification.mp3'));
            if (i < 2) await Future.delayed(const Duration(milliseconds: 1500));
          }
        } else {
          await player.stop();
          await player.play(AssetSource('notification.mp3'));
        }
        return true;
      } catch (e) {
        debugPrint('⚠️ KDS audio play failed: $e');
        return false;
      }
    });
    _soundQueue = next.then((_) {});
    return next;
  }

  Future<void> _toggleKdsSound() async {
    _userToggledAudio = true;
    final next = !_isAudioEnabled;
    setState(() => _isAudioEnabled = next);
    if (!next) {
      try {
        await _audioPlayer?.stop();
      } catch (_) {}
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kdsSoundPreferenceKey, next);
    } catch (e) {
      debugPrint('⚠️ KDS: Failed to save sound preference: $e');
    }
    if (!mounted) return;
    if (next) {
      final played = await _playNewOrderSound(force: true);
      if (!mounted) return;
      if (!played) {
        /* snackbar suppressed in POS */
      }
    }
  }

  /// Find table IDs that appear more than once in live active tickets (add-on scenario → pink border)
  Set<String> _findDuplicateTableIds(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final seen = <String>{};
    final dups = <String>{};
    for (final doc in docs) {
      final data = _effectiveOrderData(doc);
      if (PosOrderLifecycle.isCancelled(data) ||
          PosOrderLifecycle.isCompleted(data)) {
        continue;
      }
      final tableId = data['tableId']?.toString().trim() ?? '';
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
    return _kdsNow.toUtc().difference(cancelledAt.toUtc()).inMinutes < 10;
  }

  void _handleSnapshotEffects(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> toCookDocs, {
    List<QueryDocumentSnapshot<Map<String, dynamic>>>? activeDocs,
  }) {
    final trackedActiveDocs = activeDocs ?? allDocs;
    final currentIds = trackedActiveDocs.map((doc) => doc.id).toSet();
    final docById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{
      for (final d in allDocs) d.id: d,
    };

    _processedOrderIds.removeWhere((id) => !currentIds.contains(id));
    _alertedOrderIds.removeWhere((id) => !currentIds.contains(id));
    _scheduledDueAlertedOrderIds.removeWhere((id) => !currentIds.contains(id));
    _autoAcceptingOrderIds.removeWhere((id) => !currentIds.contains(id));
    _processedAddOnRevisions.removeWhere((id, _) => !currentIds.contains(id));

    // Reconcile optimistic states cleanly post-frame (never during build())
    var optimisticChanged = false;
    final optIdsToRemove = <String>[];
    for (final entry in _optimisticOrderStatuses.entries) {
      final id = entry.key;
      final opt = entry.value;
      final doc = docById[id];
      if (doc == null) {
        optIdsToRemove.add(id);
        continue;
      }
      if (doc.metadata.hasPendingWrites ||
          _inFlightKdsTransitions.contains(id)) {
        continue;
      }
      final raw = doc.data();
      final rawStatus = raw['status']?.toString();
      final normalizedRaw = AppConstants.normalizeStatus(rawStatus);
      final serverStage = PosService.getOrderStatus(raw);
      final optStage = PosOrderLifecycle.normalizeOrderStage(opt);

      final matchesDirect = rawStatus == opt ||
          normalizedRaw == opt ||
          serverStage == optStage;
      final isPrepaidServedCompleted =
          opt == AppConstants.statusServed &&
              PosOrderLifecycle.isCompleted(raw);
      final isRecallTransitionPending =
          opt == AppConstants.statusPreparing &&
              _confirmedTransitions.contains(id);
      final isExternallyFinalized = !isRecallTransitionPending &&
          (PosOrderLifecycle.isCancelled(raw) ||
              (PosOrderLifecycle.isCompleted(raw) &&
                  normalizedRaw != AppConstants.statusPreparing));

      if (matchesDirect || isPrepaidServedCompleted || isExternallyFinalized) {
        optIdsToRemove.add(id);
      }
    }
    for (final id in optIdsToRemove) {
      _optimisticOrderStatuses.remove(id);
      optimisticChanged = true;
    }

    final dismissedToRemove = <String>[];
    for (final id in _optimisticDismissedOrderIds) {
      final doc = docById[id];
      if (doc == null ||
          doc.data()['isKdsDismissed'] == true ||
          PosOrderLifecycle.isCompleted(doc.data())) {
        dismissedToRemove.add(id);
      }
    }
    for (final id in dismissedToRemove) {
      _optimisticDismissedOrderIds.remove(id);
      optimisticChanged = true;
    }

    // Clear _confirmedTransitions only when the doc left the snapshot OR its
    // server stage/status matches the expected post-transition state (not when
    // an unrelated ticket updates in Firestore).
    if (_confirmedTransitions.isNotEmpty) {
      final confirmedToClear = <String>[];
      for (final id in _confirmedTransitions) {
        final doc = docById[id];
        if (doc == null) {
          confirmedToClear.add(id);
          continue;
        }
        if (doc.metadata.hasPendingWrites) continue;
        final expected = _confirmedTransitionTargets[id];
        if (expected == null) {
          confirmedToClear.add(id);
          continue;
        }
        final raw = doc.data();
        final rawStatus = raw['status']?.toString() ?? '';
        final normalizedRaw = AppConstants.normalizeStatus(rawStatus);
        final serverStage = PosService.getOrderStatus(raw);
        final reachedTarget = rawStatus == expected ||
            normalizedRaw == expected ||
            serverStage == PosOrderLifecycle.normalizeOrderStage(expected) ||
            (expected == 'dismiss_cancelled' &&
                raw['isKdsDismissed'] == true) ||
            (expected == _kdsCancelOrderAction &&
                PosService.hasPendingCancellationRequest(raw)) ||
            (expected == _kdsRejectCancellationAction &&
                raw['cancellationRequestStatus'] == 'rejected') ||
            (expected == _kdsFireNowAction &&
                raw['kdsFiredEarly'] == true) ||
            PosOrderLifecycle.isCancelled(raw) ||
            (PosOrderLifecycle.isCompleted(raw) &&
                expected != AppConstants.statusPreparing);
        if (reachedTarget) {
          confirmedToClear.add(id);
        }
      }
      for (final id in confirmedToClear) {
        _confirmedTransitions.remove(id);
        _confirmedTransitionTargets.remove(id);
        _confirmedTransitionTimers[id]?.cancel();
        _confirmedTransitionTimers.remove(id);
        optimisticChanged = true;
      }
    }

    if (optimisticChanged && mounted) {
      setState(() {});
    }

    // H1 FIX: On initial load after stream recreation, seed the tracking
    // sets from the first snapshot WITHOUT triggering sounds or alerts.
    // This prevents the flood of notifications when KDS reconnects.
    if (_isInitialStreamLoad) {
      _isInitialStreamLoad = false;
      _processedOrderIds.addAll(currentIds);
      _previousOrderCount = trackedActiveDocs.length;

      // Seed _alertedOrderIds with already-stale active orders and seed add-on revisions
      for (final doc in trackedActiveDocs) {
        final data = _effectiveOrderData(doc);
        final addOnRev = data['addOnRevision']?.toString() ?? '';
        final addOnRound = KdsData.intValue(data['addOnRound'], fallback: 1);
        final prevCount =
            KdsData.intValue(data['previousItemCount'], fallback: 0);
        final hasActiveAddOns = data['hasActiveAddOns'] == true;
        final revKey = addOnRev.isNotEmpty
            ? addOnRev
            : 'round:$addOnRound:active=$hasActiveAddOns:prev=$prevCount';
        _processedAddOnRevisions[doc.id] = revKey;
        final elapsed = KdsData.elapsedMinutes(
          data['timestamp'],
          now: _kdsNow,
        );
        if (elapsed >= KDSConfig.delayedAlertMinutes) {
          _alertedOrderIds.add(doc.id);
        }
      }

      // Still run auto-accept for pending orders — those are time-critical
      if (_connectivityService?.isOnline != false) {
        final activeToCookDocs = toCookDocs
            .where((doc) =>
                PosService.getOrderStatus(_effectiveOrderData(doc)) !=
                AppConstants.statusCancelled)
            .toList();
        _autoAcceptDueOrders(activeToCookDocs);
      }
      return;
    }

    if (_previousOrderCount >= 0) {
      final newIds = currentIds.difference(_processedOrderIds);
      bool hasNewAddOn = false;
      for (final doc in trackedActiveDocs) {
        final data = _effectiveOrderData(doc);
        final addOnRev = data['addOnRevision']?.toString() ?? '';
        final addOnRound = KdsData.intValue(data['addOnRound'], fallback: 1);
        final prevCount =
            KdsData.intValue(data['previousItemCount'], fallback: 0);
        final hasActiveAddOns = data['hasActiveAddOns'] == true;
        final revKey = addOnRev.isNotEmpty
            ? addOnRev
            : 'round:$addOnRound:active=$hasActiveAddOns:prev=$prevCount';
        final previousRev = _processedAddOnRevisions[doc.id];
        if (!newIds.contains(doc.id) &&
            hasActiveAddOns &&
            previousRev != null &&
            previousRev != revKey) {
          hasNewAddOn = true;
        }
        _processedAddOnRevisions[doc.id] = revKey;
      }

      if (newIds.isNotEmpty || hasNewAddOn) {
        bool hasAggregator = false;
        bool hasImmediateOrder = hasNewAddOn;
        final printConfig = PrinterConfigService.instance;
        final shouldAutoPrintDirectKot =
            printConfig.autoPrintKotOnAccept || printConfig.autoPrintKotOnPosSubmit;
        for (final doc in trackedActiveDocs) {
          final data = _effectiveOrderData(doc);
          final isNewDoc = newIds.contains(doc.id);
          if (isNewDoc) {
            final isFuture =
                PosOrderLifecycle.isFutureScheduled(data, now: _kdsNow);
            if (!isFuture) {
              hasImmediateOrder = true;
              if (data['isAggregatorOrder'] == true) {
                hasAggregator = true;
              }
            }
          }
          // Direct-to-preparing POS orders (POS Auto-Accept turned OFF) arrive
          // already in `preparing` with `acceptedBy == 'pos_auto_accept'`.
          // Trigger KOT immediately (deduplicated against POS submit print).
          final isDirectPosPreparing =
              (isNewDoc || (hasNewAddOn && data['hasActiveAddOns'] == true)) &&
                  PosOrderLifecycle.isPosOrder(data) &&
                  !PosOrderLifecycle.isKioskOrder(data) &&
                  PosService.getOrderStatus(data) ==
                      AppConstants.statusPreparing &&
                  (data['acceptedBy']?.toString() == 'pos_auto_accept' ||
                      data['isAutoAccepted'] == true);
          if (isDirectPosPreparing && shouldAutoPrintDirectKot && mounted) {
            unawaited(_autoPrintKotForKdsOrder(
              doc.id,
              data,
              docSnapshot: doc,
            ));
          }
        }
        if (hasImmediateOrder) {
          _playNewOrderSound(isAggregator: hasAggregator);
        }
      }
    }

    _processedOrderIds.addAll(currentIds);
    _previousOrderCount = trackedActiveDocs.length;
    final activeToCookDocs = toCookDocs
        .where((doc) =>
            PosService.getOrderStatus(_effectiveOrderData(doc)) !=
            AppConstants.statusCancelled)
        .toList();
    _checkDelayedAlerts(activeToCookDocs, now: _kdsNow);
    if (_connectivityService?.isOnline != false) {
      _autoAcceptDueOrders(activeToCookDocs);
    }
  }

  void _queueSnapshotEffects(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> toCookDocs, {
    List<QueryDocumentSnapshot<Map<String, dynamic>>>? activeDocs,
  }) {
    final docsForSignature = activeDocs ?? allDocs;
    final activeIds = docsForSignature.map((d) => d.id).toSet();
    final pendingIds = <String>{
      ..._optimisticOrderStatuses.keys,
      ..._optimisticDismissedOrderIds,
      ..._confirmedTransitions,
    };
    final activeSig = docsForSignature.map((doc) {
      final data = doc.data();
      final status = data['status']?.toString() ?? '';
      final orderStatus = data['orderStatus']?.toString() ?? '';
      final isDismissed = data['isKdsDismissed'] == true ? '1' : '0';
      final updated =
          data['lastUpdated'] ?? data['lastUpdatedAt'] ?? data['updatedAt'];
      final updatedMs = KdsData.dateTime(updated)?.millisecondsSinceEpoch ??
          (updated is Timestamp ? updated.millisecondsSinceEpoch : 0);
      final items = KdsData.mapList(data['items'] ?? data['orderItems']);
      final addOnRevision = data['addOnRevision']?.toString() ?? '';
      final addOnRound = data['addOnRound']?.toString() ?? '';
      final hasPending = doc.metadata.hasPendingWrites ? 'P' : 'S';
      return '${doc.id}:$status:$orderStatus:$isDismissed:$updatedMs:${items.length}:$addOnRevision:$addOnRound:$hasPending';
    }).join('|');
    // Lightweight reconciliation signature for any pending optimistic/confirmed
    // docs that have moved into history/recall (avoids scanning items on recall docs).
    final pendingSig = pendingIds.isEmpty
        ? ''
        : allDocs
            .where((d) => pendingIds.contains(d.id) && !activeIds.contains(d.id))
            .map((doc) {
            final data = doc.data();
            final status = data['status']?.toString() ?? '';
            final orderStatus = data['orderStatus']?.toString() ?? '';
            final isDismissed = data['isKdsDismissed'] == true ? '1' : '0';
            final hasPending = doc.metadata.hasPendingWrites ? 'P' : 'S';
            return '${doc.id}:$status:$orderStatus:$isDismissed:$hasPending';
          }).join(',');
    final signature = pendingSig.isEmpty ? activeSig : '$activeSig||$pendingSig';
    if (signature == _lastSnapshotEffectSignature) {
      return;
    }
    _pendingSnapshotAllDocs = allDocs;
    _pendingSnapshotActiveDocs = docsForSignature;
    _pendingSnapshotToCookDocs = toCookDocs;
    if (_snapshotEffectsQueued) {
      return;
    }
    _snapshotEffectsQueued = true;
    final scheduledGeneration = _snapshotEffectGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapshotEffectsQueued = false;
      if (!mounted || scheduledGeneration != _snapshotEffectGeneration) return;
      _lastSnapshotEffectSignature = signature;
      _handleSnapshotEffects(
        _pendingSnapshotAllDocs,
        _pendingSnapshotToCookDocs,
        activeDocs: _pendingSnapshotActiveDocs,
      );
    });
  }

  void _autoAcceptDueOrders(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    if (_connectivityService?.isOnline == false) return;
    final dueDocs = docs.where((doc) {
      if (doc.metadata.hasPendingWrites) return false;
      final data = _effectiveOrderData(doc);
      return PosService.shouldAutoAcceptPending(data, now: _kdsNow) &&
          !_autoAcceptingOrderIds.contains(doc.id) &&
          // H4 FIX: Skip orders that a chef is already manually accepting to
          // prevent concurrent writes from the 2-second polling timer.
          !_inFlightKdsTransitions.contains(doc.id) &&
          !_confirmedTransitions.contains(doc.id) &&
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
    bool isRecall = false,
  }) async {
    final int round = (orderData?['addOnRound'] as num?)?.toInt() ?? 1;
    final String kotKey = '${orderId}_R$round';
    if (!isRecall &&
        (_printedKotOrderIds.contains(kotKey) ||
            PrintingService.hasRecentlyPrintedKot(orderId, round: round))) {
      debugPrint('🖨️ [KDS] Skipping auto-print KOT for $kotKey: already printed recently');
      return;
    }
    if (!isRecall) {
      _printedKotOrderIds.add(kotKey);
    }

    try {
      DocumentSnapshot<Map<String, dynamic>>? doc = docSnapshot;
      if (doc == null || !doc.exists) {
        doc = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .get();
      }

      if (doc.exists && mounted) {
        debugPrint(
          '🖨️ [KDS] Auto-printing ${isRecall ? "RECALL/REMAKE " : ""}KOT for order $orderId (R$round)',
        );
        final ok = isRecall && widget.printKotFn == null
            ? await PrintingService.printKOT(
                context,
                doc,
                targetRound: round,
                forceReprint: true,
                isRecall: true,
              )
            : await (widget.printKotFn ?? PrintingService.printKOT)(
                context,
                doc,
                targetRound: round,
                forceReprint: isRecall,
              );
        if (!ok && !isRecall) {
          _printedKotOrderIds.remove(kotKey);
        }
      } else if (!isRecall) {
        _printedKotOrderIds.remove(kotKey);
      }
    } catch (e) {
      if (!isRecall) {
        _printedKotOrderIds.remove(kotKey);
      }
      debugPrint('⚠️ [KDS] Error auto-printing KOT for $orderId: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    // Watch for branch/user changes so didChangeDependencies fires
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final kioskMode = context.watch<KioskModeProvider>();
    final effectiveBranchIds =
        _effectiveKitchenBranchIds(userScope, branchFilter);
    final showSelectorBar = userScope.branchIds.length > 1 &&
        (ResponsiveHelper.isMobile(context) ||
            effectiveBranchIds.isEmpty ||
            kioskMode.isKioskModeActive);
    final selectorHint = showSelectorBar
        ? 'Select a branch from the KDS branch selector above.'
        : 'Select a specific branch from the top App Bar.';

    Widget wrapTouchKeyboard(Widget child) {
      if (TouchKeyboardScope.controllerOf(context) != null) {
        return child;
      }
      return TouchKeyboardHost(child: child);
    }

    if (effectiveBranchIds.isEmpty) {
      return Scaffold(
        backgroundColor: colors.pageBackground,
        body: Column(
          children: [
            _buildKitchenBranchBar(userScope, showBar: showSelectorBar),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(32),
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
                          const SizedBox(height: 24),
                          Text(
                            'Branch Selection Required',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Kitchen Display operations must be tied to a specific location to display correct orders.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 15,
                                height: 1.4),
                          ),
                          const SizedBox(height: 24),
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
              ),
            ),
          ],
        ),
      );
    }

    // Defensive sync: provider changes normally hit didChangeDependencies, but
    // this prevents a stale stream if the app shell rebuilds KDS out of order.
    _ensureStreamTarget(userScope, branchFilter, fromBuild: true);

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: wrapTouchKeyboard(
        Column(
          children: [
            _buildKitchenBranchBar(userScope, showBar: showSelectorBar),
            Expanded(
              child: _ordersStream == null
                  ? Center(
                      child: CircularProgressIndicator(color: colors.primary))
                  : StreamBuilder<
                      List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                      stream: _ordersStream,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState == ConnectionState.waiting &&
                            !snapshot.hasData) {
                          return Center(
                            child:
                                CircularProgressIndicator(color: colors.primary),
                          );
                        }
                        if (snapshot.hasError) {
                          return _buildStreamError(snapshot.error);
                        }

                        final rawDocs = snapshot.data ?? const [];
                        final nowQatarDate = _currentNow();
                        final todayMidnight =
                            TimeUtils.startOfRestaurantDay(nowQatarDate);
                        final allDocs = _dateRange == 'yesterday'
                            ? rawDocs.where((doc) {
                                final data = doc.data();
                                final ts = KdsData.dateTime(
                                  data['timestamp'] ?? data['createdAt'],
                                );
                                if (ts == null) return false;
                                return ts.toUtc().isBefore(todayMidnight.toUtc());
                              }).toList()
                            : rawDocs;

                        // Bucket orders using effective optimistic state per frame
                        final effectiveDataCache =
                            <String, Map<String, dynamic>>{};
                        Map<String, dynamic> getEffective(
                            QueryDocumentSnapshot<Map<String, dynamic>> d) {
                          return effectiveDataCache.putIfAbsent(
                              d.id, () => _effectiveOrderData(d));
                        }

                        // 1. Scheduled & Future Bulk Orders
                        final scheduledDocs = allDocs.where((d) {
                          final data = getEffective(d);
                          if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
                            return false;
                          }
                          if (!KdsData.isOrderForStation(data, _selectedStation)) {
                            return false;
                          }
                          final os = PosService.getOrderStatus(data);
                          if (os == AppConstants.statusCancelled ||
                              os == AppConstants.statusServed ||
                              os == 'completed') {
                            return false;
                          }
                          if (data['kdsFiredEarly'] == true) return false;
                          return PosOrderLifecycle.isFutureScheduled(data,
                              now: _kdsNow);
                        }).toList();

                        // 2. To Cook Orders (Live cooking queue)
                        final toCookDocs = allDocs.where((d) {
                          final data = getEffective(d);
                          if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
                            return false;
                          }
                          if (!KdsData.isOrderForStation(data, _selectedStation)) {
                            return false;
                          }
                          final os = PosService.getOrderStatus(data);
                          if (os == AppConstants.statusCancelled) {
                            return _shouldShowCancelledTicket(data);
                          }
                          // Future scheduled orders stay in Scheduled tab until prep window arrives or fired early
                          if (data['kdsFiredEarly'] != true &&
                              PosOrderLifecycle.isFutureScheduled(data,
                                  now: _kdsNow)) {
                            return false;
                          }
                          // If all dishes were pre-cooked from Central Kitchen and ready, they belong in Ready tab!
                          if (data['isPreCooked'] == true &&
                              (os == AppConstants.statusPrepared ||
                                  data['status'] == AppConstants.statusPrepared)) {
                            return false;
                          }
                          if (os == AppConstants.statusPending ||
                              os == AppConstants.statusPreparing ||
                              os == AppConstants.statusRiderAssigned ||
                              os == AppConstants.statusNeedsAssignment ||
                              data['status'] == AppConstants.statusPending ||
                              data['status'] ==
                                  AppConstants.statusNeedsAssignment) {
                            return PosOrderLifecycle.isDueForKitchen(data,
                                now: _kdsNow);
                          }
                          return false;
                        }).toList();

                        _latestScheduledDocs = scheduledDocs;
                        _latestToCookDocs = toCookDocs;

                        // 3. Ready Orders (Ready for packing / warming / pickup)
                        final readyDocs = allDocs.where((d) {
                          final data = getEffective(d);
                          if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
                            return false;
                          }
                          if (!KdsData.isOrderForStation(data, _selectedStation)) {
                            return false;
                          }
                          // Exclude future scheduled orders that haven't been fired early
                          if (data['kdsFiredEarly'] != true &&
                              PosOrderLifecycle.isFutureScheduled(data,
                                  now: _kdsNow)) {
                            return false;
                          }
                          return PosService.getOrderStatus(data) ==
                              AppConstants.statusPrepared;
                        }).toList();

                        // 4. Recall / History Orders
                        final servedDocs = allDocs.where((d) {
                          final data = getEffective(d);
                          if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
                            return false;
                          }
                          if (!KdsData.isOrderForStation(data, _selectedStation)) {
                            return false;
                          }
                          final os = PosService.getOrderStatus(data);
                          final rawStatus = data['status']?.toString();
                          final normalizedStatus =
                              AppConstants.normalizeStatus(rawStatus);
                          if (os == AppConstants.statusCancelled ||
                              normalizedStatus == AppConstants.statusCancelled) {
                            return false;
                          }
                          // Never include still-cooking / awaiting-dispatch prepaid orders
                          if (os == AppConstants.statusPending ||
                              os == AppConstants.statusPreparing ||
                              os == AppConstants.statusPrepared ||
                              os == AppConstants.statusNeedsAssignment ||
                              os == AppConstants.statusRiderAssigned) {
                            return false;
                          }
                          return os == AppConstants.statusServed ||
                              normalizedStatus == AppConstants.statusServed ||
                              normalizedStatus == AppConstants.statusPaid ||
                              normalizedStatus == AppConstants.statusCollected ||
                              normalizedStatus == AppConstants.statusPickedUp ||
                              os == 'completed';
                        }).toList();

                        // 5. Live Active Orders (For "All" Tab: excludes future scheduled & completed/in-transit)
                        final liveActiveDocs = allDocs.where((d) {
                          final data = getEffective(d);
                          if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
                            return false;
                          }
                          if (!KdsData.isOrderForStation(data, _selectedStation)) {
                            return false;
                          }
                          final os = PosService.getOrderStatus(data);

                          if (os == AppConstants.statusServed ||
                              os == AppConstants.statusPickedUp ||
                              os == 'completed') {
                            return false;
                          }
                          if (os == AppConstants.statusCancelled) {
                            return _shouldShowCancelledTicket(data);
                          }
                          // Exclude future scheduled orders from live active queue!
                          if (data['kdsFiredEarly'] != true &&
                              PosOrderLifecycle.isFutureScheduled(data,
                                  now: _kdsNow)) {
                            return false;
                          }
                          return true;
                        }).toList();

                        final duplicateTableIds =
                            _findDuplicateTableIds(liveActiveDocs);
                        final activeDocsForEffects = [
                          ...liveActiveDocs,
                          ...scheduledDocs,
                        ];
                        _queueSnapshotEffects(
                          allDocs,
                          toCookDocs,
                          activeDocs: activeDocsForEffects,
                        );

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

                        if (_searchQuery.trim().isNotEmpty) {
                          visibleDocs = visibleDocs
                              .where((d) =>
                                  _matchesSearchQuery(d, getEffective(d)))
                              .toList();
                        }

                        // Sort: scheduled orders sort soonest first; other tabs sort oldest first
                        if (_activeTab == _KdsTab.scheduled) {
                          visibleDocs.sort((a, b) {
                            final sa = PosOrderLifecycle.scheduledTimeFromData(
                                    getEffective(a)) ??
                                _kdsNow;
                            final sb = PosOrderLifecycle.scheduledTimeFromData(
                                    getEffective(b)) ??
                                _kdsNow;
                            return sa.compareTo(sb);
                          });
                        } else {
                          visibleDocs.sort((a, b) {
                            final ta = KdsData.dateTime(
                                    getEffective(a)['timestamp'] ??
                                        getEffective(a)['createdAt']) ??
                                _kdsNow;
                            final tb = KdsData.dateTime(
                                    getEffective(b)['timestamp'] ??
                                        getEffective(b)['createdAt']) ??
                                _kdsNow;
                            return ta.compareTo(tb);
                          });
                        }

                        final staleBannerDocs = allDocs
                            .where((d) => PosOrderLifecycle.isStaleOrder(
                                  getEffective(d),
                                  now: _kdsNow.toUtc(),
                                  threshold: const Duration(minutes: 30),
                                  includePaid: true,
                                ))
                            .toList();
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
                              staleDocs: staleBannerDocs,
                              branchIds: effectiveBranchIds,
                            ),
                            _buildSearchBar(colors),
                            if (staleBannerCount > 0 &&
                                staleBannerCount != _dismissedStaleCount)
                              _buildStaleAlertBanner(
                                context,
                                staleBannerDocs,
                                staleBannerCount,
                                effectiveBranchIds,
                              ),
                            Expanded(
                              child: _activeTab == _KdsTab.recall
                                  ? _buildRecallGrid(visibleDocs)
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
      ),
    );
  }

  bool _matchesSearchQuery(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
    Map<String, dynamic> data,
  ) {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (doc.id.toLowerCase().contains(q)) return true;
    final orderNum =
        OrderNumberHelper.getDisplayNumber(data, orderId: doc.id).toLowerCase();
    if (orderNum.contains(q)) return true;
    for (final field in const [
      'tableName',
      'tableNumber',
      'pagerNumber',
      'customerName',
      'customerPhone',
      'createdBy',
      'staffName',
      'aggregatorName',
      'Order_type',
      'orderType',
    ]) {
      final val = data[field]?.toString().toLowerCase() ?? '';
      if (val.isNotEmpty && val.contains(q)) return true;
    }
    if (KdsData.source(data).toLowerCase().contains(q)) return true;
    final items = KdsData.mapList(data['items'] ?? data['orderItems']);
    for (final item in items) {
      for (final key in const [
        'name',
        'menuItemName',
        'itemName',
        'dishName',
        'title',
      ]) {
        final itemName = item[key]?.toString().toLowerCase() ?? '';
        if (itemName.isNotEmpty && itemName.contains(q)) return true;
      }
    }
    return false;
  }

  Widget _buildSearchBar(AppThemeColors colors) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          top: BorderSide(color: colors.border.withValues(alpha: 0.45)),
          bottom: BorderSide(color: colors.border),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Builder(
              builder: (fieldCtx) => SizedBox(
                height: 36,
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  onTap: () => TouchKeyboardScope.openFor(
                    fieldCtx,
                    _searchCtrl,
                    label: 'Search KDS Tickets',
                    onChanged: (v) {
                      if (mounted) setState(() => _searchQuery = v);
                    },
                  ),
                  style: TextStyle(fontSize: 13, color: colors.textPrimary),
                  decoration: InputDecoration(
                    hintText: 'Search order #, table, guest, or dish...',
                    hintStyle: TextStyle(fontSize: 12.5, color: colors.textMuted),
                    prefixIcon: Icon(Icons.search_rounded,
                        size: 18, color: colors.textMuted),
                    prefixIconConstraints:
                        const BoxConstraints(minWidth: 36, minHeight: 36),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_searchQuery.isNotEmpty)
                          IconButton(
                            tooltip: 'Clear search',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 32, minHeight: 32),
                            icon: Icon(Icons.close_rounded,
                                size: 17, color: colors.textMuted),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          ),
                        TouchKeyboardSuffixButton(
                          textController: _searchCtrl,
                          label: 'Search KDS Tickets',
                          onChanged: (v) {
                            if (mounted) setState(() => _searchQuery = v);
                          },
                        ),
                      ],
                    ),
                    filled: true,
                    fillColor: colors.surfaceSubtle,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: colors.primary, width: 1.5),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKitchenBranchBar(
    UserScopeService userScope, {
    bool? showBar,
  }) {
    final shouldShow = showBar ??
        (ResponsiveHelper.isMobile(context) && userScope.branchIds.length > 1);
    if (!shouldShow || userScope.branchIds.length <= 1) {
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

  void _scheduleRetryTimer() {
    if (_retryTimer != null && _retryTimer!.isActive) return;
    _retryTimer = Timer(const Duration(seconds: 10), () {
      if (!mounted) return;
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      setState(() {
        _ensureStreamTarget(userScope, branchFilter,
            force: true, clearTracking: false);
      });
    });
  }

  Widget _buildStreamError(Object? error) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scheduleRetryTimer();
    });

    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            width: double.infinity,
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
                  textAlign: TextAlign.center,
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
                    final branchFilter = Provider.of<BranchFilterService>(
                        context,
                        listen: false);
                    final userScope =
                        Provider.of<UserScopeService>(context, listen: false);
                    setState(() {
                      _ensureStreamTarget(userScope, branchFilter,
                          force: true, clearTracking: true);
                    });
                  },
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry Stream'),
                ),
                const SizedBox(height: 12),
                Text(
                  'Attempting auto-reconnect every 10 seconds...',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.textMuted,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ],
            ),
          ),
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
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> staleDocs,
    required List<String> branchIds,
  }) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final kioskMode = context.watch<KioskModeProvider>();

    final staleCount = staleDocs.length;

    return Container(
      height: 52,
      color: colors.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 1420;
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
                  final stream = _ordersStream;
                  if (stream == null) return;
                  showStaleOrdersPanel(
                    context,
                    activeOrdersStream: stream,
                    initialOrders: staleDocs,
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
    List<QueryDocumentSnapshot<Map<String, dynamic>>> staleDocs,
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
              final stream = _ordersStream;
              if (stream == null) return;
              showStaleOrdersPanel(
                context,
                activeOrdersStream: stream,
                initialOrders: staleDocs,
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
                  style: TextStyle(
                    color: AppThemeColors.readableOn(countColor),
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
                  style: TextStyle(
                    color: AppThemeColors.readableOn(colors.textMuted),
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
              _ensureStreamTarget(userScope, branchFilter,
                  force: true, clearTracking: true);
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
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _searchQuery.trim().isNotEmpty
                    ? Icons.search_off_rounded
                    : Icons.restaurant_menu,
                size: 64,
                color: colors.textMuted,
              ),
              const SizedBox(height: 16),
              Text(
                _searchQuery.trim().isNotEmpty
                    ? 'No orders match "${_searchQuery.trim()}"'
                    : _activeTab == _KdsTab.all
                        ? 'No active orders'
                        : _activeTab == _KdsTab.scheduled
                            ? 'No scheduled or bulk orders'
                            : 'Nothing to show',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 18,
                    color: colors.textSecondary,
                    fontWeight: FontWeight.w500),
              ),
              if (_searchQuery.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _searchQuery = '');
                  },
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: const Text('Clear Search'),
                ),
              ],
            ],
          ),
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
                            key: ValueKey('grid_${doc.id}'),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: RepaintBoundary(
                              child: Builder(
                                builder: (context) {
                                  final effective = _effectiveOrderData(doc);
                                  final tableId =
                                      effective['tableId']?.toString().trim() ??
                                          '';
                                  return OdooKdsCard(
                                    orderDoc: doc,
                                    dataOverride: effective,
                                    isDuplicate: tableId.isNotEmpty &&
                                        duplicateTableIds.contains(tableId),
                                    isProcessing:
                                        (_processingOrders[doc.id] ?? false) ||
                                            _confirmedTransitions
                                                .contains(doc.id),
                                    now: _kdsNow,
                                    nowListenable: _nowNotifier,
                                    selectedStation: _selectedStation,
                                    isGrid: false,
                                    aggregatorConfigs: _aggregatorConfigs,
                                    printKotFn: widget.printKotFn,
                                    onStatusUpdate: (newStatus) async {
                                      await _updateOrderStatus(
                                          doc.id, newStatus,
                                          orderData: effective);
                                    },
                                    onTap: () => _showDetailDialog(doc),
                                  );
                                },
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
      if (isDismissed) return false;
      if (os == AppConstants.statusCancelled) {
        return _shouldShowCancelledTicket(data);
      }
      if (os == AppConstants.statusPending ||
          data['status'] == AppConstants.statusPending) {
        return true;
      }
      if (os == AppConstants.statusNeedsAssignment ||
          os == AppConstants.statusRiderAssigned) {
        final rawStatus =
            (data['status'] ?? '').toString().trim().toLowerCase();
        return rawStatus != AppConstants.statusPreparing &&
            rawStatus != AppConstants.statusPrepared &&
            rawStatus != 'ready';
      }
      return false;
    }).toList();

    final preparing = docs.where((d) {
      final data = _effectiveOrderData(d);
      final os = PosService.getOrderStatus(data);
      if (os == AppConstants.statusPreparing) return true;
      if (os == AppConstants.statusNeedsAssignment ||
          os == AppConstants.statusRiderAssigned) {
        final rawStatus =
            (data['status'] ?? '').toString().trim().toLowerCase();
        return rawStatus == AppConstants.statusPreparing;
      }
      return false;
    }).toList();

    final ready = docs.where((d) {
      final data = _effectiveOrderData(d);
      final os = PosService.getOrderStatus(data);
      if (os == AppConstants.statusPrepared) return true;
      if (os == AppConstants.statusNeedsAssignment ||
          os == AppConstants.statusRiderAssigned) {
        final rawStatus =
            (data['status'] ?? '').toString().trim().toLowerCase();
        return rawStatus == AppConstants.statusPrepared || rawStatus == 'ready';
      }
      return false;
    }).toList();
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
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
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
                        final effective = _effectiveOrderData(doc);
                        final tableId =
                            effective['tableId']?.toString().trim() ?? '';
                        final isDup = tableId.isNotEmpty &&
                            duplicateTableIds.contains(tableId);
                        return Padding(
                          key: ValueKey('list_pad_${doc.id}'),
                          padding: const EdgeInsets.only(bottom: 10),
                          child: RepaintBoundary(
                            child: OdooKdsCard(
                              orderDoc: doc,
                              dataOverride: effective,
                              isDuplicate: isDup,
                              isProcessing: (_processingOrders[doc.id] ?? false) ||
                                  _confirmedTransitions.contains(doc.id),
                              now: _kdsNow,
                              nowListenable: _nowNotifier,
                              selectedStation: _selectedStation,
                              isGrid: false,
                              aggregatorConfigs: _aggregatorConfigs,
                              printKotFn: widget.printKotFn,
                              onStatusUpdate: (s) async {
                                await _updateOrderStatus(doc.id, s,
                                    orderData: effective);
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
  // RECALL GRID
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
        return getFulfillmentTime(_effectiveOrderData(b))
            .compareTo(getFulfillmentTime(_effectiveOrderData(a)));
      });

    if (sortedDocs.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.history, size: 64, color: colors.textMuted),
              const SizedBox(height: 16),
              Text(
                _searchQuery.trim().isNotEmpty
                    ? 'No completed orders match "${_searchQuery.trim()}"'
                    : 'No completed orders to recall',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, color: colors.textSecondary),
              ),
              if (_searchQuery.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _searchQuery = '');
                  },
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: const Text('Clear Search'),
                ),
              ],
            ],
          ),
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
              Expanded(
                child: Text(
                  '${sortedDocs.length} served & completed order${sortedDocs.length == 1 ? '' : 's'} — tap RECALL TO KITCHEN to send back',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: colors.textSecondary),
                ),
              ),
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
                                key: ValueKey('recall_${doc.id}'),
                                padding: const EdgeInsets.only(bottom: 10),
                                child: RepaintBoundary(
                                  child: OdooKdsCard(
                                    orderDoc: doc,
                                    dataOverride: _effectiveOrderData(doc),
                                    isDuplicate: false,
                                    isProcessing:
                                        (_processingOrders[doc.id] ?? false) ||
                                            _confirmedTransitions
                                                .contains(doc.id),
                                    now: _kdsNow,
                                    nowListenable: _nowNotifier,
                                    selectedStation: _selectedStation,
                                    isGrid: false,
                                    aggregatorConfigs: _aggregatorConfigs,
                                    printKotFn: widget.printKotFn,
                                    onStatusUpdate: (newStatus) async {
                                      await _updateOrderStatus(
                                          doc.id, newStatus,
                                          orderData: _effectiveOrderData(doc));
                                    },
                                    onTap: () =>
                                        _showDetailDialog(doc, isRecall: true),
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

  void _showDetailDialog(
    QueryDocumentSnapshot<Map<String, dynamic>> doc, {
    bool isRecall = false,
  }) {
    final colors = context.appColors;
    final docStream = doc.reference.snapshots();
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
                          icon: const Icon(Icons.close,
                              color: Color(0xFF888888)),
                          onPressed: () {
                            if (dialogOpen && ctx.mounted) {
                              dialogOpen = false;
                              Navigator.of(ctx).pop();
                            }
                          },
                        ),
                      ),
                      Flexible(
                        child: StreamBuilder<
                            DocumentSnapshot<Map<String, dynamic>>>(
                          initialData: doc,
                          stream: docStream,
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
                            final effective = _effectiveOrderData(liveDoc);
                            return SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                              child: OdooKdsCard(
                                key: ValueKey('detail_${doc.id}'),
                                orderDoc: liveDoc,
                                dataOverride: effective,
                                isDuplicate: false,
                                isProcessing:
                                    (_processingOrders[doc.id] ?? false) ||
                                        _confirmedTransitions.contains(doc.id),
                                now: _kdsNow,
                                nowListenable: _nowNotifier,
                                selectedStation: _selectedStation,
                                aggregatorConfigs: _aggregatorConfigs,
                                printKotFn: widget.printKotFn,
                                isRecall: isRecall,
                                onStatusUpdate: (newStatus) async {
                                  setDialogState(() {});
                                  final didUpdate = await _updateOrderStatus(
                                    doc.id,
                                    newStatus,
                                    orderData: effective,
                                    feedbackContext: ctx.mounted ? ctx : null,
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
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs, {
    DateTime? now,
  }) {
    final referenceNow = now ?? _kdsNow;
    bool soundPlayed = false;
    for (final doc in docs) {
      final data = _effectiveOrderData(doc);
      final elapsed = KdsData.elapsedMinutes(
        data['timestamp'],
        now: referenceNow,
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

  ScaffoldMessengerState? _activeMessenger({
    ScaffoldMessengerState? primary,
    ScaffoldMessengerState? fallback,
  }) {
    if (primary != null && primary.mounted) return primary;
    if (fallback != null && fallback.mounted) return fallback;
    if (mounted) return ScaffoldMessenger.maybeOf(context);
    return null;
  }

  // C1 FIX: Non-static instance field to avoid cross-tab/multi-window state leaks
  final Set<String> _inFlightKdsTransitions = {};

  static const Set<String> _recallSourceStatuses = {
    AppConstants.statusPrepared,
    AppConstants.statusServed,
    AppConstants.statusPaid,
    AppConstants.statusCollected,
    AppConstants.statusDelivered,
    AppConstants.statusPickedUp,
    AppConstants.statusPickedUpLegacy,
    'completed',
    'ready',
  };

  static bool _isRecallSourceStatus(String normalizedStatus, String stage) {
    final s = normalizedStatus.toLowerCase();
    final st = stage.toLowerCase();
    return _recallSourceStatuses.contains(normalizedStatus) ||
        _recallSourceStatuses.contains(s) ||
        _recallSourceStatuses.contains(stage) ||
        _recallSourceStatuses.contains(st);
  }

  static bool _isPickedUpOrDeliveredStatus(
    String normalizedStatus,
    String stage,
  ) {
    final s = normalizedStatus.toLowerCase();
    final st = stage.toLowerCase();
    final pickedUpLower = AppConstants.statusPickedUp.toLowerCase();
    final pickedUpLegacyLower = AppConstants.statusPickedUpLegacy.toLowerCase();
    final deliveredLower = AppConstants.statusDelivered.toLowerCase();
    return s == pickedUpLower ||
        s == pickedUpLegacyLower ||
        s == deliveredLower ||
        st == pickedUpLower ||
        st == pickedUpLegacyLower ||
        st == deliveredLower;
  }

  static String _recallStatusLabel(Map<String, dynamic> data) {
    final normalizedRaw =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    final stage = PosService.getOrderStatus(data).toLowerCase();
    final deliveredLower = AppConstants.statusDelivered.toLowerCase();
    final pickedUpLower = AppConstants.statusPickedUp.toLowerCase();
    final pickedUpLegacyLower = AppConstants.statusPickedUpLegacy.toLowerCase();
    if (normalizedRaw == deliveredLower || stage == deliveredLower) {
      return 'DELIVERED';
    }
    if (normalizedRaw == pickedUpLower ||
        normalizedRaw == pickedUpLegacyLower ||
        stage == pickedUpLower ||
        stage == pickedUpLegacyLower) {
      return 'PICKED UP';
    }
    if (normalizedRaw == AppConstants.statusServed.toLowerCase() ||
        stage == AppConstants.statusServed.toLowerCase()) {
      return 'SERVED';
    }
    if (normalizedRaw == AppConstants.statusCollected.toLowerCase()) {
      return 'COLLECTED';
    }
    if (normalizedRaw == AppConstants.statusPaid.toLowerCase() ||
        stage == 'completed') {
      return 'COMPLETED';
    }
    if (normalizedRaw == AppConstants.statusPrepared.toLowerCase() ||
        stage == AppConstants.statusPrepared.toLowerCase()) {
      return 'READY';
    }
    return stage.replaceAll('_', ' ').toUpperCase();
  }

  Future<bool> _confirmRecallDialog({
    required BuildContext dialogContext,
    required String orderNumber,
    required String orderTypeLabel,
    required String currentStatusLabel,
    required bool isPaid,
    required bool isDineIn,
    required bool isDeliveryOr3plRestricted,
  }) async {
    final warnings = <String>[];
    if (isDeliveryOr3plRestricted) {
      warnings.add(
        'This order is already picked up, delivered, or uses a 3PL/Rafeeq rider. Recalling it will NOT re-dispatch or notify a rider.',
      );
    }
    if (isDineIn) {
      warnings.add(
        'This is a Dine-In order — the table may already have new guests seated. Verify before sending back to the kitchen.',
      );
    }
    if (warnings.isEmpty) {
      warnings.add(
        'This order will move back to To Cook and print a RECALL / REMAKE ticket for the kitchen.',
      );
    }

    final result = await showDialog<bool>(
      context: dialogContext,
      builder: (ctx) {
        final colors = ctx.appColors;
        return AlertDialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Row(
            children: [
              Icon(
                isDeliveryOr3plRestricted || isDineIn
                    ? Icons.warning_amber_rounded
                    : Icons.replay_rounded,
                color: isDeliveryOr3plRestricted
                    ? Colors.red.shade700
                    : Colors.orange.shade700,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Confirm Recall — #$orderNumber',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _buildCompactRecallChip(
                      label: orderTypeLabel.isNotEmpty
                          ? orderTypeLabel
                          : 'ORDER',
                      color: colors.primary,
                    ),
                    _buildCompactRecallChip(
                      label: currentStatusLabel,
                      color: Colors.blueGrey.shade700,
                    ),
                    _buildCompactRecallChip(
                      label: isPaid ? 'PAID' : 'UNPAID',
                      color: isPaid
                          ? Colors.green.shade700
                          : Colors.orange.shade800,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                for (final w in warnings)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: (isDeliveryOr3plRestricted
                              ? Colors.red
                              : Colors.orange)
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: (isDeliveryOr3plRestricted
                                ? Colors.red
                                : Colors.orange)
                            .withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      w,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: isDeliveryOr3plRestricted
                            ? Colors.red.shade800
                            : Colors.orange.shade900,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: isDeliveryOr3plRestricted
                    ? Colors.red.shade700
                    : Colors.orange.shade700,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.replay_rounded, size: 16),
              label: Text(
                isDeliveryOr3plRestricted ? 'Recall Anyway (Manager)' : 'Recall to Kitchen',
              ),
            ),
          ],
        );
      },
    );
    return result == true;
  }

  Widget _buildCompactRecallChip({
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  Future<bool> _updateOrderStatus(
    String orderId,
    String newStatus, {
    Map<String, dynamic>? orderData,
    BuildContext? feedbackContext,
  }) async {
    if (orderId.trim().isEmpty || newStatus.trim().isEmpty) {
      return false;
    }
    if (_inFlightKdsTransitions.contains(orderId) ||
        _processingOrders[orderId] == true ||
        _confirmedTransitions.contains(orderId)) {
      debugPrint('🛡️ [KDS] Blocked duplicate transition click for $orderId (target: $newStatus)');
      return false;
    }

    // Capture context-dependent services synchronously before any await.
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final rootMessenger = ScaffoldMessenger.maybeOf(context);
    final dialogMessenger =
        (feedbackContext != null && feedbackContext.mounted)
            ? ScaffoldMessenger.maybeOf(feedbackContext)
            : null;
    final canApprove = PosService.canApproveCancellation(userScope);

    // Block manager-only operations for non-manager kitchen roles up front
    if (!canApprove &&
        (newStatus == _kdsForceStaleCancel ||
            newStatus == _kdsApproveCancellationAction ||
            newStatus == _kdsRejectCancellationAction)) {
      debugPrint(
        '⚠️ KDS: Manager authorization is required for action $newStatus.',
      );
      return false;
    }

    // Detect Recall (moving from prepared/served/paid/collected/delivered/pickedUp/completed back to preparing)
    final rawCurrentStatus = orderData != null
        ? AppConstants.normalizeStatus(orderData['status']?.toString())
        : '';
    final rawCurrentStage =
        orderData != null ? PosService.getOrderStatus(orderData) : '';
    final targetNormalized =
        AppConstants.normalizeStatus(newStatus).toLowerCase();
    final isRecall = orderData != null &&
        targetNormalized == AppConstants.statusPreparing.toLowerCase() &&
        _isRecallSourceStatus(rawCurrentStatus, rawCurrentStage);

    Map<String, dynamic>? extraUpdates;
    if (isRecall) {
      final isPickedUpOrDelivered =
          _isPickedUpOrDeliveredStatus(rawCurrentStatus, rawCurrentStage);
      final isRafeeq = RafeeqDeliveryService.isRafeeqOrder(
        orderData,
        configs: _aggregatorConfigs,
      );
      final aggCharge = AggregatorService.calculateOrderCharge(
        orderData,
        configs: _aggregatorConfigs,
      );
      final isActive3pl = isRafeeq ||
          (aggCharge.isAggregator && aggCharge.isThirdPartyRiderFlow);
      final isDeliveryOr3plRestricted = isPickedUpOrDelivered || isActive3pl;
      final rawOrderType =
          (orderData['Order_type'] ?? orderData['orderType'] ?? '').toString();
      final isDineIn = AppConstants.isDineInOrder(rawOrderType);
      final isPaid = PosOrderLifecycle.isPaymentCaptured(orderData);
      final orderNum =
          OrderNumberHelper.getDisplayNumber(orderData, orderId: orderId);
      final orderTypeLabel =
          rawOrderType.trim().replaceAll('_', ' ').toUpperCase();
      final currentStatusLabel = _recallStatusLabel(orderData);

      if (isDeliveryOr3plRestricted && !canApprove) {
        debugPrint(
          '⚠️ KDS: Recall blocked — manager authorization required for picked-up/delivered/3PL orders.',
        );
        return false;
      }

      final confirmCtx =
          (feedbackContext != null && feedbackContext.mounted)
              ? feedbackContext
              : context;
      final confirmed = await _confirmRecallDialog(
        dialogContext: confirmCtx,
        orderNumber: orderNum,
        orderTypeLabel: orderTypeLabel,
        currentStatusLabel: currentStatusLabel,
        isPaid: isPaid,
        isDineIn: isDineIn,
        isDeliveryOr3plRestricted: isDeliveryOr3plRestricted,
      );
      if (!confirmed || !mounted) return false;

      extraUpdates = <String, dynamic>{
        'isRecall': true,
        if (isDeliveryOr3plRestricted) 'suppressAutoAssign': true,
      };
    }

    bool writeSucceeded = false;
    String? expectedTargetStatus = newStatus;
    _inFlightKdsTransitions.add(orderId);
    _processingOrders[orderId] = true;
    _autoAcceptingOrderIds.add(orderId);
    OrderNotificationService.cancelPosAutoAcceptTimer(orderId);
    if (mounted) setState(() {});

    try {
      var effectiveStatus = newStatus;
      String? reason;
      if (effectiveStatus == _kdsFireNowAction) {
        final isPreCooked = orderData?['isPreCooked'] == true;
        final targetStatus = isPreCooked
            ? AppConstants.statusPrepared
            : AppConstants.statusPending;
        expectedTargetStatus = _kdsFireNowAction;
        _optimisticOrderStatuses[orderId] = targetStatus;
        if (mounted) setState(() {});

        await posService.transitionKdsOrder(
          orderId: orderId,
          action: targetStatus,
          userScope: userScope,
          isManagerAuthorized: canApprove,
          extraUpdates: const {'kdsFiredEarly': true},
          cachedOrderData: orderData,
        );
        if (!isPreCooked &&
            PrinterConfigService.instance.autoPrintKotOnAccept &&
            mounted) {
          unawaited(_autoPrintKotForKdsOrder(orderId, orderData));
        }
        writeSucceeded = true;
        return true;
      }

      if (effectiveStatus == _kdsForceStaleCancel) {
        if (_staleCancellingOrderIds.contains(orderId)) return false;
        _staleCancellingOrderIds.add(orderId);

        final orderBranches = orderData != null
            ? PosOrderLifecycle.branchIdsFromData(orderData)
            : const <String>[];
        final hasBranchAccess = userScope.isSuperAdmin ||
            userScope.isDevAdmin ||
            (orderBranches.isNotEmpty &&
                orderBranches.any(userScope.branchIds.contains)) ||
            (orderBranches.isEmpty && userScope.branchIds.isNotEmpty);
        if (!hasBranchAccess) {
          if (mounted) {
            final messengerCtx =
                (feedbackContext != null && feedbackContext.mounted)
                    ? feedbackContext
                    : context;
            /* snackbar suppressed in POS */
          }
          return false;
        }

        final currentStage = PosService.getOrderStatus(orderData ?? {});
        if (currentStage == AppConstants.statusCancelled ||
            currentStage == 'completed') {
          return true;
        }

        effectiveStatus = _kdsCancelOrderAction;
        expectedTargetStatus = AppConstants.statusCancelled;
        reason = 'Stale order force-cancelled from KDS';
      } else if (effectiveStatus == _kdsRejectPendingAction ||
          effectiveStatus == _kdsCancelOrderAction) {
        final isAggregatorReject = effectiveStatus == _kdsRejectPendingAction &&
            (orderData?['isAggregatorOrder'] == true);
        reason = await _promptKitchenCancellationReason(
          title: isAggregatorReject
              ? 'Reject Aggregator Order?'
              : canApprove
                  ? 'Cancel Order?'
                  : 'Request Cancellation?',
          confirmText: isAggregatorReject
              ? 'Reject Order'
              : canApprove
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

      final isCancelAction = effectiveStatus == _kdsCancelOrderAction ||
          effectiveStatus == _kdsRejectPendingAction ||
          effectiveStatus == _kdsApproveCancellationAction ||
          effectiveStatus == AppConstants.statusCancelled ||
          effectiveStatus == 'cancelled';
      final requestCancellationOnly =
          !canApprove && effectiveStatus == _kdsCancelOrderAction;
      final isDismissAction = effectiveStatus == 'dismiss_cancelled' ||
          effectiveStatus == 'acknowledge_cancelled';

      if (isDismissAction ||
          (!requestCancellationOnly &&
              (effectiveStatus == _kdsCancelOrderAction ||
                  effectiveStatus == _kdsApproveCancellationAction ||
                  effectiveStatus == _kdsRejectPendingAction))) {
        _optimisticDismissedOrderIds.add(orderId);
      }

      if (isDismissAction ||
          requestCancellationOnly ||
          effectiveStatus == _kdsRejectCancellationAction) {
        _optimisticOrderStatuses.remove(orderId);
        expectedTargetStatus = effectiveStatus;
      } else {
        final optStatus = (isCancelAction && !requestCancellationOnly)
            ? AppConstants.statusCancelled
            : effectiveStatus;
        _optimisticOrderStatuses[orderId] = optStatus;
        expectedTargetStatus = optStatus;
      }
      if (mounted) setState(() {});

      final successMessage = await posService.transitionKdsOrder(
        orderId: orderId,
        action: effectiveStatus,
        reason: reason?.trim(),
        userScope: userScope,
        requestCancellationOnly: requestCancellationOnly,
        isManagerAuthorized: canApprove,
        extraUpdates: extraUpdates,
        cachedOrderData: orderData,
      );

      debugPrint('KDS: Updated $orderId -> $newStatus${isRecall ? " (RECALL)" : ""}');

      final normalizedEffective = effectiveStatus.trim().toLowerCase();
      final isAcceptAction = normalizedEffective == AppConstants.statusPreparing ||
          normalizedEffective == 'preparing' ||
          normalizedEffective == 'accept' ||
          normalizedEffective == 'accepted';

      final printConfigForAccept = PrinterConfigService.instance;
      if (isAcceptAction &&
          mounted &&
          (printConfigForAccept.autoPrintKotOnAccept ||
              (isRecall &&
                  printConfigForAccept.resolveKotTargetSlots().isNotEmpty &&
                  printConfigForAccept.autoPrintKotOnPosSubmit))) {
        debugPrint(
            '🖨️ [KDS] ${isRecall ? "Recall" : "Manual Accept"} triggered for order $orderId -> Printing KOT...');
        unawaited(_autoPrintKotForKdsOrder(
          orderId,
          orderData,
          isRecall: isRecall,
        ));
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
        final isActualCancellation = !requestCancellationOnly &&
            (newStatus == _kdsRejectPendingAction ||
                newStatus == _kdsCancelOrderAction ||
                newStatus == _kdsApproveCancellationAction ||
                newStatus == _kdsForceStaleCancel);

        final printConfig = PrinterConfigService.instance;
        if (isActualCancellation &&
            printConfig.resolveKotTargetSlots().isNotEmpty &&
            (printConfig.autoPrintKotOnAccept ||
                printConfig.autoPrintKotOnPosSubmit)) {
          final printCtx = context;
          final cancelReasonText = reason?.trim();
          unawaited(() async {
            try {
              final doc = await FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .doc(orderId)
                  .get();
              if (doc.exists && printCtx.mounted) {
                await PrintingService.printKOT(
                  printCtx,
                  doc,
                  ticketType: KotTicketType.cancel,
                  changeReason: cancelReasonText,
                  forceReprint: true,
                );
              }
            } catch (_) {}
          }());
        }

        if (isActualCancellation ||
            requestCancellationOnly ||
            newStatus == _kdsRejectCancellationAction) {
          final displayMessage = isBulk && isActualCancellation
              ? 'Bulk Order cancelled. Stock and table holds released.'
              : successMessage;
          debugPrint('ℹ️ KDS: $displayMessage');
        }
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
        if (feedbackContext != null && feedbackContext.mounted) {
          final isCurrentRoute =
              ModalRoute.of(feedbackContext)?.isCurrent ?? true;
          if (isCurrentRoute) {
            showAppErrorDialog(
              feedbackContext,
              Exception(PosService.displayKdsError(e)),
            );
          } else {
            /* snackbar suppressed in POS */
          }
        } else {
          final isCurrentRoute = ModalRoute.of(context)?.isCurrent ?? true;
          if (isCurrentRoute) {
            showAppErrorDialog(
              context,
              Exception(PosService.displayKdsError(e)),
            );
          } else {
            /* snackbar suppressed in POS */
          }
        }
      }
      return false;
    } finally {
      _inFlightKdsTransitions.remove(orderId);
      _processingOrders.remove(orderId);
      if (!writeSucceeded) {
        _autoAcceptingOrderIds.remove(orderId);
      } else {
        // H3 FIX: Keep card in spinner state until the Firestore stream confirms
        // the expected target transition (with a 3s safety timeout fallback).
        _confirmedTransitions.add(orderId);
        if (expectedTargetStatus != null) {
          _confirmedTransitionTargets[orderId] = expectedTargetStatus;
        }
        _confirmedTransitionTimers[orderId]?.cancel();
        _confirmedTransitionTimers[orderId] =
            Timer(const Duration(seconds: 3), () {
          _confirmedTransitionTimers.remove(orderId);
          _confirmedTransitionTargets.remove(orderId);
          if (_confirmedTransitions.remove(orderId) && mounted) {
            setState(() {});
          }
        });
      }
      if (mounted) setState(() {});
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
  final ValueListenable<DateTime>? nowListenable;
  final List<AggregatorConfig> aggregatorConfigs;
  final Future<void> Function(String status) onStatusUpdate;
  final VoidCallback onTap;
  final String selectedStation;
  final Map<String, dynamic>? dataOverride;
  final Future<bool> Function(
    BuildContext context,
    DocumentSnapshot<Map<String, dynamic>> orderDoc, {
    int? targetRound,
    bool forceReprint,
  })? printKotFn;

  const OdooKdsCard({
    super.key,
    required this.orderDoc,
    required this.isDuplicate,
    required this.isProcessing,
    required this.onStatusUpdate,
    required this.onTap,
    required this.now,
    this.nowListenable,
    this.isRecall = false,
    this.isGrid = false,
    this.aggregatorConfigs = const [],
    this.selectedStation = 'All Stations',
    this.dataOverride,
    this.printKotFn,
  });

  @override
  State<OdooKdsCard> createState() => _OdooKdsCardState();
}

class _OdooKdsCardState extends State<OdooKdsCard> {
  late Map<String, dynamic> _data;
  final Set<int> _bumpedItems = {};
  final Set<String> _bumpedLineIds = {};
  final Set<String> _syncingItems = {};
  bool _hasUnsyncedOfflineBump = false;
  bool _printingKot = false;
  String? _tappedActionKey;

  DateTime get _effectiveNow => widget.nowListenable?.value ?? widget.now;

  Widget _withLiveNow(Widget Function(DateTime now) builder) {
    final listenable = widget.nowListenable;
    if (widget.isRecall || listenable == null) {
      return builder(widget.now);
    }
    return ValueListenableBuilder<DateTime>(
      valueListenable: listenable,
      builder: (context, liveNow, _) => builder(liveNow),
    );
  }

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
    if (!widget.isProcessing && old.isProcessing) {
      _tappedActionKey = null;
    }
    final prevItems = previousData['items'] as List? ?? previousData['orderItems'] as List?;
    final newItems = _data['items'] as List? ?? _data['orderItems'] as List?;
    final itemsChanged = !_deepDynamicEquals(prevItems, newItems) ||
        !_deepDynamicEquals(
            previousData['cancelledItems'] as List?, _data['cancelledItems'] as List?) ||
        previousData['addOnRound'] != _data['addOnRound'] ||
        previousData['addOnRevision'] != _data['addOnRevision'] ||
        previousData['hasActiveAddOns'] != _data['hasActiveAddOns'];
    final completedChanged =
        !listEquals(previousData['completedItems'] as List?, _data['completedItems'] as List?) ||
        !listEquals(previousData['completedItemLineIds'] as List?, _data['completedItemLineIds'] as List?);
    final statusChanged = previousData['status'] != _data['status'] ||
        previousData['orderStatus'] != _data['orderStatus'];
    final docSwapped = widget.orderDoc.id != old.orderDoc.id;
    if (docSwapped) {
      _hasUnsyncedOfflineBump = false;
      _tappedActionKey = null;
      _loadBumpedItems();
    } else if (completedChanged || itemsChanged || statusChanged) {
      if (!_hasUnsyncedOfflineBump || completedChanged) {
        _hasUnsyncedOfflineBump = false;
        _loadBumpedItems();
      }
    }
  }

  static bool _deepDynamicEquals(dynamic a, dynamic b) {
    if (identical(a, b)) return true;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (int i = 0; i < a.length; i++) {
        if (!_deepDynamicEquals(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key) ||
            !_deepDynamicEquals(entry.value, b[entry.key])) {
          return false;
        }
      }
      return true;
    }
    return a == b;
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
    if (widget.isProcessing || widget.isRecall) return;
    final currentNow = _effectiveNow;
    final stage = PosService.getOrderStatus(_data);
    final isCancelled = stage == AppConstants.statusCancelled;
    final isOrderServed = stage == AppConstants.statusServed ||
        stage == 'completed' ||
        stage == AppConstants.statusPaid ||
        stage == AppConstants.statusCollected ||
        stage == AppConstants.statusPickedUp ||
        stage == AppConstants.statusDelivered;
    final awaitingChefDecision = PosService.requiresKitchenDecision(_data);
    final hasPendingCancellation =
        PosService.hasPendingCancellationRequest(_data);
    final isFutureScheduled =
        PosOrderLifecycle.isFutureScheduled(_data, now: currentNow);
    if (isCancelled ||
        isOrderServed ||
        awaitingChefDecision ||
        hasPendingCancellation ||
        isFutureScheduled) {
      return;
    }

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

    final userScope = context.read<UserScopeService>();
    final connectivity = context.read<ConnectivityService?>();
    final posService = context.read<PosService>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await posService.updateKdsItemStatus(
            orderId: widget.orderDoc.id,
            itemIndex: index,
            lineId: lineId,
            completed: !wasBumped,
            userScope: userScope,
          );
      _hasUnsyncedOfflineBump = false;
    } catch (e) {
      final isOnline = connectivity?.isOnline ?? true;
      final persistenceBackedOffline =
          !kIsWeb && ConnectionUtils.isOfflineError(e) && !isOnline;
      if (persistenceBackedOffline) {
        _hasUnsyncedOfflineBump = true;
        AppLogger.warning(
            'KDS: Item bump queued offline on local store (will sync on reconnect): $e');
        if (mounted && messenger != null && messenger.mounted) {
          messenger.hideCurrentSnackBar();
          /* snackbar suppressed in POS */
        }
      } else {
        _hasUnsyncedOfflineBump = false;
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

  static String _firstNonEmptyText(Iterable<dynamic> candidates) {
    for (final c in candidates) {
      final text = c?.toString().trim() ?? '';
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  static String _formatQuantity(dynamic rawQty) {
    if (rawQty is int) return rawQty.toString();
    if (rawQty is num) {
      final d = rawQty.toDouble();
      return d == d.truncateToDouble()
          ? d.toInt().toString()
          : d.toStringAsFixed(1);
    }
    final text = rawQty?.toString().trim() ?? '';
    if (text.isEmpty) return '1';
    final parsed = num.tryParse(text);
    if (parsed == null) return text;
    final d = parsed.toDouble();
    return d == d.truncateToDouble()
        ? d.toInt().toString()
        : d.toStringAsFixed(1);
  }

  static List<String> _extractTagList(Iterable<dynamic> candidates) {
    final result = <String>[];
    final seen = <String>{};
    for (final raw in candidates) {
      if (raw == null) continue;
      if (raw is Iterable) {
        for (final entry in raw) {
          final label = entry is Map
              ? _firstNonEmptyText([entry['name'], entry['label'], entry['title']])
              : entry.toString().trim();
          if (label.isNotEmpty && seen.add(label.toLowerCase())) {
            result.add(label);
          }
        }
      } else {
        for (final part in raw.toString().split(',')) {
          final label = part.trim();
          if (label.isNotEmpty && seen.add(label.toLowerCase())) {
            result.add(label);
          }
        }
      }
    }
    return result;
  }

  static List<String> _extractAllModifiers(Map<String, dynamic> item) {
    final labels = <String>[];
    final seen = <String>{};
    for (final key in const ['addons', 'addOns', 'modifiers', 'extras']) {
      for (final label in KdsData.addonLabels(item[key])) {
        if (seen.add(label.toLowerCase())) {
          labels.add(label);
        }
      }
    }
    return labels;
  }

  String _formatScheduledCountdown(DateTime scheduledDateTime, DateTime currentNow) {
    final diff = scheduledDateTime.toUtc().difference(currentNow.toUtc());
    if (diff.isNegative) {
      return 'Due now';
    } else if (diff.inDays >= 1) {
      return 'In ${diff.inDays}d';
    } else if (diff.inHours >= 1) {
      return 'In ${diff.inHours}h';
    } else if (diff.inMinutes >= 1) {
      return 'In ${diff.inMinutes}m';
    } else {
      return 'In <1m';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final currentNow = _effectiveNow;
    final rawStatus = _data['status']?.toString() ?? 'pending';
    final stage = PosService.getOrderStatus(_data);
    final items = KdsData.mapList(_data['items'] ?? _data['orderItems']);
    final cancelledItems = KdsData.mapList(_data['cancelledItems']);
    final orderNotes = _firstNonEmptyText([
      _data['notes'],
      _data['specialInstructions'],
      _data['kitchenNotes'],
      _data['allergyNote'],
      _data['allergenWarnings'],
      _data['customerNote'],
      _data['deliveryInstructions'],
    ]);

    int elapsed;
    if (widget.isRecall) {
      final fulfillmentTs = _data['servedAt'] ??
          _data['completedAt'] ??
          _data['collectedAt'] ??
          _data['paidAt'] ??
          _data['lastUpdated'] ??
          _data['timestamp'];
      elapsed = KdsData.elapsedMinutes(fulfillmentTs, now: currentNow);
    } else if (_data['hasActiveAddOns'] == true &&
        (_data['addOnSubmittedAt'] != null || _data['lastUpdated'] != null)) {
      // EC-KDS-4 FIX: Prefer immutable addOnSubmittedAt so bumping items does not reset the add-on SLA timer.
      elapsed = KdsData.elapsedMinutes(
        _data['addOnSubmittedAt'] ?? _data['lastUpdated'],
        now: currentNow,
      );
    } else {
      elapsed = KdsData.elapsedMinutes(_data['timestamp'], now: currentNow);
    }

    // Order metadata
    final orderNum = OrderNumberHelper.formatShortFromOrder(
      _data,
      orderId: widget.orderDoc.id,
    );
    final orderNumLabel =
        orderNum.isEmpty ? OrderNumberHelper.loadingText : '#$orderNum';
    final rawTableName = _data['tableName']?.toString().trim() ?? '';
    final tableName = rawTableName.isNotEmpty
        ? rawTableName
        : (_data['tableNumber']?.toString().trim() ?? '');
    final pagerNumber = PosOrderLifecycle.pagerNumberFromData(_data);
    final isCounterDineIn = PosOrderLifecycle.isCounterDineInOrder(_data);
    final tablePrefix = tableName.isNotEmpty
        ? tableName
        : (isCounterDineIn
            ? (pagerNumber != null ? 'PAGER $pagerNumber' : 'DINE IN')
            : 'Order');
    final previousTableName = _data['previousTableName']?.toString() ?? '';
    final rawCreatedBy = _firstNonEmptyText([
      _data['createdByName'],
      _data['staffName'],
      _data['createdBy'],
    ]);
    final createdBy = _cleanName(rawCreatedBy);
    final guestCount = KdsData.intValue(
      _data['guestCount'] ?? _data['numberOfGuests'],
      fallback: 1,
    );
    // Order type + source
    final orderType =
        (_data['Order_type'] ?? _data['orderType'] ?? '').toString();
    final source = KdsData.source(_data);
    final bool isQrOrder = PosOrderLifecycle.isQrOrder(_data);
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

    final scheduledDateTime = PosOrderLifecycle.scheduledTimeFromData(_data);
    final isFutureScheduled =
        PosOrderLifecycle.isFutureScheduled(_data, now: currentNow);
    final bool isPreCooked = _data['isPreCooked'] == true;
    final bool isBulkOrder = _data['bulkOrderId'] != null &&
        _data['bulkOrderId'].toString().trim().isNotEmpty;

    final rawStatusLower = rawStatus.trim().toLowerCase();
    final isNew = cardStatus == _KdsCardStatus.toCook &&
        (stage == AppConstants.statusPending ||
            rawStatusLower == AppConstants.statusNeedsAssignment ||
            rawStatusLower == 'placed');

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
      borderWidth = 2.5;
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

    final scheduledTextColor =
        isDark ? Colors.deepPurple.shade200 : Colors.deepPurple.shade800;
    final preCookedTextColor =
        isDark ? Colors.teal.shade200 : Colors.teal.shade800;
    final notesTextColor =
        isDark ? Colors.amber.shade200 : Colors.amber.shade900;
    final notesIconColor =
        isDark ? Colors.amber.shade300 : Colors.amber.shade800;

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
                      Expanded(
                        flex: 3,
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
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        flex: 4,
                        child: _withLiveNow((liveNow) {
                          final countdown = scheduledDateTime != null
                              ? _formatScheduledCountdown(scheduledDateTime, liveNow)
                              : '';
                          return _buildHeaderBadges(
                            isNew: isNew,
                            isOfflineQueued: isOfflineQueued,
                            source: source,
                            isQrOrder: isQrOrder,
                            guestCount: guestCount,
                            isBulkOrder: isBulkOrder,
                            isPreCooked: isPreCooked,
                            isScheduled: isFutureScheduled,
                            scheduledCountdown: countdown,
                          );
                        }),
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
                              size: 12,
                              color: isDark ? Colors.orange[300] : Colors.orange[700]),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              '← from $previousTableName',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Colors.orange[300] : Colors.orange[700],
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
                            _withLiveNow((liveNow) {
                              final secs =
                                  PosService.getKitchenDecisionSecondsRemaining(
                                _data,
                                now: liveNow,
                              );
                              return _buildChefDecisionBadge(secs);
                            }),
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
                                style: TextStyle(
                                    fontSize: 10,
                                    color: isDark
                                        ? const Color(0xFFF48FB1)
                                        : const Color(0xFFE91E8C),
                                    fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _withLiveNow((liveNow) {
                    int liveElapsed;
                    if (widget.isRecall) {
                      final ts = _data['servedAt'] ??
                          _data['completedAt'] ??
                          _data['collectedAt'] ??
                          _data['paidAt'] ??
                          _data['lastUpdated'] ??
                          _data['timestamp'];
                      liveElapsed = KdsData.elapsedMinutes(ts, now: liveNow);
                    } else if (_data['hasActiveAddOns'] == true &&
                        (_data['addOnSubmittedAt'] != null ||
                            _data['lastUpdated'] != null)) {
                      liveElapsed = KdsData.elapsedMinutes(
                        _data['addOnSubmittedAt'] ?? _data['lastUpdated'],
                        now: liveNow,
                      );
                    } else {
                      liveElapsed =
                          KdsData.elapsedMinutes(_data['timestamp'], now: liveNow);
                    }
                    return _buildTimerBadge(liveElapsed);
                  }),
                ],
              ),
            ),

            if (widget.isRecall) _buildRecallSafetyStrip(colors),

            if (RafeeqDeliveryService.isRafeeqOrder(
              _data,
              configs: widget.aggregatorConfigs,
            )) ...[
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: RafeeqDeliveryStatusCard(
                  orderId: widget.orderDoc.id,
                  orderData: _data,
                  aggregatorConfigs: widget.aggregatorConfigs,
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
                      Icon(Icons.notes, size: 14, color: notesIconColor),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          orderNotes,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: notesTextColor,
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
                child: _withLiveNow((liveNow) {
                  final localSched =
                      TimeUtils.getRestaurantTime(scheduledDateTime);
                  final countdown =
                      _formatScheduledCountdown(scheduledDateTime, liveNow);
                  return Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                          color: Colors.deepPurple.shade400
                              .withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.event_note_rounded,
                            size: 14, color: scheduledTextColor),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Scheduled for ${localSched.day.toString().padLeft(2, '0')}/${localSched.month.toString().padLeft(2, '0')}/${localSched.year} ${localSched.hour.toString().padLeft(2, '0')}:${localSched.minute.toString().padLeft(2, '0')} ($countdown). Tap "Fire to Kitchen Now" below to start prep immediately.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: scheduledTextColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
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
                      Icon(Icons.inventory_2_outlined,
                          size: 14, color: preCookedTextColor),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Pre-cooked dishes from Central Kitchen stored at branch. Warming & packing only (no raw cooking needed).',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: preCookedTextColor,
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
      now: _effectiveNow.toUtc(),
    );
  }

  bool get _isCriticallyStaleOrder {
    return PosService.isCriticallyStaleOrderData(
      _data,
      now: _effectiveNow.toUtc(),
    );
  }

  String _staleAgeLabel() {
    // Use the same multi-timestamp basis as _isStaleOrder for consistency.
    final elapsed = PosService.staleElapsedMinutes(
      _data,
      now: _effectiveNow.toUtc(),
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

  Future<void> _triggerCardAction(String action) async {
    if (action.isEmpty || widget.isProcessing || _tappedActionKey != null) {
      return;
    }
    setState(() => _tappedActionKey = action);
    try {
      await widget.onStatusUpdate(action);
    } finally {
      if (mounted) {
        setState(() => _tappedActionKey = null);
      }
    }
  }

  Future<void> _confirmStaleAction(
    String targetAction, {
    required bool isPaid,
  }) async {
    if (widget.isProcessing || _tappedActionKey != null) return;
    final orderNumber = OrderNumberHelper.formatShortFromOrder(
      _data,
      orderId: widget.orderDoc.id,
    );
    final orderNumberDisplay = orderNumber.isEmpty ? '' : '#$orderNumber';
    final ageLabel = _staleAgeLabel();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          isPaid ? 'Mark Stale Order Complete?' : 'Force Cancel Stale Order?',
        ),
        content: Text(
          isPaid
              ? 'Paid order $orderNumberDisplay has been inactive for $ageLabel. Mark it as completed and remove it from active KDS?'
              : 'Unpaid order $orderNumberDisplay has been inactive for $ageLabel. Force cancel this abandoned order?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep Order'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  isPaid ? Colors.green.shade800 : Colors.red.shade800,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(isPaid ? 'Mark Complete' : 'Force Cancel'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _triggerCardAction(targetAction);
    }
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheduledColor =
        isDark ? Colors.deepPurple.shade200 : Colors.deepPurple;
    final preCookedColor = isDark ? Colors.teal.shade200 : Colors.teal;
    final bulkTextColor =
        isDark ? const Color(0xFFF48FB1) : const Color(0xFFC51162);
    final newTextColor =
        isDark ? const Color(0xFF90CAF9) : const Color(0xFF1976D2);
    final syncingTextColor =
        isDark ? Colors.amber.shade200 : Colors.amber.shade900;
    final syncingBorderColor =
        isDark ? Colors.amber.shade400 : Colors.amber.shade700;
    final qrColor = isDark ? Colors.cyan.shade200 : Colors.cyan.shade800;
    final staleColor = _isCriticallyStaleOrder
        ? (isDark ? Colors.red.shade300 : Colors.red)
        : (isDark ? Colors.deepOrange.shade300 : Colors.deepOrange);

    return Align(
      alignment: Alignment.centerRight,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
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
                  border: Border.all(color: scheduledColor, width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'SCHEDULED: $scheduledCountdown',
                  style: TextStyle(
                    color: scheduledColor,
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
                  border: Border.all(color: preCookedColor, width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'PRE-COOKED (CK)',
                  style: TextStyle(
                    color: preCookedColor,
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
                child: Text(
                  'BULK ORDER',
                  style: TextStyle(
                    color: bulkTextColor,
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
                child: Text(
                  'NEW ORDER',
                  style: TextStyle(
                    color: newTextColor,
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
                  border: Border.all(color: syncingBorderColor, width: 1.3),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_upload_outlined,
                        size: 10, color: syncingTextColor),
                    const SizedBox(width: 3),
                    Text(
                      'SYNCING',
                      style: TextStyle(
                        color: syncingTextColor,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ],
                ),
              ),
            if (source.isNotEmpty) ...[
              Builder(builder: (_) {
                final rawSourceColor = KDSConfig.getSourceColor(source);
                final readableSourceColor = isDark &&
                        ThemeData.estimateBrightnessForColor(rawSourceColor) ==
                            Brightness.dark
                    ? Color.lerp(rawSourceColor, Colors.white, 0.45)!
                    : rawSourceColor;
                return Container(
                  margin: const EdgeInsets.only(left: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: rawSourceColor.withValues(alpha: 0.12),
                    border: Border.all(color: readableSourceColor),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    KDSConfig.getSourceLabel(source),
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      color: readableSourceColor,
                    ),
                  ),
                );
              }),
            ],
            if (isQrOrder)
              Container(
                margin: const EdgeInsets.only(left: 4),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.cyan.withValues(alpha: 0.15),
                  border: Border.all(color: qrColor),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.phone_android, size: 9, color: qrColor),
                    const SizedBox(width: 2),
                    Text(
                      'QR TABLE',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: qrColor,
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
                    color: staleColor,
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_isCriticallyStaleOrder) ...[
                      const _BlinkingDot(color: Colors.red),
                      const SizedBox(width: 4),
                    ],
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 10,
                      color: staleColor,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      'STALE ${_staleAgeLabel()}',
                      style: TextStyle(
                        color: staleColor,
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
              message: _printingKot ? 'Printing KOT...' : 'Print KOT',
              child: InkWell(
                onTap: _printingKot
                    ? null
                    : () async {
                        setState(() => _printingKot = true);
                        try {
                          final printFn =
                              widget.printKotFn ?? PrintingService.printKOT;
                          final printed = await printFn(
                            context,
                            widget.orderDoc,
                            forceReprint: true,
                          );
                          if (!mounted) return;
                          if (!printed) {
                            final messenger = ScaffoldMessenger.maybeOf(context);
                            messenger?.hideCurrentSnackBar();
                            /* snackbar suppressed in POS */
                          }
                        } catch (e) {
                          if (!mounted) return;
                          showAppErrorDialog(
                            context,
                            Exception(
                              'Could not print KOT: ${PosService.displayError(e)}',
                            ),
                          );
                        } finally {
                          if (mounted) {
                            setState(() => _printingKot = false);
                          }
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
                  child: _printingKot
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.green,
                          ),
                        )
                      : const Icon(Icons.print, size: 16, color: Colors.green),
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final normalizedStage = PosOrderLifecycle.normalizeOrderStage(status);
    final isCancelled = normalizedStage == AppConstants.statusCancelled ||
        status == 'cancelled' ||
        status == 'canceled';
    final isOrderServed = normalizedStage == AppConstants.statusServed ||
        normalizedStage == 'completed' ||
        normalizedStage == AppConstants.statusPaid ||
        normalizedStage == AppConstants.statusCollected ||
        normalizedStage == AppConstants.statusPickedUp ||
        normalizedStage == AppConstants.statusDelivered ||
        status == AppConstants.statusServed ||
        status == 'completed' ||
        status == AppConstants.statusPaid ||
        status == AppConstants.statusCollected ||
        status == AppConstants.statusPickedUp ||
        status == AppConstants.statusDelivered;
    final isPreparingStage =
        normalizedStage == AppConstants.statusPreparing ||
            normalizedStage == AppConstants.statusPending ||
            normalizedStage == AppConstants.statusNeedsAssignment ||
            normalizedStage == AppConstants.statusRiderAssigned;

    final awaitingChefDecision = PosService.requiresKitchenDecision(_data);
    final hasPendingCancellation =
        PosService.hasPendingCancellationRequest(_data);
    final isFutureScheduled =
        PosOrderLifecycle.isFutureScheduled(_data, now: _effectiveNow);

    final preCookedColor = isDark ? Colors.teal.shade200 : Colors.teal;
    final addOnColor =
        isDark ? const Color(0xFFF48FB1) : const Color(0xFFE91E8C);
    final notesColor =
        isDark ? const Color(0xFFFFB74D) : const Color(0xFFFF8F00);

    // Combine active and cancelled items for display
    final allItems = <Map<String, dynamic>>[...items, ...cancelledItems];

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      shrinkWrap: !widget.isGrid,
      physics: widget.isGrid ? null : const NeverScrollableScrollPhysics(),
      itemCount: allItems.length,
      itemBuilder: (context, idx) {
        final item = allItems[idx];
        final baseName = _firstNonEmptyText([
          item['name'],
          item['menuItemName'],
          item['itemName'],
          item['dishName'],
          item['title'],
        ]);
        final variantName = _firstNonEmptyText([
          item['variantName'],
          item['variant'],
        ]);
        final name = baseName.isEmpty
            ? 'Item'
            : (variantName.isNotEmpty &&
                    !baseName.toLowerCase().contains(variantName.toLowerCase())
                ? '$baseName ($variantName)'
                : baseName);
        final qty = _formatQuantity(
          item['quantity'] ?? item['qty'] ?? item['count'] ?? item['itemCount'],
        );
        final bool isItemCancelled =
            KdsData.isItemCancelled(item) || idx >= items.length;

        final isBumped = _isItemBumped(idx, item);
        final syncKey = _itemSyncKey(idx, item);
        final isSyncingItem = _syncingItems.contains(syncKey);
        final isCurrentAddOn =
            !isItemCancelled && hasActiveAddOns && idx >= previousItemCount;
        final isPreviousRoundDish =
            hasActiveAddOns && previousItemCount > 0 && idx < previousItemCount;
        final bool isDishServed =
            isOrderServed || (!isPreparingStage && isBumped);
        final bool isCrossed = isPreviousRoundDish || isDishServed;
        final bool isStationFilterActive =
            widget.selectedStation != 'All Stations' &&
            widget.selectedStation != 'All';
        final bool isItemForSelectedStation = !isStationFilterActive ||
            KdsData.isItemForStation(item, widget.selectedStation);
        final canBumpItem = !widget.isRecall &&
            !widget.isProcessing &&
            !isItemCancelled &&
            !isCancelled &&
            !isOrderServed &&
            !awaitingChefDecision &&
            !hasPendingCancellation &&
            !isFutureScheduled &&
            !isSyncingItem &&
            !isPreviousRoundDish &&
            (!isStationFilterActive || isItemForSelectedStation);
        final String itemStationLabel = _firstNonEmptyText([
          item['station'],
          item['kitchenStation'],
          item['category'],
        ]);
        final String itemNotes = _firstNonEmptyText([
          item['notes'],
          item['kitchenNotes'],
          item['specialInstructions'],
          item['comment'],
          item['itemNotes'],
          item['instructions'],
        ]);
        final List<String> allergens = _extractTagList([
          item['allergens'],
          item['allergenWarnings'],
          item['allergyNote'],
        ]);
        final List<String> removals = _extractTagList([
          item['removals'],
          item['without'],
          item['excluded'],
        ]);
        final List<String> modifiers = _extractAllModifiers(item);
        final bool isSubLineCrossed =
            isCrossed || isCancelled || isItemCancelled;

        final itemRowWidget = InkWell(
          onTap: canBumpItem ? () => _bumpItem(idx, item) : null,
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Qty — non-clipping box so large counts (e.g. 100x+) stay readable
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 44),
                  child: Text(
                    '${qty}x',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: (isCancelled || isItemCancelled)
                          ? Colors.red.shade300
                          : (isCrossed ? colors.textMuted : colors.textSecondary),
                      decoration: isSubLineCrossed
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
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
                                      ? addOnColor
                                      : colors.textPrimary,
                          decoration: isSubLineCrossed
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
                                color: preCookedColor.withValues(alpha: 0.45),
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              'PRE-COOKED (CENTRAL KITCHEN) - WARMING ONLY',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: preCookedColor,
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
                      // ── Allergens ──
                      if (allergens.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'ALLERGY: ${allergens.join(', ')}',
                            style: TextStyle(
                              fontSize: 11,
                              color: isSubLineCrossed
                                  ? colors.textMuted
                                  : (isDark
                                      ? Colors.red.shade300
                                      : Colors.red.shade700),
                              fontWeight: FontWeight.w800,
                              decoration: isSubLineCrossed
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                      // ── Removals / Without ──
                      if (removals.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'NO: ${removals.join(', ')}',
                            style: TextStyle(
                              fontSize: 11,
                              color: isSubLineCrossed
                                  ? colors.textMuted
                                  : (isDark
                                      ? Colors.orange.shade300
                                      : Colors.deepOrange.shade700),
                              fontWeight: FontWeight.w700,
                              decoration: isSubLineCrossed
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                      // ── Kitchen Notes ──
                      if (itemNotes.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            '⚠ $itemNotes',
                            style: TextStyle(
                              fontSize: 12,
                              color: isSubLineCrossed
                                  ? colors.textMuted
                                  : notesColor,
                              fontWeight: FontWeight.w600,
                              decoration: isSubLineCrossed
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                      // ── Modifiers / Add-ons Display ──
                      if (modifiers.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4, left: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: modifiers.map((addon) {
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 3,
                                      height: 3,
                                      decoration: BoxDecoration(
                                        color: isSubLineCrossed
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
                                          color: isSubLineCrossed
                                              ? colors.textMuted
                                              : colors.textSecondary,
                                          decoration: isSubLineCrossed
                                              ? TextDecoration.lineThrough
                                              : null,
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
                      border: Border.all(color: addOnColor),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('NEW',
                        style: TextStyle(
                            fontSize: 9,
                            color: addOnColor,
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

  Widget _buildRecallSafetyStrip(AppThemeColors colors) {
    final isPaid = PosOrderLifecycle.isPaymentCaptured(_data);
    final normalizedRaw =
        AppConstants.normalizeStatus(_data['status']?.toString()).toLowerCase();
    final stage = PosService.getOrderStatus(_data).toLowerCase();
    final String statusLabel;
    final Color statusColor;
    final deliveredLower = AppConstants.statusDelivered.toLowerCase();
    final pickedUpLower = AppConstants.statusPickedUp.toLowerCase();
    final pickedUpLegacyLower = AppConstants.statusPickedUpLegacy.toLowerCase();
    if (normalizedRaw == deliveredLower || stage == deliveredLower) {
      statusLabel = 'DELIVERED';
      statusColor = Colors.red.shade700;
    } else if (normalizedRaw == pickedUpLower ||
        normalizedRaw == pickedUpLegacyLower ||
        stage == pickedUpLower ||
        stage == pickedUpLegacyLower) {
      statusLabel = 'PICKED UP';
      statusColor = Colors.deepOrange.shade700;
    } else if (normalizedRaw == AppConstants.statusServed.toLowerCase() ||
        stage == AppConstants.statusServed.toLowerCase()) {
      statusLabel = 'SERVED';
      statusColor = Colors.blue.shade700;
    } else if (normalizedRaw == AppConstants.statusCollected.toLowerCase()) {
      statusLabel = 'COLLECTED';
      statusColor = Colors.teal.shade700;
    } else if (normalizedRaw == AppConstants.statusPaid.toLowerCase() ||
        stage == 'completed') {
      statusLabel = 'COMPLETED';
      statusColor = Colors.blueGrey.shade700;
    } else {
      statusLabel = stage.replaceAll('_', ' ').toUpperCase();
      statusColor = Colors.blueGrey.shade700;
    }

    final isRafeeq = RafeeqDeliveryService.isRafeeqOrder(
      _data,
      configs: widget.aggregatorConfigs,
    );
    final aggCharge = AggregatorService.calculateOrderCharge(
      _data,
      configs: widget.aggregatorConfigs,
    );
    final is3pl =
        isRafeeq || (aggCharge.isAggregator && aggCharge.isThirdPartyRiderFlow);
    final rawType =
        (_data['Order_type'] ?? _data['orderType'] ?? '').toString().trim();

    Widget badge(String text, Color color) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: color.withValues(alpha: 0.45)),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Wrap(
        spacing: 5,
        runSpacing: 4,
        children: [
          badge(
            isPaid ? 'PAID' : 'UNPAID',
            isPaid ? Colors.green.shade700 : Colors.orange.shade800,
          ),
          badge(statusLabel, statusColor),
          if (is3pl) badge('3PL', Colors.purple.shade700),
          if (rawType.isNotEmpty)
            badge(
              rawType.replaceAll('_', ' ').toUpperCase(),
              colors.textSecondary,
            ),
        ],
      ),
    );
  }

  Widget _buildTimerBadge(int elapsed) {
    final colors = context.appColors;
    final String timeText;
    if (elapsed >= 60) {
      final hours = elapsed ~/ 60;
      final mins = elapsed % 60;
      timeText = mins > 0 ? '${hours}h $mins\'' : '${hours}h';
    } else {
      timeText = "$elapsed'";
    }

    if (widget.isRecall) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: colors.textMuted.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.history, size: 12, color: colors.textSecondary),
            const SizedBox(width: 4),
            Text(
              'Done · $timeText',
              style: TextStyle(
                fontSize: 12,
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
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

    final isFutureScheduled =
        PosOrderLifecycle.isFutureScheduled(_data, now: _effectiveNow);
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

    // CRITICALLY STALE ORDER (24h+): require confirmation before clearing or
    // force-cancelling abandoned orders.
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
          onCustomTap: () => _confirmStaleAction(terminalStatus, isPaid: true),
        );
      } else {
        return _decisionBtn(
          label: 'Force Cancel (Stale)',
          icon: Icons.delete_sweep_rounded,
          color: Colors.red.shade900,
          action: _kdsForceStaleCancel,
          onCustomTap: () =>
              _confirmStaleAction(_kdsForceStaleCancel, isPaid: false),
        );
      }
    }

    // Resolve the primary action label/state from lifecycle.
    Map<String, String>? action = PosService.getKdsPrimaryAction(
      _data,
      isRecall: widget.isRecall,
      aggregatorConfigs: widget.aggregatorConfigs,
    );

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

    if (canRequestCancellation) {
      return _buildPrimaryAndCancelActions(
        action: action,
        primaryColor: color,
        canApproveCancellation: canApproveCancellation,
        primaryEnabled: !isDisabled,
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
              borderRadius: const BorderRadius.only(
                bottomLeft: Radius.circular(7),
              ),
            ),
          ),
          Expanded(
            child: _decisionBtn(
              label: 'Accept',
              icon: Icons.check_rounded,
              color: const Color(0xFF2E7D32),
              action: AppConstants.statusPreparing,
              borderRadius: const BorderRadius.only(
                bottomRight: Radius.circular(7),
              ),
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
    final isBusy = widget.isProcessing &&
        (_tappedActionKey == null || _tappedActionKey == nextStatus);
    final canTap = enabled && !widget.isProcessing && _tappedActionKey == null;
    return Material(
      color: enabled ? color : color.withValues(alpha: 0.72),
      borderRadius: const BorderRadius.only(
        bottomLeft: Radius.circular(7),
        bottomRight: Radius.circular(7),
      ),
      child: InkWell(
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(7),
          bottomRight: Radius.circular(7),
        ),
        onTap: canTap ? () => _triggerCardAction(nextStatus) : null,
        child: Container(
          width: double.infinity,
          height: 38,
          alignment: Alignment.center,
          child: isBusy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      color: Colors.white, strokeWidth: 2))
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Tooltip(
                    message: label,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          letterSpacing: 0.5),
                    ),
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
            borderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(7),
            ),
          ),
        ),
        Expanded(
          child: _decisionBtn(
            label: 'Approve',
            icon: Icons.check_rounded,
            color: Colors.red.shade700,
            action: _kdsApproveCancellationAction,
            borderRadius: const BorderRadius.only(
              bottomRight: Radius.circular(7),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPrimaryAndCancelActions({
    required Map<String, dynamic> action,
    required Color primaryColor,
    required bool canApproveCancellation,
    bool primaryEnabled = true,
  }) {
    return Row(
      children: [
        Expanded(
          child: _decisionBtn(
            label: canApproveCancellation ? 'Cancel' : 'Request',
            icon: Icons.cancel_outlined,
            color: Colors.red.shade700,
            action: _kdsCancelOrderAction,
            borderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(7),
            ),
          ),
        ),
        Expanded(
          child: _decisionBtn(
            label: action['label']?.toString() ?? 'Update',
            icon: primaryEnabled
                ? Icons.arrow_forward_rounded
                : Icons.lock_clock_outlined,
            color: primaryColor,
            action: action['nextStatus']?.toString() ?? '',
            enabled: primaryEnabled,
            borderRadius: const BorderRadius.only(
              bottomRight: Radius.circular(7),
            ),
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
    bool enabled = true,
    BorderRadius? borderRadius,
    VoidCallback? onCustomTap,
  }) {
    final effectiveRadius = borderRadius ??
        const BorderRadius.only(
          bottomLeft: Radius.circular(7),
          bottomRight: Radius.circular(7),
        );
    final isBusy = widget.isProcessing &&
        (_tappedActionKey == null || _tappedActionKey == action);
    final canTap = enabled && !widget.isProcessing && _tappedActionKey == null;
    return Material(
      color: enabled ? color : color.withValues(alpha: 0.72),
      borderRadius: effectiveRadius,
      child: InkWell(
        borderRadius: effectiveRadius,
        onTap: canTap ? (onCustomTap ?? () => _triggerCardAction(action)) : null,
        child: SizedBox(
          height: 42,
          child: Center(
            child: isBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Tooltip(
                      message: label,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 17, color: Colors.white),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  _KdsCardStatus _cardStatus(String stage, Map<String, dynamic> data) {
    final normalized = PosOrderLifecycle.normalizeOrderStage(stage);
    if (normalized == AppConstants.statusCancelled ||
        stage == 'cancelled' ||
        stage == 'canceled') {
      return _KdsCardStatus.cancelled;
    }
    if (normalized == AppConstants.statusServed ||
        normalized == 'completed' ||
        normalized == AppConstants.statusPaid ||
        normalized == AppConstants.statusCollected ||
        normalized == AppConstants.statusPickedUp ||
        normalized == AppConstants.statusDelivered) {
      return _KdsCardStatus.completed;
    }
    if (normalized == AppConstants.statusPrepared ||
        normalized == AppConstants.statusNeedsAssignment ||
        normalized == AppConstants.statusRiderAssigned) {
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
    final firstRunes = parts[0].runes.toList();
    if (firstRunes.isEmpty) return 'Staff';
    final first = String.fromCharCode(firstRunes.first).toUpperCase() +
        String.fromCharCodes(firstRunes.skip(1)).toLowerCase();
    if (parts.length >= 2) {
      final secondRunes = parts[1].runes.toList();
      if (secondRunes.isNotEmpty) {
        return '$first ${String.fromCharCode(secondRunes.first).toUpperCase()}.';
      }
    }
    final cleanRunes = first.runes.toList();
    return cleanRunes.length > 16
        ? '${String.fromCharCodes(cleanRunes.take(14))}…'
        : first;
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
      case 'walk_in':
      case 'walkin':
      case 'walk in':
        return 'Walk-In';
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
