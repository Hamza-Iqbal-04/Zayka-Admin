import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/CancellationDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/PrintingService.dart';
import '../../Widgets/RafeeqDeliveryStatusCard.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/integrations/aggregator_order_integration_service.dart';
import '../../services/integrations/rafeeq_delivery_service.dart';
import '../../services/pos/pos_firestore_mutation_service.dart';
import '../../services/pos/pos_order_lifecycle.dart';
import '../../services/pos/pos_order_query_service.dart';
import '../../services/pos/pos_service.dart';
import '../../services/print/printer_config_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';
import '../core/ConnectionUtils.dart';
import 'DeliveryOrdersPanel.dart';

/// Workflow stages for the Petpooja-style Online Orders (Aggregators) hub.
enum OnlineOrderStage {
  pending,
  preparing,
  ready,
  completed,
  cancelled,
}

extension OnlineOrderStageExt on OnlineOrderStage {
  String get label {
    switch (this) {
      case OnlineOrderStage.pending:
        return 'New';
      case OnlineOrderStage.preparing:
        return 'Preparing';
      case OnlineOrderStage.ready:
        return 'Ready';
      case OnlineOrderStage.completed:
        return 'Completed';
      case OnlineOrderStage.cancelled:
        return 'Cancelled';
    }
  }

  IconData get icon {
    switch (this) {
      case OnlineOrderStage.pending:
        return Icons.notifications_active_rounded;
      case OnlineOrderStage.preparing:
        return Icons.soup_kitchen_rounded;
      case OnlineOrderStage.ready:
        return Icons.inventory_2_rounded;
      case OnlineOrderStage.completed:
        return Icons.task_alt_rounded;
      case OnlineOrderStage.cancelled:
        return Icons.cancel_outlined;
    }
  }

  Color get color {
    switch (this) {
      case OnlineOrderStage.pending:
        return const Color(0xFFC82313);
      case OnlineOrderStage.preparing:
        return const Color(0xFFF59E0B);
      case OnlineOrderStage.ready:
        return const Color(0xFF2563EB);
      case OnlineOrderStage.completed:
        return const Color(0xFF16A34A);
      case OnlineOrderStage.cancelled:
        return const Color(0xFF64748B);
    }
  }
}

/// Pure, testable business logic for filtering, sorting, and SLA tracking
/// on third-party aggregator orders.
class OnlineOrdersBoardLogic {
  OnlineOrdersBoardLogic._();

  static OnlineOrderStage stageForData(Map<String, dynamic> data) {
    final status = AppConstants.normalizeStatus(
      (data['status'] ?? data['orderStatus'] ?? AppConstants.statusPending)
          .toString(),
    ).toLowerCase();

    if (status == AppConstants.statusCancelled ||
        status == AppConstants.statusRefunded ||
        status == 'rejected' ||
        PosOrderLifecycle.isCancelled(data)) {
      return OnlineOrderStage.cancelled;
    }
    if (status == AppConstants.statusDelivered || status == 'completed') {
      return OnlineOrderStage.completed;
    }
    if (status == AppConstants.statusPrepared ||
        status == AppConstants.statusRiderAssigned ||
        status == AppConstants.statusPickedUp ||
        status == AppConstants.statusPickedUpLegacy ||
        status == AppConstants.statusCollected ||
        status == AppConstants.statusServed) {
      return OnlineOrderStage.ready;
    }
    if (status == AppConstants.statusPreparing ||
        status == 'accepted' ||
        status == AppConstants.statusNeedsAssignment) {
      return OnlineOrderStage.preparing;
    }
    return OnlineOrderStage.pending;
  }

  static String externalOrderId(Map<String, dynamic> data) {
    for (final key in const [
      'externalOrderId',
      'platformOrderId',
      'aggregatorOrderId',
      'thirdPartyOrderId',
      'shortOrderId',
    ]) {
      final val = data[key]?.toString().trim() ?? '';
      if (val.isNotEmpty && val.toLowerCase() != 'null') return val;
    }
    return '';
  }

  static int elapsedMinutes(Map<String, dynamic> data, {DateTime? now}) {
    final ms = DeliveryOrdersBoardLogic.orderTimestampMillis(data);
    if (ms <= 0) return 0;
    final refMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final diffMs = refMs - ms;
    return diffMs <= 0 ? 0 : diffMs ~/ 60000;
  }

  static Color slaColor(int minutes, OnlineOrderStage stage) {
    if (stage == OnlineOrderStage.completed ||
        stage == OnlineOrderStage.cancelled) {
      return const Color(0xFF64748B);
    }
    if (minutes >= 20) return const Color(0xFFDC2626);
    if (minutes >= 10) return const Color(0xFFD97706);
    return const Color(0xFF16A34A);
  }

  static String formatElapsed(int minutes) {
    if (minutes < 1) return '<1m';
    if (minutes < 60) return '${minutes}m';
    final hours = minutes ~/ 60;
    final rem = minutes % 60;
    return rem == 0 ? '${hours}h' : '${hours}h ${rem}m';
  }

  static bool isWebsiteSource(String source) {
    final s = source.trim().toLowerCase();
    return s == AppConstants.orderSourceWebsite ||
        s == 'website' ||
        s == 'web' ||
        s == 'web_app';
  }

  static bool isWhatsappSource(String source) {
    return source.trim().toLowerCase() == 'whatsapp';
  }

  static String canonicalPlatformKey(Map<String, dynamic> data) {
    final src = AggregatorService.sourceFromOrder(data).trim().toLowerCase();
    if (isWebsiteSource(src)) return 'website';
    if (isWhatsappSource(src)) return 'whatsapp';
    return src;
  }

  static bool isAggregator(
    Map<String, dynamic> data, {
    required List<AggregatorConfig> configs,
  }) {
    if (AggregatorService.isAggregatorOrderData(data, configs: configs)) {
      return true;
    }
    final src = AggregatorService.sourceFromOrder(data);
    return isWebsiteSource(src) || isWhatsappSource(src);
  }

  static bool matchesFilters(
    Map<String, dynamic> data, {
    required List<AggregatorConfig> configs,
    String? aggregatorSourceKey,
    OnlineOrderStage? stage,
    String searchQuery = '',
    String orderId = '',
  }) {
    if (!isAggregator(data, configs: configs)) return false;

    final source = canonicalPlatformKey(data);
    if (aggregatorSourceKey != null && aggregatorSourceKey.trim().isNotEmpty) {
      final filterKey = aggregatorSourceKey.trim().toLowerCase();
      final matchesKey = filterKey == 'website'
          ? isWebsiteSource(source)
          : source == filterKey;
      if (!matchesKey) return false;
    }

    if (stage != null && stageForData(data) != stage) {
      return false;
    }

    final q = searchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      final haystack = <String>[
        orderId,
        data['orderNumber']?.toString() ?? '',
        data['dailyOrderNumber']?.toString() ?? '',
        externalOrderId(data),
        data['customerName']?.toString() ?? '',
        data['customerPhone']?.toString() ?? '',
        data['phone']?.toString() ?? '',
        source,
      ].join(' ').toLowerCase();
      if (!haystack.contains(q)) return false;
    }

    return true;
  }

  static int compareForStage(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b, {
    required OnlineOrderStage? stage,
  }) {
    // New/pending orders sort oldest-first so urgent expiring tickets stay on top.
    if (stage == OnlineOrderStage.pending) {
      final aMs = DeliveryOrdersBoardLogic.orderTimestampMillis(
        a.data(),
        hasPendingWrites: a.metadata.hasPendingWrites,
      );
      final bMs = DeliveryOrdersBoardLogic.orderTimestampMillis(
        b.data(),
        hasPendingWrites: b.metadata.hasPendingWrites,
      );
      if (aMs != bMs) return aMs.compareTo(bMs);
      return a.id.compareTo(b.id);
    }
    return DeliveryOrdersBoardLogic.compareOrderSnapshots(a, b);
  }
}

class _PlatformMeta {
  final String key;
  final String label;
  final Color color;
  final String? assetPath;
  final IconData? icon;

  const _PlatformMeta({
    required this.key,
    required this.label,
    required this.color,
    this.assetPath,
    this.icon,
  });
}

const List<_PlatformMeta> _builtInPlatforms = [
  _PlatformMeta(
    key: 'talabat',
    label: 'Talabat',
    color: Color(0xFFFF6F00),
    assetPath: 'assets/talabat_logo.png',
  ),
  _PlatformMeta(
    key: 'snoonu',
    label: 'Snoonu',
    color: Color(0xFF00C853),
    assetPath: 'assets/snoonu_logo.png',
  ),
  _PlatformMeta(
    key: 'rafeeq',
    label: 'Qore Delivery',
    color: Color(0xFFE91E63),
    assetPath: 'assets/rafeeq_logo.png',
  ),
  _PlatformMeta(
    key: 'keeta',
    label: 'Keeta',
    color: Color(0xFFF59E0B),
    assetPath: 'assets/keeta_logo.png',
  ),
  _PlatformMeta(
    key: 'website',
    label: 'Website',
    color: Color(0xFF2563EB),
    icon: Icons.language_rounded,
  ),
  _PlatformMeta(
    key: 'whatsapp',
    label: 'WhatsApp',
    color: Color(0xFF16A34A),
    assetPath: 'assets/whatsapp_logo.png',
    icon: Icons.chat_rounded,
  ),
];

/// Dedicated Petpooja-style Online Orders hub for all third-party aggregators.
class OnlineOrdersPanel extends StatefulWidget {
  final VoidCallback onSwitchToPos;

  const OnlineOrdersPanel({
    super.key,
    required this.onSwitchToPos,
  });

  @override
  State<OnlineOrdersPanel> createState() => _OnlineOrdersPanelState();
}

class _OnlineOrdersPanelState extends State<OnlineOrdersPanel> {
  final AggregatorService _aggregatorService = AggregatorService();
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _listScrollController = ScrollController();
  final ScrollController _gridScrollController = ScrollController();
  final Set<String> _failedAssets = {};

  StreamSubscription<List<AggregatorConfig>>? _configSub;
  List<AggregatorConfig> _aggregatorConfigs = const [];
  String? _cachedBranchSignature;
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _cachedOrdersStream;

  String? _selectedSourceKey; // null = ALL aggregators
  OnlineOrderStage? _selectedStage; // null = All stages
  String _searchQuery = '';
  bool _isGridView = false;
  bool _isUpdating = false;
  bool _isRetryingIntegrations = false;
  int _selectedPrepMinutes = 15;

  String? _selectedOrderId;
  DocumentSnapshot<Map<String, dynamic>>? _selectedOrderDoc;
  Timer? _slaTicker;

  @override
  void initState() {
    super.initState();
    _configSub = _aggregatorService.streamConfigs().listen((configs) {
      if (!mounted) return;
      setState(() {
        _aggregatorConfigs = configs;
        if (_selectedSourceKey != null &&
            !_builtInPlatforms.any((p) => p.key == _selectedSourceKey) &&
            !configs.any(
              (c) => c.isActive && c.sourceKey == _selectedSourceKey,
            )) {
          _selectedSourceKey = null;
        }
      });
    }, onError: (error) {
      debugPrint('⚠️ OnlineOrdersPanel aggregator config error: $error');
    });

    // Tick every 30s so live SLA timers stay fresh without rebuilding Firestore streams.
    _slaTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _configSub?.cancel();
    _slaTicker?.cancel();
    _searchController.dispose();
    _listScrollController.dispose();
    _gridScrollController.dispose();
    super.dispose();
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _ordersStream(
    List<String> branchIds,
  ) {
    final clean = PosOrderQueryService.normalizeBranchIds(branchIds);
    if (clean.isEmpty) {
      _cachedBranchSignature = '';
      _cachedOrdersStream = null;
      return Stream.value(const []);
    }
    final sig = clean.join('|');
    if (_cachedOrdersStream == null || _cachedBranchSignature != sig) {
      _cachedBranchSignature = sig;
      _cachedOrdersStream =
          PosOrderQueryService.deliveryBoardOrdersStream(clean);
    }
    return _cachedOrdersStream!;
  }

  List<AggregatorConfig> get _enabledIntegrations => _aggregatorConfigs
      .where((c) => c.orderApiConfig != null && c.orderApiConfig!.enabled)
      .toList();

  List<AggregatorConfig> get _erroredIntegrations => _enabledIntegrations
      .where((c) =>
          c.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusError)
      .toList();

  DateTime? get _latestSyncTime {
    DateTime? latest;
    for (final c in _enabledIntegrations) {
      final polled = c.orderApiConfig?.lastPolledAt;
      if (polled != null && (latest == null || polled.isAfter(latest))) {
        latest = polled;
      }
    }
    return latest;
  }

  String _formatLastSynced(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes == 1) return '1m ago';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  AggregatorConfig? _configForSource(String key) {
    for (final c in _aggregatorConfigs) {
      if (c.sourceKey == key) return c;
    }
    return null;
  }

  Color _dotColor(AggregatorConfig? config) {
    if (config == null ||
        config.orderApiConfig == null ||
        !config.orderApiConfig!.enabled) {
      return Colors.grey;
    }
    final status = config.orderApiConfig!.connectionStatus;
    if (status == AggregatorApiConfig.statusConnected ||
        status == AggregatorApiConfig.statusPolling) {
      return const Color(0xFF16A34A);
    }
    if (status == AggregatorApiConfig.statusError) {
      return const Color(0xFFDC2626);
    }
    return Colors.grey;
  }

  void _scrollToTop() {
    if (_listScrollController.hasClients) _listScrollController.jumpTo(0);
    if (_gridScrollController.hasClients) _gridScrollController.jumpTo(0);
  }

  Future<void> _retryErroredIntegrations(List<AggregatorConfig> errored) async {
    if (_isRetryingIntegrations) return;
    setState(() => _isRetryingIntegrations = true);
    try {
      for (final config in errored) {
        await AggregatorOrderIntegrationService().forceSync(config.id);
      }
      if (!mounted) return;
      /* snackbar suppressed in POS */
    } catch (e) {
      if (!mounted) return;
      /* snackbar suppressed in POS */
    } finally {
      if (mounted) setState(() => _isRetryingIntegrations = false);
    }
  }

  Future<bool> _transitionOnlineOrder(
    DocumentSnapshot<Map<String, dynamic>> doc,
    String targetStatus, {
    String? reason,
    int? estimatedPrepMinutes,
  }) async {
    if (_isUpdating) return false;
    final userScope = context.read<UserScopeService>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    final data = doc.data() ?? const <String, dynamic>{};

    setState(() => _isUpdating = true);
    try {
      Map<String, dynamic> freshData = data;
      final isKnownOffline = data['offlineSyncStatus'] == 'pending_upload' ||
          (data['offlineCreated'] == true &&
              data['offlineSyncStatus'] != 'synced');
      final online = isKnownOffline
          ? false
          : await ConnectionUtils.hasInternetConnection();
      var fetchTimedOut = false;

      if (online) {
        try {
          final snap = await doc.reference
              .get()
              .timeout(const Duration(seconds: 3));
          if (!snap.exists) {
            throw Exception('Order was removed by another device.');
          }
          freshData = snap.data() ?? data;
        } catch (err) {
          if (err.toString().toLowerCase().contains('removed')) rethrow;
          fetchTimedOut = true;
          ConnectionUtils.markOfflineHint();
          try {
            final cacheSnap = await doc.reference
                .get(const GetOptions(source: Source.cache))
                .timeout(const Duration(seconds: 2));
            if (cacheSnap.exists && cacheSnap.data() != null) {
              freshData = cacheSnap.data()!;
            }
          } catch (_) {}
        }
      }

      final charge = AggregatorService.calculateOrderCharge(
        freshData,
        configs: _aggregatorConfigs,
      );
      final extraUpdates = <String, dynamic>{
        if (estimatedPrepMinutes != null &&
            targetStatus == AppConstants.statusPreparing)
          'estimatedPrepMinutes': estimatedPrepMinutes,
        if (targetStatus == AppConstants.statusPreparing)
          'acceptedAt': FieldValue.serverTimestamp(),
        if (freshData['staleOrder'] == true)
          'staleResolvedAt': FieldValue.serverTimestamp(),
        if (AppConstants.isTerminalStatus(targetStatus)) 'staleOrder': false,
        if (charge.isThirdPartyRiderFlow) ...{
          'riderId': FieldValue.delete(),
          'autoAssignStarted': FieldValue.delete(),
          'assignmentNotes': 'Aggregator rider order - handled by third party',
          if (targetStatus == AppConstants.statusPickedUp) ...{
            'pickedUpAt': FieldValue.serverTimestamp(),
            'aggregatorHandoffStatus': 'handed_to_aggregator',
            'aggregatorHandedAt': FieldValue.serverTimestamp(),
          } else if (targetStatus == AppConstants.statusDelivered) ...{
            'aggregatorDeliveredAt': FieldValue.serverTimestamp(),
          },
        },
      };

      final result = await PosFirestoreMutationService.instance.transitionOrder(
        orderId: doc.id,
        action: targetStatus,
        operationId:
            'online_${doc.id}_${DateTime.now().microsecondsSinceEpoch}',
        actor: PosService.actorFromScope(userScope),
        reason: reason,
        extraUpdates: extraUpdates.isEmpty ? null : extraUpdates,
        releaseAssignedRiderOnCompletion: true,
        cachedOrderData: freshData,
        preferOffline: isKnownOffline || !online || fetchTimedOut,
      );

      final isOfflineQueued = result['offlineQueued'] == true;
      if (targetStatus == AppConstants.statusPreparing &&
          PrinterConfigService.instance.autoPrintKotOnAccept &&
          mounted) {
        unawaited(PrintingService.printKOT(context, doc));
      }

      if (mounted) {
        final label = targetStatus == AppConstants.statusPreparing
            ? 'Accepted (+${estimatedPrepMinutes ?? _selectedPrepMinutes}m)'
            : targetStatus == AppConstants.statusCancelled
                ? 'Order rejected'
                : AppConstants.getStatusDisplayText(targetStatus);
        /* snackbar suppressed in POS */
      }
      return true;
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception(PosService.displayError(e)));
      }
      return false;
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  Future<void> _rejectOrder(DocumentSnapshot<Map<String, dynamic>> doc) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const CancellationReasonDialog(
        title: 'Reject Online Order?',
        confirmText: 'Reject Order',
        reasons: CancellationReasons.aggregatorRejectReasons,
      ),
    );
    if (reason == null || reason.trim().isEmpty || !mounted) return;
    await _transitionOnlineOrder(
      doc,
      AppConstants.statusCancelled,
      reason: reason.trim(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final userScope = Provider.of<UserScopeService>(context);
    final branchFilter = Provider.of<BranchFilterService>(context);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

    if (branchIds.isEmpty) {
      return Container(
        color: colors.surface,
        child: Center(
          child: Text(
            'Select a branch to manage online orders.',
            style: TextStyle(color: colors.textMuted, fontSize: 15),
          ),
        ),
      );
    }

    return Container(
      color: colors.surface,
      child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
        stream: _ordersStream(branchIds),
        builder: (context, snapshot) {
          final rawDocs = snapshot.data ?? const [];
          final allAggregatorDocs = rawDocs
              .where((doc) => OnlineOrdersBoardLogic.isAggregator(
                    doc.data(),
                    configs: _aggregatorConfigs,
                  ))
              .toList(growable: false);

          // Counts by platform (across active stages: pending/preparing/ready)
          final platformActiveCounts = <String, int>{};
          var totalActiveAll = 0;
          for (final doc in allAggregatorDocs) {
            final stage = OnlineOrdersBoardLogic.stageForData(doc.data());
            if (stage == OnlineOrderStage.completed ||
                stage == OnlineOrderStage.cancelled) {
              continue;
            }
            totalActiveAll++;
            final src = OnlineOrdersBoardLogic.canonicalPlatformKey(doc.data());
            platformActiveCounts[src] = (platformActiveCounts[src] ?? 0) + 1;
          }

          // Docs scoped to currently selected platform (for KPI stage counts + sales)
          final platformDocs = allAggregatorDocs
              .where((doc) => OnlineOrdersBoardLogic.matchesFilters(
                    doc.data(),
                    configs: _aggregatorConfigs,
                    aggregatorSourceKey: _selectedSourceKey,
                  ))
              .toList(growable: false);

          final stageCounts = <OnlineOrderStage, int>{
            for (final s in OnlineOrderStage.values) s: 0,
          };
          var onlineSalesTotal = 0.0;
          for (final doc in platformDocs) {
            final data = doc.data();
            final stage = OnlineOrdersBoardLogic.stageForData(data);
            stageCounts[stage] = (stageCounts[stage] ?? 0) + 1;
            if (stage != OnlineOrderStage.cancelled) {
              onlineSalesTotal +=
                  PosOrderLifecycle.totalAmountFromData(data);
            }
          }

          // Final visible orders for selected platform + stage + search
          final visibleOrders = platformDocs
              .where((doc) => OnlineOrdersBoardLogic.matchesFilters(
                    doc.data(),
                    configs: _aggregatorConfigs,
                    aggregatorSourceKey: _selectedSourceKey,
                    stage: _selectedStage,
                    searchQuery: _searchQuery,
                    orderId: doc.id,
                  ))
              .toList(growable: true)
            ..sort((a, b) => OnlineOrdersBoardLogic.compareForStage(
                  a,
                  b,
                  stage: _selectedStage,
                ));

          if (_selectedOrderId != null) {
            final match = visibleOrders
                .where((d) => d.id == _selectedOrderId)
                .firstOrNull;
            if (match == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _selectedOrderId != null) {
                  setState(() {
                    _selectedOrderId = null;
                    _selectedOrderDoc = null;
                  });
                }
              });
            } else {
              _selectedOrderDoc = match;
            }
          }

          final errored = _erroredIntegrations;

          return Column(
            children: [
              // ── Top Control Bar: Platforms + Search + Layout ──────
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                decoration: BoxDecoration(
                  color: colors.surface,
                  border: Border(bottom: BorderSide(color: colors.border)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildPlatformBar(
                      colors: colors,
                      totalActiveAll: totalActiveAll,
                      platformActiveCounts: platformActiveCounts,
                      onlineSalesTotal: onlineSalesTotal,
                    ),
                    const SizedBox(height: 8),
                    _buildStageRail(
                      colors: colors,
                      stageCounts: stageCounts,
                    ),
                  ],
                ),
              ),
              if (errored.isNotEmpty) _buildIntegrationErrorBanner(colors, errored),
              // ── Master-Detail Body ────────────────────────────────
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final layout = DeliveryOrdersLayoutSpec.resolveForWidth(
                      constraints.maxWidth,
                      hasSelection: _selectedOrderId != null,
                    );

                    final listPane = _buildListPane(
                      colors: colors,
                      snapshot: snapshot,
                      orders: visibleOrders,
                    );

                    if (layout.isPhoneOverlay) {
                      return _buildDetailPane(colors, isOverlay: true);
                    }

                    return Row(
                      children: [
                        Expanded(child: listPane),
                        if (layout.showSidebar) ...[
                          VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: colors.border,
                          ),
                          SizedBox(
                            width: layout.sidebarWidth,
                            child: _buildDetailPane(colors, isOverlay: false),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPlatformBar({
    required AppThemeColors colors,
    required int totalActiveAll,
    required Map<String, int> platformActiveCounts,
    required double onlineSalesTotal,
  }) {
    final customConfigs = _aggregatorConfigs
        .where((c) =>
            c.isActive &&
            !AggregatorService.defaultAggregatorNames.containsKey(c.sourceKey))
        .toList();
    final syncTime = _latestSyncTime;
    final hasError = _erroredIntegrations.isNotEmpty;

    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Container(
              key: const ValueKey('online-orders-platform-toggle'),
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.border.withValues(alpha: 0.7)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildPlatformToggleBtn(
                    colors: colors,
                    sourceKey: null,
                    label: 'All Online',
                    color: colors.primary,
                    count: totalActiveAll,
                    icon: Icons.hub_rounded,
                  ),
                  for (final p in _builtInPlatforms) ...[
                    const SizedBox(width: 4),
                    _buildPlatformToggleBtn(
                      colors: colors,
                      sourceKey: p.key,
                      label: p.label,
                      color: p.color,
                      count: platformActiveCounts[p.key] ?? 0,
                      assetPath: p.assetPath,
                      icon: p.icon,
                      statusDotColor:
                          _configForSource(p.key)?.orderApiConfig?.enabled ==
                                  true
                              ? _dotColor(_configForSource(p.key))
                              : null,
                    ),
                  ],
                  for (final c in customConfigs) ...[
                    const SizedBox(width: 4),
                    _buildPlatformToggleBtn(
                      colors: colors,
                      sourceKey: c.sourceKey,
                      label: c.name,
                      color: const Color(0xFF0F9D58),
                      count: platformActiveCounts[c.sourceKey] ?? 0,
                      icon: Icons.storefront_rounded,
                      statusDotColor: c.orderApiConfig?.enabled == true
                          ? _dotColor(c)
                          : null,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        // Sales pill + sync status
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hasError ? Icons.sync_problem_rounded : Icons.sync_rounded,
                size: 14,
                color: hasError ? colors.danger : const Color(0xFF16A34A),
              ),
              if (syncTime != null) ...[
                const SizedBox(width: 4),
                Text(
                  _formatLastSynced(syncTime),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: colors.textMuted,
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Container(width: 1, height: 14, color: colors.border),
              const SizedBox(width: 8),
              Text(
                CurrencyFormatter.format(onlineSalesTotal),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: colors.primary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        // Compact search bar
        SizedBox(
          width: 180,
          height: 38,
          child: TextField(
            controller: _searchController,
            onChanged: (v) => setState(() => _searchQuery = v),
            style: const TextStyle(fontSize: 12.5),
            decoration: InputDecoration(
              hintText: 'Order #, phone...',
              hintStyle: TextStyle(fontSize: 12, color: colors.textMuted),
              prefixIcon: Icon(Icons.search_rounded,
                  size: 16, color: colors.primary),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, size: 15),
                      padding: EdgeInsets.zero,
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: colors.surfaceSubtle,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.border),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        // List / Grid toggle
        Container(
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _layoutBtn(
                colors: colors,
                icon: Icons.list_rounded,
                selected: !_isGridView,
                onTap: () => setState(() => _isGridView = false),
              ),
              _layoutBtn(
                colors: colors,
                icon: Icons.grid_view_rounded,
                selected: _isGridView,
                onTap: () => setState(() => _isGridView = true),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPlatformToggleBtn({
    required AppThemeColors colors,
    required String? sourceKey,
    required String label,
    required Color color,
    required int count,
    IconData? icon,
    String? assetPath,
    Color? statusDotColor,
  }) {
    final isSelected = _selectedSourceKey == sourceKey;
    final hasAsset = assetPath != null && !_failedAssets.contains(assetPath);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      decoration: BoxDecoration(
        color: isSelected ? color : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('online-orders-platform-${sourceKey ?? 'all'}'),
          onTap: () {
            setState(() {
              _selectedSourceKey = sourceKey;
              _selectedOrderId = null;
              _selectedOrderDoc = null;
            });
            _scrollToTop();
          },
          borderRadius: BorderRadius.circular(9),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasAsset)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.asset(
                      assetPath,
                      width: 18,
                      height: 18,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && !_failedAssets.contains(assetPath)) {
                            setState(() => _failedAssets.add(assetPath));
                          }
                        });
                        return Icon(icon ?? Icons.hub_rounded,
                            size: 14,
                            color: isSelected ? Colors.white : color);
                      },
                    ),
                  )
                else
                  Icon(
                    icon ?? Icons.hub_rounded,
                    size: 15,
                    color: isSelected ? Colors.white : colors.textSecondary,
                  ),
                const SizedBox(width: 6),
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                    color: isSelected ? Colors.white : colors.textSecondary,
                  ),
                ),
                const SizedBox(width: 5),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? Colors.white.withValues(alpha: 0.24)
                        : colors.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isSelected ? Colors.transparent : colors.border,
                    ),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: isSelected ? Colors.white : colors.textSecondary,
                    ),
                  ),
                ),
                if (statusDotColor != null) ...[
                  const SizedBox(width: 5),
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: isSelected ? Colors.white : statusDotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStageRail({
    required AppThemeColors colors,
    required Map<OnlineOrderStage, int> stageCounts,
  }) {
    final totalAll = stageCounts.values.fold<int>(0, (acc, v) => acc + v);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _buildStagePill(
            colors: colors,
            stage: null,
            count: totalAll,
          ),
          for (final stage in OnlineOrderStage.values) ...[
            const SizedBox(width: 8),
            _buildStagePill(
              colors: colors,
              stage: stage,
              count: stageCounts[stage] ?? 0,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStagePill({
    required AppThemeColors colors,
    required OnlineOrderStage? stage,
    required int count,
  }) {
    final isSelected = _selectedStage == stage;
    final hasUrgentNew = stage == OnlineOrderStage.pending && count > 0;
    final activeColor = stage?.color ?? colors.primary;
    final label = stage?.label ?? 'All';
    final icon = stage?.icon ?? Icons.all_inbox_rounded;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('online-orders-stage-${stage?.name ?? 'all'}'),
        onTap: () {
          setState(() {
            _selectedStage = stage;
            _selectedOrderId = null;
            _selectedOrderDoc = null;
          });
          _scrollToTop();
        },
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: isSelected
                ? activeColor.withValues(alpha: 0.14)
                : (hasUrgentNew
                    ? const Color(0xFFC82313).withValues(alpha: 0.08)
                    : colors.surfaceSubtle),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected
                  ? activeColor
                  : (hasUrgentNew
                      ? const Color(0xFFC82313).withValues(alpha: 0.45)
                      : colors.border),
              width: isSelected ? 1.8 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: isSelected
                    ? activeColor
                    : (hasUrgentNew
                        ? const Color(0xFFC82313)
                        : colors.textMuted),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: isSelected || hasUrgentNew
                      ? FontWeight.w800
                      : FontWeight.w600,
                  color: isSelected
                      ? activeColor
                      : (hasUrgentNew
                          ? const Color(0xFFC82313)
                          : colors.textSecondary),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: isSelected
                      ? activeColor
                      : (hasUrgentNew
                          ? const Color(0xFFC82313)
                          : colors.surface),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: (isSelected || hasUrgentNew)
                        ? Colors.transparent
                        : colors.border,
                  ),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: (isSelected || hasUrgentNew)
                        ? Colors.white
                        : colors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _layoutBtn({
    required AppThemeColors colors,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? colors.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(
          icon,
          size: 18,
          color: selected ? colors.primary : colors.textMuted,
        ),
      ),
    );
  }

  Widget _buildIntegrationErrorBanner(
    AppThemeColors colors,
    List<AggregatorConfig> errored,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: colors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.danger.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: colors.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Integration sync issue: ${errored.map((e) => e.name).join(', ')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.danger,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: _isRetryingIntegrations
                ? null
                : () => _retryErroredIntegrations(errored),
            icon: const Icon(Icons.refresh_rounded, size: 15),
            label: const Text('Retry'),
            style: TextButton.styleFrom(
              foregroundColor: colors.danger,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildListPane({
    required AppThemeColors colors,
    required AsyncSnapshot<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
        snapshot,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> orders,
  }) {
    if (snapshot.connectionState == ConnectionState.waiting &&
        !snapshot.hasData) {
      return Center(
        child: CircularProgressIndicator(color: colors.primary),
      );
    }

    if (snapshot.hasError) {
      LargeScreenErrorState.logTechnical(
        'OnlineOrdersPanel.ordersStream',
        snapshot.error,
      );
      return Center(
        child: Text(
          'Could not load online orders. Refresh or check connection.',
          style: TextStyle(color: colors.textMuted, fontSize: 14),
        ),
      );
    }

    if (orders.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _selectedStage?.icon ?? Icons.all_inbox_rounded,
              size: 46,
              color: colors.textMuted.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 10),
            Text(
              _searchQuery.isNotEmpty
                  ? 'No online orders match "$_searchQuery"'
                  : (_selectedStage == null
                      ? 'No online orders'
                      : 'No ${_selectedStage!.label.toLowerCase()} online orders'),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: colors.textMuted,
              ),
            ),
          ],
        ),
      );
    }

    if (_isGridView) {
      return LayoutBuilder(
        builder: (context, gridConstraints) {
          final w = gridConstraints.maxWidth;
          final cols = w < 420 ? 1 : (w < 740 ? 2 : 3);
          const extent = 186.0;
          return Scrollbar(
            controller: _gridScrollController,
            thumbVisibility: true,
            child: GridView.builder(
              controller: _gridScrollController,
              padding: const EdgeInsets.all(12),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                mainAxisExtent: extent,
              ),
              itemCount: orders.length,
              itemBuilder: (_, idx) => _buildOrderCard(
                colors: colors,
                doc: orders[idx],
                compactGrid: true,
              ),
            ),
          );
        },
      );
    }

    return Scrollbar(
      controller: _listScrollController,
      thumbVisibility: true,
      child: ListView.builder(
        controller: _listScrollController,
        padding: const EdgeInsets.all(12),
        itemCount: orders.length,
        itemBuilder: (_, idx) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _buildOrderCard(
            colors: colors,
            doc: orders[idx],
            compactGrid: false,
          ),
        ),
      ),
    );
  }

  Widget _buildOrderCard({
    required AppThemeColors colors,
    required QueryDocumentSnapshot<Map<String, dynamic>> doc,
    required bool compactGrid,
  }) {
    final data = doc.data();
    final isSelected = _selectedOrderId == doc.id;
    final stage = OnlineOrdersBoardLogic.stageForData(data);
    final elapsed = OnlineOrdersBoardLogic.elapsedMinutes(data);
    final slaColor = OnlineOrdersBoardLogic.slaColor(elapsed, stage);
    final source = OnlineOrdersBoardLogic.canonicalPlatformKey(data);
    final displaySource = source == 'website'
        ? 'Website'
        : (source == 'whatsapp'
            ? 'WhatsApp'
            : AggregatorService.displayNameForSource(
                source,
                configs: _aggregatorConfigs,
              ));
    final extId = OnlineOrdersBoardLogic.externalOrderId(data);
    final orderNum = OrderNumberHelper.formatShortFromOrder(
      data,
      orderId: doc.id,
    );
    final total = PosOrderLifecycle.totalAmountFromData(data);
    final customerName = data['customerName']?.toString().trim().isNotEmpty == true
        ? data['customerName'].toString().trim()
        : 'Online Customer';
    final items = (data['items'] as List?) ?? const [];
    final paymentTag = DeliveryOrdersBoardLogic.resolvePaymentTag(data);
    final isOfflinePending = data['offlineSyncStatus'] == 'pending_upload' ||
        data['offlineUpdated'] == true ||
        (data['offlineCreated'] == true &&
            data['offlineSyncStatus'] != 'synced');

    Color platformColor = colors.primary;
    for (final p in _builtInPlatforms) {
      if (p.key == source) platformColor = p.color;
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => setState(() {
          _selectedOrderId = doc.id;
          _selectedOrderDoc = doc;
        }),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: EdgeInsets.all(compactGrid ? 10 : 12),
          decoration: BoxDecoration(
            color: isSelected
                ? colors.primary.withValues(alpha: 0.1)
                : colors.surfaceRaised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? colors.primary
                  : (stage == OnlineOrderStage.pending && elapsed >= 10
                      ? slaColor.withValues(alpha: 0.65)
                      : colors.border),
              width: isSelected ? 1.8 : 1.0,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header row: #order + Platform chip + SLA
              Row(
                children: [
                  Flexible(
                    child: Text(
                      '#$orderNum',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: compactGrid ? 13.5 : 15,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: platformColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      displaySource.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: platformColor,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: slaColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      OnlineOrdersBoardLogic.formatElapsed(elapsed),
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: slaColor,
                      ),
                    ),
                  ),
                ],
              ),
              if (extId.isNotEmpty && extId != orderNum) ...[
                const SizedBox(height: 2),
                Text(
                  'Ref: $extId',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$customerName · ${items.length} item${items.length == 1 ? '' : 's'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: paymentTag.color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      paymentTag.label,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: paymentTag.color,
                      ),
                    ),
                  ),
                  if (isOfflinePending)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        'PENDING SYNC',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          color: Colors.amber.shade800,
                        ),
                      ),
                    ),
                ],
              ),
              if (compactGrid) const Spacer() else const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    CurrencyFormatter.format(total),
                    style: TextStyle(
                      fontSize: compactGrid ? 14 : 15,
                      fontWeight: FontWeight.w800,
                      color: colors.primary,
                    ),
                  ),
                  if (stage == OnlineOrderStage.pending)
                    ElevatedButton(
                      onPressed: _isUpdating
                          ? null
                          : () => _transitionOnlineOrder(
                                doc,
                                AppConstants.statusPreparing,
                                estimatedPrepMinutes: _selectedPrepMinutes,
                              ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: const Text(
                        'ACCEPT',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: stage.color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        stage.label.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: stage.color,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailPane(AppThemeColors colors, {required bool isOverlay}) {
    final doc = _selectedOrderDoc;
    if (doc == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.touch_app_outlined,
                  size: 48, color: colors.textMuted.withValues(alpha: 0.4)),
              const SizedBox(height: 12),
              Text(
                'Select an online order to review & act',
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textMuted, fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    final data = doc.data() ?? const <String, dynamic>{};
    final stage = OnlineOrdersBoardLogic.stageForData(data);
    final elapsed = OnlineOrdersBoardLogic.elapsedMinutes(data);
    final slaColor = OnlineOrdersBoardLogic.slaColor(elapsed, stage);
    final source = OnlineOrdersBoardLogic.canonicalPlatformKey(data);
    final sourceName = source == 'website'
        ? 'Website'
        : (source == 'whatsapp'
            ? 'WhatsApp'
            : AggregatorService.displayNameForSource(
                source,
                configs: _aggregatorConfigs,
              ));
    final orderNum = OrderNumberHelper.formatShortFromOrder(
      data,
      orderId: doc.id,
    );
    final extId = OnlineOrdersBoardLogic.externalOrderId(data);
    final customerName = data['customerName']?.toString().trim() ?? 'Online Customer';
    final customerPhone = data['customerPhone']?.toString().trim() ?? '';
    final notes = (data['notes'] ?? data['specialInstructions'] ?? '').toString().trim();
    final items = (data['items'] as List?) ?? const [];
    final total = PosOrderLifecycle.totalAmountFromData(data);
    final charge = AggregatorService.calculateOrderCharge(
      data,
      configs: _aggregatorConfigs,
    );
    final isRafeeq = RafeeqDeliveryService.isRafeeqOrder(
      data,
      configs: _aggregatorConfigs,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Detail Header
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            border: Border(bottom: BorderSide(color: colors.border)),
          ),
          child: Row(
            children: [
              if (isOverlay)
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () => setState(() {
                    _selectedOrderId = null;
                    _selectedOrderDoc = null;
                  }),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '#$orderNum',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: stage.color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            stage.label.toUpperCase(),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: stage.color,
                            ),
                          ),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: slaColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'SLA ${OnlineOrdersBoardLogic.formatElapsed(elapsed)}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: slaColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          sourceName,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: colors.textSecondary,
                          ),
                        ),
                        if (extId.isNotEmpty) ...[
                          Text(' · Ref $extId',
                              style: TextStyle(
                                  fontSize: 12, color: colors.textMuted)),
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: () {
                              Clipboard.setData(ClipboardData(text: extId));
                              /* snackbar suppressed in POS */
                            },
                            child: Icon(Icons.copy_rounded,
                                size: 13, color: colors.textMuted),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Scrollable Body
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              // Customer
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.surfaceSubtle,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      customerName,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                        color: colors.textPrimary,
                      ),
                    ),
                    if (customerPhone.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        customerPhone,
                        style: TextStyle(
                            fontSize: 12.5, color: colors.textSecondary),
                      ),
                    ],
                    if (notes.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Note: $notes',
                        style: TextStyle(
                          fontSize: 12,
                          fontStyle: FontStyle.italic,
                          color: colors.warning,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (isRafeeq) ...[
                const SizedBox(height: 10),
                RafeeqDeliveryStatusCard(
                  orderId: doc.id,
                  orderData: data,
                  aggregatorConfigs: _aggregatorConfigs,
                  compact: false,
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Items (${items.length})',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 6),
              for (final raw in items)
                if (raw is Map) _buildItemLine(colors, raw),
              const Divider(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Order Total',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: colors.textPrimary,
                    ),
                  ),
                  Text(
                    CurrencyFormatter.format(total),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: colors.primary,
                    ),
                  ),
                ],
              ),
              if (charge.totalAggregatorDeduction > 0) ...[
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Platform Deductions (${charge.commissionPercent.toStringAsFixed(1)}%)',
                      style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                    ),
                    Text(
                      '-${CurrencyFormatter.format(charge.totalAggregatorDeduction)}',
                      style: TextStyle(fontSize: 11.5, color: colors.danger),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Net Receivable',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: colors.textSecondary,
                      ),
                    ),
                    Text(
                      CurrencyFormatter.format(charge.netReceivableFromAggregator),
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF16A34A),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        // Bottom Action Rail
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            border: Border(top: BorderSide(color: colors.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (stage == OnlineOrderStage.pending) ...[
                Row(
                  children: [
                    Text(
                      'Prep time:',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: colors.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    for (final mins in const [10, 15, 20, 30]) ...[
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text('${mins}m'),
                          selected: _selectedPrepMinutes == mins,
                          onSelected: (_) =>
                              setState(() => _selectedPrepMinutes = mins),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _isUpdating ? null : () => _rejectOrder(doc),
                        icon: const Icon(Icons.close_rounded, size: 18),
                        label: const Text('REJECT'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFDC2626),
                          side: const BorderSide(color: Color(0xFFDC2626)),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        onPressed: _isUpdating
                            ? null
                            : () => _transitionOnlineOrder(
                                  doc,
                                  AppConstants.statusPreparing,
                                  estimatedPrepMinutes: _selectedPrepMinutes,
                                ),
                        icon: const Icon(Icons.check_circle_rounded, size: 18),
                        label: Text('ACCEPT (+${_selectedPrepMinutes}M)'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF16A34A),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ] else if (stage == OnlineOrderStage.preparing) ...[
                ElevatedButton.icon(
                  onPressed: _isUpdating
                      ? null
                      : () => _transitionOnlineOrder(
                            doc,
                            AppConstants.statusPrepared,
                          ),
                  icon: const Icon(Icons.inventory_2_rounded, size: 18),
                  label: const Text('MARK AS READY'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                ),
              ] else if (stage == OnlineOrderStage.ready) ...[
                Builder(builder: (_) {
                  final rawOrderStatus = AppConstants.normalizeStatus(
                    (data['status'] ?? data['orderStatus'] ?? '').toString(),
                  ).toLowerCase();
                  final rawOrderType = AppConstants.normalizeOrderType(
                    (data['Order_type'] ?? data['orderType'] ?? '').toString(),
                  );
                  final isPickup = rawOrderType == AppConstants.orderTypePickup ||
                      rawOrderType == AppConstants.orderTypeTakeaway;
                  final needsAggregatorHandoff = !isPickup &&
                      charge.isThirdPartyRiderFlow &&
                      (rawOrderStatus == AppConstants.statusPrepared ||
                          rawOrderStatus == AppConstants.statusRiderAssigned);
                  if (isPickup) {
                    return ElevatedButton.icon(
                      onPressed: _isUpdating
                          ? null
                          : () => _transitionOnlineOrder(
                                doc,
                                AppConstants.statusCollected,
                              ),
                      icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                      label: const Text('HAND TO CUSTOMER'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                    );
                  }
                  if (needsAggregatorHandoff) {
                    return ElevatedButton.icon(
                      onPressed: _isUpdating
                          ? null
                          : () => _transitionOnlineOrder(
                                doc,
                                AppConstants.statusPickedUp,
                              ),
                      icon: const Icon(Icons.handshake_outlined, size: 18),
                      label: const Text('HAND TO AGGREGATOR RIDER'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1565C0),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                    );
                  }
                  return ElevatedButton.icon(
                    onPressed: _isUpdating
                        ? null
                        : () => _transitionOnlineOrder(
                              doc,
                              AppConstants.statusDelivered,
                            ),
                    icon: const Icon(Icons.done_all_rounded, size: 18),
                    label: const Text('MARK DELIVERED'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF16A34A),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                  );
                }),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => PrintingService.printKOT(
                        context,
                        doc,
                        forceReprint: true,
                      ),
                      icon: const Icon(Icons.print_outlined, size: 16),
                      label: const Text('Print KOT'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => PrintingService.printReceipt(
                        context,
                        doc,
                        forceReprint: true,
                      ),
                      icon: const Icon(Icons.receipt_long_outlined, size: 16),
                      label: const Text('Receipt'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildItemLine(AppThemeColors colors, Map raw) {
    final name = (raw['name'] ?? raw['title'] ?? 'Item').toString();
    final qty = (raw['quantity'] ?? raw['qty'] ?? 1);
    final price = ((raw['price'] ?? raw['unitPrice'] ?? 0) as num).toDouble();
    final qtyNum = qty is num ? qty.toDouble() : (double.tryParse('$qty') ?? 1.0);
    final note = (raw['notes'] ?? raw['specialInstructions'] ?? '').toString().trim();

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${qty}×',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: colors.primary,
              fontSize: 13,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: colors.textPrimary,
                  ),
                ),
                if (note.isNotEmpty)
                  Text(
                    note,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.warning,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
              ],
            ),
          ),
          Text(
            CurrencyFormatter.format(price * qtyNum),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
