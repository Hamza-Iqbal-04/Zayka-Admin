// lib/Screens/pos/PosScreen.dart
// Main POS Screen — Odoo-style split-pane with category sidebar + product grid + cart
// Includes POS ↔ Delivery toggle in the header bar

import 'dart:async';
import 'dart:collection';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/app_scroll_behavior.dart';
import '../../main.dart';
import '../../constants.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/Authorization.dart';
import '../../providers/kiosk_mode_provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/mobile/qore_mobile_branch_selector.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/pos_models.dart';
import '../../services/pos/pos_order_lifecycle.dart';
import '../../services/pos/pos_order_settings_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/critical_modal_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/inventory/menu_item_stock_assessment_service.dart';
import '../../services/print/printer_config_service.dart';
import '../../Widgets/PrintingService.dart';
import '../core/ConnectionUtils.dart';
import 'PosProductTile.dart';
import 'PosCartPanel.dart';
import 'components/cash_drawer_close_guard.dart';
import '../settings/PrinterSettingsDialog.dart';
import 'pos_payment_dialog.dart';
import 'pos_register_dialog.dart';
import 'components/pos_cash_management_dialog.dart';
import 'DeliveryOrdersPanel.dart';
import 'OnlineOrdersPanel.dart';
import 'DineInFloorPlanPanel.dart';
import 'components/VariantSelectionDialog.dart';
import 'components/BulkOrderDialog.dart';
import 'TableReservationPanel.dart';
import 'BulkOrderPanel.dart';
import 'components/offline_vault_recovery_dialog.dart';
import 'force_clear_pin_dialog.dart';
import '../../services/pos/offline_pos_storage_queue.dart';
import '../../services/pos/pos_firestore_mutation_service.dart';
import '../../services/pos/pos_register_service.dart';
import '../../utils/responsive_helper.dart';

enum PosViewMode {
  pos,
  delivery,
  dineIn,
  reservation,
  bulkOrder,
  onlineOrders,
}

class _PosItemAvailability {
  final bool canSell;
  final bool hasLowStockWarning;
  final String label;
  final String popupTitle;
  final String popupMessage;
  final String? tooltipReason;

  const _PosItemAvailability({
    required this.canSell,
    required this.hasLowStockWarning,
    required this.label,
    required this.popupTitle,
    required this.popupMessage,
    this.tooltipReason,
  });
}

class PosScreen extends StatefulWidget {
  const PosScreen({super.key});

  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  final MenuItemStockAssessmentService _stockAssessmentService =
      MenuItemStockAssessmentService();
  String? _selectedCategoryId; // null = All
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _categoryScrollController = ScrollController();
  final ScrollController _productScrollController = ScrollController();
  final ScrollController _posHeaderScrollController = ScrollController();
  bool _isSubmittingOrder = false;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
      _kitchenCancellationSubscription;
  final Queue<_KitchenCancellationAlert> _kitchenCancellationQueue =
      Queue<_KitchenCancellationAlert>();
  final Set<String> _shownKitchenCancellationAlertIds = <String>{};
  final Set<String> _acknowledgedKitchenCancellationOrderIds = <String>{};
  String? _kitchenCancellationBranchId;

  // ── Live Ingredient Stock Availability Stream ──
  StreamSubscription<Set<String>>? _liveOutOfStockSubscription;
  String? _stockWatcherBranchId;
  Set<String> _liveOutOfStockItemIds = <String>{};

  bool _isKitchenCancellationDialogOpen = false;
  // R4 FIX: Per-product tap locks instead of a single global lock
  final Set<String> _tappingProductIds = {};
  // EC-POS-5 FIX: Session cache of acknowledged unlinked-recipe warnings
  final Set<String> _warnedUnlinkedItemIds = {};
  bool _isRegisterDialogOpen =
      false; // Guard to prevent duplicate register dialogs (open OR close)
  bool _isPaymentDialogOpen =
      false; // Guard to prevent double-triggering payment dialog
  bool _optedOutRegisterOpen = false; // User cancelled register opening
  bool _isOfflineVaultDialogOpen = false;
  bool _hasCheckedOfflineVaultOnBoot = false;
  DateTime? _lastOfflineVaultDismissedAt;
  ConnectivityService? _connectivityService;
  Timer? _searchDebounce;

  // ── POS ↔ Delivery ↔ Dine In Toggle ──
  PosViewMode _viewMode = PosViewMode.pos;

  // ── Register Session ──
  final PosRegisterService _registerService = PosRegisterService();
  PosRegisterSession? _currentRegisterSession;

  /// True until the first register stream event fires — prevents the POS
  /// from briefly flashing before we know whether the register is open.
  bool _isRegisterLoading = true;
  String? _registerErrorMessage;
  StreamSubscription<PosRegisterSession?>? _registerSubscription;
  String? _activePosRegisterBranchId; // branch the subscription is tied to

  // ── Stream Caching ──
  Stream<QuerySnapshot<Map<String, dynamic>>>? _categoryStream;
  List<String> _lastCategoryBranchIds = [];
  String _currentCategoryBranchSignature = '';
  final Map<String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _categoryCacheByBranchSignature = {};
  final Set<String> _confirmedEmptyCategorySignatures = <String>{};
  Timer? _categoryEmptyConfirmTimer;
  String? _pendingEmptyCategorySignature;
  String? _latestEmptyCategorySignature;

  Stream<QuerySnapshot>? _productStream;
  String? _lastProductBranchId;
  String? _lastCategoryId;
  String? _lastMissingCategoryNoticeId;

  @override
  void dispose() {
    PosOrderSettingsService.instance.removeListener(_onPosOrderSettingsChanged);
    _liveOutOfStockSubscription?.cancel();
    _registerSubscription?.cancel();
    _kitchenCancellationSubscription?.cancel();
    _searchDebounce?.cancel();
    _categoryEmptyConfirmTimer?.cancel();
    _connectivityService?.removeListener(_onConnectivityChangedForVault);
    _searchController.dispose();
    _searchFocus.dispose();
    _categoryScrollController.dispose();
    _productScrollController.dispose();
    _posHeaderScrollController.dispose();
    super.dispose();
  }

  void _onPosOrderSettingsChanged() {
    if (!mounted) return;
    final pos = context.read<PosService>();
    final activeBranchId = pos.activeBranchId;
    final showFloor = _isPosSubFeatureEnabled('floor_management') &&
        PosOrderSettingsService.instance.shouldShowFloorPlan(activeBranchId);
    final showReservations =
        showFloor && _isPosSubFeatureEnabled('table_reservations');
    setState(() {
      if ((_viewMode == PosViewMode.dineIn && !showFloor) ||
          (_viewMode == PosViewMode.reservation && !showReservations)) {
        _viewMode = PosViewMode.pos;
      }
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Register Subscription Lifecycle
  // Manages the Firestore stream for the active register session.
  // Called from didChangeDependencies — safe lifecycle hook, never from build.
  // ─────────────────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    PosOrderSettingsService.instance.addListener(_onPosOrderSettingsChanged);
    unawaited(PosOrderSettingsService.instance.ensureLoaded());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter = Provider.of<BranchFilterService>(context);
    final userScope = Provider.of<UserScopeService>(context);
    final featureService = Provider.of<AppFeatureService>(context);
    final featureDependency =
        featureService.featureSignature('pos', 'cash_register');
    final _ = featureDependency;
    final cashRegisterEnabled = FeatureAccessMatrix.requirementForPosSubFeature(
      'cash_register',
    ).allowsOperational(featureService);
    final globalBranchId = _resolveActiveBranchId(userScope, branchFilter);
    final isSingleBranch = globalBranchId != null;
    PrinterConfigService.instance.bindWorkflowBranch(globalBranchId);

    // S1 FIX: Safely synchronize _viewMode when feature flags or branch dine-in mode change
    final showDelivery = _isPosSubFeatureEnabled('delivery_orders');
    final showFloor = _isPosSubFeatureEnabled('floor_management') &&
        PosOrderSettingsService.instance.shouldShowFloorPlan(globalBranchId);
    final showReservations =
        showFloor && _isPosSubFeatureEnabled('table_reservations');
    final showBulkOrders = _isPosSubFeatureEnabled('bulk_orders');

    if (((_viewMode == PosViewMode.delivery ||
                _viewMode == PosViewMode.onlineOrders) &&
            !showDelivery) ||
        (_viewMode == PosViewMode.dineIn && !showFloor) ||
        (_viewMode == PosViewMode.reservation && !showReservations) ||
        (_viewMode == PosViewMode.bulkOrder && !showBulkOrders)) {
      _viewMode = PosViewMode.pos;
    }

    final nextConnectivity = Provider.of<ConnectivityService>(context);
    if (_connectivityService != nextConnectivity) {
      _connectivityService?.removeListener(_onConnectivityChangedForVault);
      _connectivityService = nextConnectivity;
      _connectivityService?.addListener(_onConnectivityChangedForVault);
    }

    if (isSingleBranch) {
      // Always keep PosService.activeBranchId synced with the selected branch,
      // even when cash_register is disabled.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pos = context.read<PosService>();
        if (pos.activeBranchId != globalBranchId) {
          final previousBranch = (pos.activeBranchId ?? '').trim();
          final hasActiveSession = !pos.isEmpty ||
              pos.selectedTableId != null ||
              pos.existingOrderId != null ||
              pos.ongoingOrders.isNotEmpty ||
              pos.seatingHoldId != null;
          if (previousBranch.isNotEmpty && hasActiveSession) {
            pos.clearCart();
            _showPosMessage(
              'Branch changed — cleared previous branch cart, table selection, and active order so items cannot be submitted under the wrong branch.',
            );
          }
          pos.setActiveBranch(globalBranchId);
        }
      });
      if (!_hasCheckedOfflineVaultOnBoot) {
        _hasCheckedOfflineVaultOnBoot = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _checkAndPromptOfflineVault(globalBranchId);
        });
      }
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pos = context.read<PosService>();
        if (pos.activeBranchId != null) {
          final previousBranch = (pos.activeBranchId ?? '').trim();
          final hasActiveSession = !pos.isEmpty ||
              pos.selectedTableId != null ||
              pos.existingOrderId != null ||
              pos.ongoingOrders.isNotEmpty ||
              pos.seatingHoldId != null;
          if (previousBranch.isNotEmpty && hasActiveSession) {
            pos.clearCart();
          }
          pos.setActiveBranch(null);
        }
      });
    }

    if (isSingleBranch && cashRegisterEnabled) {
      // Start (or reuse) the register subscription for this branch
      if (_activePosRegisterBranchId != globalBranchId) {
        _startRegisterSubscription(globalBranchId);
      }
    } else {
      // No specific branch or register disabled — tear down subscription
      _cancelRegisterSubscription();
    }
  }

  void _onConnectivityChangedForVault() {
    if (_connectivityService?.isOnline == true &&
        !_isOfflineVaultDialogOpen &&
        mounted) {
      final branchFilter = context.read<BranchFilterService>();
      final userScope = context.read<UserScopeService>();
      final branchId = _resolveActiveBranchId(userScope, branchFilter);
      _checkAndPromptOfflineVault(branchId);
    }
  }

  Future<void> _openOfflineVaultDialog({String? branchIdOverride}) async {
    if (!mounted || _isOfflineVaultDialogOpen) return;
    _isOfflineVaultDialogOpen = true;
    try {
      final userScope = context.read<UserScopeService>();
      final pos = context.read<PosService>();
      final branchFilter = context.read<BranchFilterService>();
      final resolvedBranchId = branchIdOverride ??
          pos.activeBranchId ??
          branchFilter.effectiveSelectedBranchId(userScope.branchIds) ??
          '';
      await OfflineVaultRecoveryDialog.show(
        context,
        branchId: resolvedBranchId,
        branchIds: userScope.branchIds,
        cashierName: userScope.displayName.isNotEmpty
            ? userScope.displayName
            : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'Cashier'),
        cashierId: userScope.staffDocumentId.isNotEmpty
            ? userScope.staffDocumentId
            : userScope.userIdentifier,
        userEmail: userScope.userEmail,
        userRole: userScope.role,
        isManager: PosService.canApproveCancellation(userScope),
        isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
        onOrdersChanged: () {
          if (mounted) setState(() {});
        },
      );
    } finally {
      _isOfflineVaultDialogOpen = false;
      _lastOfflineVaultDismissedAt = DateTime.now();
      if (mounted) setState(() {});
    }
  }

  Future<void> _checkAndPromptOfflineVault(String? branchId) async {
    if (!mounted || _isOfflineVaultDialogOpen) return;
    // Prevent re-open spam if the cashier just closed the dialog and Wi-Fi flickered.
    if (_lastOfflineVaultDismissedAt != null &&
        DateTime.now().difference(_lastOfflineVaultDismissedAt!) <
            const Duration(minutes: 2)) {
      return;
    }
    try {
      final pending =
          await OfflinePosStorageQueue.getPendingOrders(branchId: branchId);
      if (pending.isNotEmpty && mounted && !_isOfflineVaultDialogOpen) {
        await _openOfflineVaultDialog(branchIdOverride: branchId ?? '');
      }
    } catch (e) {
      debugPrint('Error checking vault orders: $e');
    }
  }

  void _startRegisterSubscription(String branchId) {
    _registerSubscription?.cancel();
    _activePosRegisterBranchId = branchId;
    // Reset state directly (build follows didChangeDependencies so no setState needed)
    _isRegisterLoading = true;
    _registerErrorMessage = null;
    _optedOutRegisterOpen = false;
    _currentRegisterSession = null;

    _registerSubscription = _registerService.streamOpenSession(branchId).listen(
      (session) {
        if (!mounted) return;
        final wasOpen = _currentRegisterSession != null;
        setState(() {
          _isRegisterLoading = false;
          _registerErrorMessage = null;
          _currentRegisterSession = session;
          // If stream confirms a register is open (opened on another device or
          // after force-close), clear the opt-out flag so the POS becomes live.
          if (session != null) _optedOutRegisterOpen = false;
        });
        // Sync session ID to PosService
        final posService = context.read<PosService>();
        if (posService.registerSessionId != session?.id) {
          posService.setRegisterSessionId(session?.id);
        }
        // If register closed unexpectedly, reset opt-out so overlay shows
        if (wasOpen && session == null) {
          setState(() => _optedOutRegisterOpen = false);
          return;
        }
        // Auto-show open register dialog when no session and user hasn't dismissed
        if (session == null &&
            !_isRegisterDialogOpen &&
            !_optedOutRegisterOpen &&
            _isPosSubFeatureEnabled('cash_register')) {
          _showOpenRegisterDialog(context);
        }
      },
      onError: (error) {
        debugPrint('⚠️ POS: Register stream error: $error');
        if (mounted) {
          setState(() {
            _isRegisterLoading = false;
            _registerErrorMessage = PosRegisterService.displayError(error);
          });
        }
      },
    );
  }

  String? _resolveActiveBranchId(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    final selected =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    if (selected == null || selected == BranchFilterService.allBranchesValue) {
      return null;
    }
    return selected;
  }

  bool _isPosSubFeatureEnabled(String subFeature) {
    return FeatureAccessMatrix.isPosSubFeatureAllowed(
      context.read<AppFeatureService>(),
      subFeature,
      isDevAdmin: false,
    );
  }

  Widget _featureDisabledView(String title, String message) {
    final colors = context.appColors;
    return Container(
      key: ValueKey('feature-disabled-$title'),
      color: colors.pageBackground,
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 520),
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
              Icon(Icons.visibility_off_outlined,
                  size: 46, color: colors.textMuted),
              const SizedBox(height: 18),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textSecondary, height: 1.35),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _cancelRegisterSubscription() {
    _registerSubscription?.cancel();
    _registerSubscription = null;
    _activePosRegisterBranchId = null;
    // Direct field mutation is safe here because build() always follows
    _isRegisterLoading = true;
    _registerErrorMessage = null;
    _currentRegisterSession = null;
    _optedOutRegisterOpen = false;
    if (mounted) {
      context.read<PosService>().setRegisterSessionId(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final backgroundError =
        context.select<PosService, String?>((pos) => pos.backgroundError);
    if (backgroundError != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final msg = backgroundError.contains('payment was not finalized')
            ? backgroundError
            : 'Failed to place order: $backgroundError. Check your cart — unsaved items are only restored if you have not started a new ticket.';
        _showPosMessage(
          msg,
          isError: true,
        );
        context.read<PosService>().clearBackgroundError();
      });
    }

    final selectedBranchId =
        context.watch<BranchFilterService>().selectedBranchId;
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final posFeatureSignature = context.select<AppFeatureService, String>(
      (features) => features.moduleSignature('pos'),
    );
    final colors = context.appColors;
    // This compact dependency keeps POS responsive to POS feature changes
    // without rebuilding/restarting streams for unrelated App Control edits.
    final _ = posFeatureSignature;

    final watcherBranchId = selectedBranchId != null &&
            selectedBranchId != BranchFilterService.allBranchesValue
        ? selectedBranchId
        : null;
    _scheduleKitchenCancellationWatcher(watcherBranchId);
    _scheduleStockStatusWatcher(watcherBranchId);

    final media = MediaQuery.of(context);
    final boostedTextScale = (media.textScaler.scale(1.0) * 1.07).clamp(1.0, 1.25);

    return MediaQuery(
      data: media.copyWith(textScaler: TextScaler.linear(boostedTextScale)),
      child: ScrollConfiguration(
        behavior: const PosTouchScrollBehavior(),
        child: Scaffold(
          backgroundColor: colors.pageBackground,
          body: TouchKeyboardHost(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildPosHeader(context),
                if (!firestoreOfflinePersistenceAvailable)
                  _buildOfflinePersistenceWarning(context),
                Expanded(
                  child: _buildBranchCheckWrapper(
                    context,
                    userScope,
                    branchFilter,
                    (activeBranchId) => _buildCurrentView(context, activeBranchId),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOfflinePersistenceWarning(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: Colors.orange.shade100,
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, color: Colors.orange.shade900),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Full offline POS is unavailable in this session. Browser storage may be blocked, so reconnect sync cannot be guaranteed.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: Colors.orange.shade900,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _scheduleStockStatusWatcher(String? activeBranchId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _configureStockStatusWatcher(activeBranchId);
    });
  }

  void _configureStockStatusWatcher(String? activeBranchId) {
    final alreadyConfigured = _stockWatcherBranchId == activeBranchId &&
        (activeBranchId == null || _liveOutOfStockSubscription != null);
    if (alreadyConfigured) return;

    _liveOutOfStockSubscription?.cancel();
    _liveOutOfStockSubscription = null;
    _stockWatcherBranchId = activeBranchId;
    _liveOutOfStockItemIds = <String>{};

    if (activeBranchId == null || activeBranchId.isEmpty) {
      return;
    }

    _liveOutOfStockSubscription = _stockAssessmentService
        .streamMenuItemStockStatuses(branchId: activeBranchId)
        .listen(
      (outOfStockIds) {
        if (!mounted) return;
        setState(() {
          _liveOutOfStockItemIds = outOfStockIds;
        });
      },
      onError: (error) {
        debugPrint('⚠️ POS: Live stock status watcher failed: $error');
      },
    );
  }

  void _scheduleKitchenCancellationWatcher(String? activeBranchId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_isPosSubFeatureEnabled('kitchen_display')) {
        _configureKitchenCancellationWatcher(null);
        return;
      }
      _configureKitchenCancellationWatcher(activeBranchId);
    });
  }

  void _configureKitchenCancellationWatcher(String? activeBranchId) {
    final alreadyConfigured = _kitchenCancellationBranchId == activeBranchId &&
        (activeBranchId == null || _kitchenCancellationSubscription != null);
    if (alreadyConfigured) return;

    _kitchenCancellationSubscription?.cancel();
    _kitchenCancellationSubscription = null;
    _kitchenCancellationBranchId = activeBranchId;

    _shownKitchenCancellationAlertIds.clear();
    _kitchenCancellationQueue.clear();

    if (activeBranchId == null || activeBranchId.isEmpty) {
      return;
    }

    // H3 FIX: Scope to cancelled+unacknowledged orders from today to avoid
    // (1) receiving updates for all order changes, (2) missing older
    // cancellations beyond the limit, and (3) excessive Firestore reads.
    final todayStart = TimeUtils.getBusinessStartTimestamp();
    _kitchenCancellationSubscription = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: activeBranchId)
        .where('source', isEqualTo: 'pos')
        .where('status', isEqualTo: AppConstants.statusCancelled)
        .where('cancelledAt', isGreaterThanOrEqualTo: todayStart)
        .orderBy('cancelledAt', descending: true)
        .limit(10)
        .snapshots()
        .listen(
      _handleKitchenCancellationSnapshot,
      onError: (error) {
        debugPrint('⚠️ POS: Kitchen cancellation watcher failed: $error');
      },
    );
  }

  void _handleKitchenCancellationSnapshot(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) {
    final matchingDocs = snapshot.docs.where((doc) {
      final data = doc.data();
      return PosService.isKitchenRejected(data) &&
          data['status'] == AppConstants.statusCancelled &&
          data['cancelledAt'] is Timestamp &&
          data['isAcknowledged'] != true &&
          !_acknowledgedKitchenCancellationOrderIds.contains(doc.id);
    }).toList()
      ..sort((a, b) {
        final aTs = a.data()['cancelledAt'];
        final bTs = b.data()['cancelledAt'];
        final aMs = aTs is Timestamp ? aTs.millisecondsSinceEpoch : 0;
        final bMs = bTs is Timestamp ? bTs.millisecondsSinceEpoch : 0;
        return bMs.compareTo(aMs);
      });

    for (final doc in matchingDocs) {
      if (_shownKitchenCancellationAlertIds.contains(doc.id)) continue;
      _shownKitchenCancellationAlertIds.add(doc.id);
      _kitchenCancellationQueue.add(
        _KitchenCancellationAlert.fromOrder(doc.id, doc.data()),
      );
    }

    _processKitchenCancellationAlerts();
  }

  void _processKitchenCancellationAlerts() {
    if (!mounted ||
        _isKitchenCancellationDialogOpen ||
        _kitchenCancellationQueue.isEmpty) {
      return;
    }

    final alert = _kitchenCancellationQueue.removeFirst();
    _isKitchenCancellationDialogOpen = true;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        bool isAcknowledging = false;
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            return AlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18)),
              title: Row(
                children: [
                  Icon(Icons.cancel_outlined, color: Colors.red[700]),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('Order Cancelled in Kitchen')),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    alert.orderLabel,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Reason: ${alert.reason}',
                    style: TextStyle(color: Colors.grey[800], height: 1.4),
                  ),
                ],
              ),
              actions: [
                if (isAcknowledging)
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.red[700],
                      ),
                    ),
                  )
                else
                  ElevatedButton(
                    onPressed: () async {
                      setDialogState(() => isAcknowledging = true);
                      if (mounted) {
                        setState(() {
                          _acknowledgedKitchenCancellationOrderIds.add(alert.orderId);
                        });
                      }
                      try {
                        await context.read<PosService>().transitionKdsOrder(
                              orderId: alert.orderId,
                              action: 'acknowledge_cancelled',
                              userScope: context.read<UserScopeService>(),
                            );
                      } catch (e) {
                        debugPrint('⚠️ Failed to acknowledge order: $e');
                      } finally {
                        if (dialogCtx.mounted) {
                          Navigator.of(dialogCtx).pop();
                        }
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red[700],
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Acknowledge'),
                  ),
              ],
            );
          },
        );
      },
    ).then((_) {
      if (mounted) {
        setState(() => _isKitchenCancellationDialogOpen = false);
        _processKitchenCancellationAlerts();
      }
    });
  }

  Widget _buildCurrentView(BuildContext context, String activeBranchId) {
    return Stack(
      children: [
        Positioned.fill(
          child: TickerMode(
            enabled: _viewMode == PosViewMode.pos,
            child: Offstage(
              offstage: _viewMode != PosViewMode.pos,
              child: KeyedSubtree(
                key: const PageStorageKey('pos-workspace-root'),
                child: _buildPosBody(context, activeBranchId),
              ),
            ),
          ),
        ),
        if (_viewMode != PosViewMode.pos)
          Positioned.fill(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: KeyedSubtree(
                key: ValueKey('pos-subview-${_viewMode.name}'),
                child: _buildPosSubview(context, activeBranchId),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildPosSubview(BuildContext context, String activeBranchId) {
    switch (_viewMode) {
      case PosViewMode.delivery:
        if (!_isPosSubFeatureEnabled('delivery_orders')) {
          return _featureDisabledView(
            'Delivery Orders Disabled',
            'The delivery order board is disabled for this installation.',
          );
        }
        return DeliveryOrdersPanel(
          key: const ValueKey('delivery'),
          onSwitchToPos: () => setState(() => _viewMode = PosViewMode.pos),
        );
      case PosViewMode.dineIn:
        if (!_isPosSubFeatureEnabled('floor_management')) {
          return _featureDisabledView(
            'Floor Management Disabled',
            'Dine-in floor management is disabled for this installation.',
          );
        }
        return DineInFloorPlanPanel(
          key: const ValueKey('dineIn'),
          onSwitchToPos: () {
            setState(() => _viewMode = PosViewMode.pos);
          },
        );
      case PosViewMode.reservation:
        if (!_isPosSubFeatureEnabled('table_reservations')) {
          return _featureDisabledView(
            'Table Reservations Disabled',
            'Reservation management is disabled for this installation.',
          );
        }
        return TableReservationPanel(
          key: const ValueKey('reservation'),
          onClose: () => setState(() {
            _viewMode = _isPosSubFeatureEnabled('floor_management')
                ? PosViewMode.dineIn
                : PosViewMode.pos;
          }),
          onSeatReservation: (tableId, tableName, partySize) {
            setState(() => _viewMode = PosViewMode.pos);
            final pos = context.read<PosService>();
            pos.loadTableContext(
              tableId,
              tableName,
              guestCount: partySize,
              branchIds: [activeBranchId],
            );
          },
        );
      case PosViewMode.bulkOrder:
        if (!_isPosSubFeatureEnabled('bulk_orders')) {
          return _featureDisabledView(
            'Bulk Orders Disabled',
            'Event and bulk order management is disabled for this installation.',
          );
        }
        return BulkOrderPanel(
          key: const ValueKey('bulkOrder'),
          onSwitchToPos: () => setState(() => _viewMode = PosViewMode.pos),
        );
      case PosViewMode.onlineOrders:
        if (!_isPosSubFeatureEnabled('delivery_orders')) {
          return _featureDisabledView(
            'Online Orders Disabled',
            'The online aggregator order hub is disabled for this installation.',
          );
        }
        return OnlineOrdersPanel(
          key: const ValueKey('onlineOrders'),
          onSwitchToPos: () => setState(() => _viewMode = PosViewMode.pos),
        );
      case PosViewMode.pos:
        return const SizedBox.shrink();
    }
  }

  // ── POS Body (Split pane) ──────────────────────────────────────
  String _categoryBranchSignature(List<String> branchIds) {
    final normalized = List<String>.from(branchIds)..sort();
    return normalized.join('|');
  }

  void _cancelCategoryEmptyConfirmation([String? signature]) {
    if (signature == null || _pendingEmptyCategorySignature == signature) {
      _categoryEmptyConfirmTimer?.cancel();
      _categoryEmptyConfirmTimer = null;
      _pendingEmptyCategorySignature = null;
    }
  }

  void _scheduleCategoryEmptyConfirmation(String signature) {
    if (_pendingEmptyCategorySignature == signature) return;
    _cancelCategoryEmptyConfirmation();
    _pendingEmptyCategorySignature = signature;
    _categoryEmptyConfirmTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      if (_currentCategoryBranchSignature != signature ||
          _latestEmptyCategorySignature != signature) {
        return;
      }
      final hasCachedCategories =
          (_categoryCacheByBranchSignature[signature]?.isNotEmpty ?? false);
      setState(() {
        if (!hasCachedCategories) {
          _confirmedEmptyCategorySignatures.add(signature);
        }
        _pendingEmptyCategorySignature = null;
      });
    });
  }

  void _refreshCategoryStream() {
    setState(() {
      _categoryStream = null;
      _lastCategoryBranchIds = [];
      _confirmedEmptyCategorySignatures.remove(_currentCategoryBranchSignature);
      _latestEmptyCategorySignature = null;
      _cancelCategoryEmptyConfirmation();
    });
  }

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _sortedCategoryDocs(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final categories =
        List<QueryDocumentSnapshot<Map<String, dynamic>>>.from(docs);
    categories.sort((a, b) {
      final dataA = _safeCategoryData(a);
      final dataB = _safeCategoryData(b);
      final nameA = dataA['name']?.toString() ?? '';
      final nameB = dataB['name']?.toString() ?? '';
      return nameA.toLowerCase().compareTo(nameB.toLowerCase());
    });
    return categories;
  }

  Widget _buildPosBody(BuildContext context, String activeBranchId) {
    final userScope = Provider.of<UserScopeService>(context);
    final branchFilter = Provider.of<BranchFilterService>(context);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final effectiveBranchIds = activeBranchId.trim().isNotEmpty
        ? <String>[activeBranchId.trim()]
        : filterBranchIds;
    final categorySignature = _categoryBranchSignature(effectiveBranchIds);

    bool categoryBranchChanged =
        _lastCategoryBranchIds.length != effectiveBranchIds.length;
    if (!categoryBranchChanged) {
      for (int i = 0; i < effectiveBranchIds.length; i++) {
        if (_lastCategoryBranchIds[i] != effectiveBranchIds[i]) {
          categoryBranchChanged = true;
          break;
        }
      }
    }

    if (categoryBranchChanged || _categoryStream == null) {
      _lastCategoryBranchIds = List.from(effectiveBranchIds);
      _currentCategoryBranchSignature = categorySignature;
      _lastMissingCategoryNoticeId = null;
      _latestEmptyCategorySignature = null;
      _cancelCategoryEmptyConfirmation();
      if (effectiveBranchIds.isNotEmpty) {
        _categoryStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: FirebaseFirestore.instance
              .collection(AppConstants.collectionMenuCategories),
          branchIds: effectiveBranchIds,
          operation: 'POS menu categories',
        );
      } else {
        _categoryStream = null;
      }
    }

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _categoryStream ??
            const Stream<QuerySnapshot<Map<String, dynamic>>>.empty(),
        builder: (context, catSnapshot) {
          final liveCategories =
              _sortedCategoryDocs(catSnapshot.data?.docs ?? const []);
          final hasLiveCategories = liveCategories.isNotEmpty;
          final confirmedEmpty =
              _confirmedEmptyCategorySignatures.contains(categorySignature);
          if (hasLiveCategories) {
            _categoryCacheByBranchSignature[categorySignature] = liveCategories;
            _confirmedEmptyCategorySignatures.remove(categorySignature);
            _latestEmptyCategorySignature = null;
            _cancelCategoryEmptyConfirmation(categorySignature);
          } else if (catSnapshot.hasData && !catSnapshot.hasError) {
            _latestEmptyCategorySignature = categorySignature;
            _scheduleCategoryEmptyConfirmation(categorySignature);
          }

          final cachedCategories =
              _categoryCacheByBranchSignature[categorySignature] ??
                  const <QueryDocumentSnapshot<Map<String, dynamic>>>[];
          final categories = hasLiveCategories
              ? liveCategories
              : confirmedEmpty
                  ? const <QueryDocumentSnapshot<Map<String, dynamic>>>[]
                  : cachedCategories;
          final categoriesAreReallyLoaded = hasLiveCategories || confirmedEmpty;
          final categoriesAreLoading = categories.isEmpty &&
              !confirmedEmpty &&
              (catSnapshot.connectionState == ConnectionState.waiting ||
                  catSnapshot.hasData);

          final Map<String, String> categoryMap = {
            for (var doc in categories) doc.id: _categoryNameFromDoc(doc)
          };
          if (categoriesAreReallyLoaded) {
            _ensureSelectedCategoryStillAvailable(categoryMap);
          }

          final colors = context.appColors;
          final Color cardBg = colors.surface;
          final Color glassBorder = colors.border;

          return LayoutBuilder(
            builder: (context, constraints) {
              final workspaceWidth = constraints.maxWidth;
              final compactRail = workspaceWidth < 1120;
              final cartWidth =
                  PosGridLayoutSpec.cartPanelWidthFor(workspaceWidth);
              final sidebarWidth =
                  PosGridLayoutSpec.categorySidebarWidthFor(workspaceWidth);

              Widget productPanel() => Container(
                    color: cardBg,
                    child: Column(
                      children: [
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildCategorySidebar(
                                context,
                                categories,
                                width: sidebarWidth,
                                compact: compactRail,
                                isLoadingCategories: categoriesAreLoading,
                                onRefreshCategories: _refreshCategoryStream,
                              ),
                              VerticalDivider(width: 1, thickness: 1, color: glassBorder),
                              Expanded(
                                child: _buildProductGrid(
                                    context, categoryMap, activeBranchId),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );

              Widget cartPanel() => Container(
                    decoration: BoxDecoration(
                      color: cardBg,
                      border: Border(
                        left: BorderSide(color: glassBorder, width: 1),
                      ),
                    ),
                    child: PosCartPanel(
                      onOrderSubmit: () =>
                          _submitOrder(context, activeBranchId),
                      onPaymentTap: () =>
                          _openPaymentDialog(context, activeBranchId),
                      isSubmittingOrder: _isSubmittingOrder,
                    ),
                  );

              return Row(
                key: const ValueKey('pos-desktop-split'),
                children: [
                  Expanded(
                    child: KeyedSubtree(
                      key: const PageStorageKey('pos-product-workspace'),
                      child: productPanel(),
                    ),
                  ),
                  SizedBox(width: cartWidth, child: cartPanel()),
                ],
              );
            },
          );
        });
  }

  void _ensureSelectedCategoryStillAvailable(Map<String, String> categoryMap) {
    final selectedId = _selectedCategoryId;
    if (selectedId == null || categoryMap.containsKey(selectedId)) return;
    if (_lastMissingCategoryNoticeId == selectedId) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectedCategoryId != selectedId) return;
      setState(() {
        _selectedCategoryId = null;
        _productStream = null;
        _lastCategoryId = null;
        _lastMissingCategoryNoticeId = selectedId;
      });
    });
  }

  // ── Branch Enforcement Wrapper ──────────────────────────────
  // Pure display function — no state mutations, no callbacks.
  // All register state is managed by the StreamSubscription in
  // _startRegisterSubscription / _cancelRegisterSubscription.
  Widget _buildBranchCheckWrapper(
    BuildContext context,
    UserScopeService userScope,
    BranchFilterService branchFilter,
    Widget Function(String activeBranchId) builder,
  ) {
    final effectiveBranchId = _resolveActiveBranchId(userScope, branchFilter);

    // ① No specific branch selected — must pick one first
    if (effectiveBranchId == null) {
      return _buildBranchSelectionRequired();
    }

    if (!_isPosSubFeatureEnabled('cash_register')) {
      return builder(effectiveBranchId);
    }

    // ② Register check in progress — show spinner (prevents POS flash)
    if (_isRegisterLoading) {
      return _buildRegisterCheckingLoader();
    }

    if (_registerErrorMessage != null) {
      return _buildRegisterErrorOverlay(effectiveBranchId);
    }

    // ③ Register is closed — show locked overlay
    if (_currentRegisterSession == null) {
      return _buildRegisterClosedOverlay();
    }

    // ④ Register is open — show POS
    return builder(effectiveBranchId);
  }

  Widget _buildRegisterErrorOverlay(String activeBranchId) {
    final colors = context.appColors;
    return Container(
      color: colors.pageBackground,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            width: 520,
            padding: const EdgeInsets.all(36),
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
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.error_outline,
                      size: 52, color: Colors.red),
                ),
                const SizedBox(height: 28),
                Text(
                  'Could Not Check Register',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  _registerErrorMessage ??
                      'Register status could not be loaded. Please try again.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 15,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 28),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            _startRegisterSubscription(activeBranchId),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () => _showOpenRegisterDialog(context),
                        icon: const Icon(Icons.lock_open),
                        label: const Text('Open Register'),
                        style: ElevatedButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

  Widget _buildBranchSelectionRequired() {
    final colors = context.appColors;
    final selectorHint = ResponsiveHelper.isMobile(context)
        ? 'Please select a specific branch from the POS branch selector above.'
        : 'Please select a specific branch from the dropdown in the top App Bar.';
    return Container(
      color: colors.pageBackground,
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
                child: const Icon(Icons.storefront,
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
                'Point of Sale operations must be tied to a specific location for accurate inventory and reporting.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: colors.textSecondary, fontSize: 16, height: 1.4),
              ),
              const SizedBox(height: 32),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(16),
                  border:
                      Border.all(color: colors.primary.withValues(alpha: 0.18)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.arrow_upward, color: colors.primary, size: 28),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        selectorHint,
                        style: TextStyle(
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                            fontSize: 15),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRegisterCheckingLoader() {
    final colors = context.appColors;
    return Container(
      color: colors.pageBackground,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 40,
              height: 40,
              child: CircularProgressIndicator(
                strokeWidth: 3,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'Checking register status…',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRegisterClosedOverlay() {
    final colors = context.appColors;
    return Container(
      color: colors.pageBackground,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            width: 480,
            padding: const EdgeInsets.all(36),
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
                  child: const Icon(Icons.lock_outline,
                      size: 56, color: Colors.orange),
                ),
                const SizedBox(height: 28),
                Text(
                  'Register is Closed',
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'You must open the register to start taking orders and managing the POS system.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: colors.textSecondary, fontSize: 15, height: 1.4),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () => _showOpenRegisterDialog(context),
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Open Register Now',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.primary,
                      foregroundColor: colors.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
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

  // ── POS Header Bar with Toggle ─────────────────────────────────
  Widget _buildPosHeader(BuildContext context) {
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final colors = context.appColors;
    final kioskMode = context.watch<KioskModeProvider>();
    final posService = context.watch<PosService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final isSpecificBranchSelected = filterBranchIds.length == 1;
    final isPhone = ResponsiveHelper.isMobile(context);
    final compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final hasSelectedTable =
        _viewMode == PosViewMode.pos && posService.selectedTableId != null;
    final hasMultipleBranches = isPhone && userScope.branchIds.length > 1;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: compactLarge ? 12 : 16,
        vertical: compactLarge ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
        boxShadow: colors.panelShadow(blur: 8, y: 2),
      ),
      child: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compactHeader = constraints.maxWidth < 1180;
            final twoRowHeader = isPhone ||
                constraints.maxWidth < 900 ||
                (kioskMode.isKioskModeActive && constraints.maxWidth < 990);

            final leftChildren = <Widget>[
              _buildViewToggle(compact: compactHeader),
              SizedBox(width: compactHeader ? 8 : 12),
              if (hasMultipleBranches)
                const QoreMobileBranchSelector(
                  allowAllBranches: false,
                  margin: EdgeInsets.only(right: 12),
                ),
              if (!twoRowHeader && hasSelectedTable)
                _buildSelectedTableChip(colors, posService, compact: compactHeader),
            ];

            final showRegisterButton = _viewMode == PosViewMode.pos &&
                isSpecificBranchSelected &&
                _isPosSubFeatureEnabled('cash_register');
            final showCashDrawerButton =
                _viewMode == PosViewMode.pos && isSpecificBranchSelected;
            const showOfflineVault = true;
            final showTrailingPrinterButton = !kioskMode.isKioskModeActive;
            const hasRightContentAfterKiosk = true;
            final vaultBranchFilterId = posService.activeBranchId ??
                branchFilter.effectiveSelectedBranchId(userScope.branchIds);

            final rightChildren = <Widget>[
              if (kioskMode.isKioskModeActive) ...[
                if (kioskMode.isBrowserFullscreenSupported &&
                    (!kioskMode.isKioskUser ||
                        !kioskMode.isBrowserFullscreen)) ...[
                  _buildPosBrowserFullscreenButton(colors, kioskMode),
                  const SizedBox(width: 8),
                ],
                if (!kioskMode.isKioskUser) ...[
                  _buildPosKioskExitButton(colors, kioskMode),
                  const SizedBox(width: 8),
                ],
                _buildPosKioskLogoutButton(colors),
                const SizedBox(width: 8),
                _buildPrinterSettingsButton(),
                if (hasRightContentAfterKiosk)
                  SizedBox(width: compactHeader ? 8 : 12),
              ],
              if (showRegisterButton) ...[
                _buildRegisterButton(context),
                SizedBox(width: compactHeader ? 8 : 12),
              ],
              if (showCashDrawerButton) ...[
                _buildCashDrawerButton(context, compact: compactHeader),
                SizedBox(width: compactHeader ? 8 : 12),
              ],
              if (showOfflineVault) ...[
                FutureBuilder<List<QueuedOfflineOrder>>(
                  future: OfflinePosStorageQueue.getPendingOrders(
                    branchId: vaultBranchFilterId,
                  ),
                  builder: (context, snapshot) {
                    final pending = snapshot.data ?? [];
                    final count = pending.length;
                    final hasOrders = count > 0;
                    return Tooltip(
                      message: hasOrders
                          ? '⚠️ $count unsynced offline order(s) in vault! Tap to reconcile.'
                          : 'Offline Order Vault (Safe & Synced)',
                      child: InkWell(
                        key: const Key('pos_header_offline_vault_btn'),
                        onTap: () => _openOfflineVaultDialog(),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compactHeader ? 8 : 10,
                            vertical: compactHeader ? 6 : 7,
                          ),
                          decoration: BoxDecoration(
                            color: hasOrders
                                ? const Color(0xFFEF4444).withValues(alpha: 0.12)
                                : colors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: hasOrders
                                  ? const Color(0xFFEF4444)
                                  : colors.border,
                              width: hasOrders ? 1.5 : 1.0,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                hasOrders
                                    ? Icons.warning_amber_rounded
                                    : Icons.storage_rounded,
                                size: 18,
                                color: hasOrders
                                    ? const Color(0xFFEF4444)
                                    : colors.textSecondary,
                              ),
                              if (hasOrders) ...[
                                const SizedBox(width: 6),
                                Text(
                                  '$count',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFFEF4444),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
                if (showTrailingPrinterButton) const SizedBox(width: 8),
              ],
              if (showTrailingPrinterButton) _buildPrinterSettingsButton(),
            ];

            final showSearchOnTopRow =
                !twoRowHeader && _viewMode == PosViewMode.pos;
            final leftGroup = Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: leftChildren,
            );
            final rightGroup = Padding(
              padding: EdgeInsets.only(left: compactHeader ? 10 : 16),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: rightChildren,
              ),
            );

            final topRow = isPhone
                ? SingleChildScrollView(
                    controller: _posHeaderScrollController,
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minWidth: constraints.maxWidth),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [leftGroup, rightGroup],
                      ),
                    ),
                  )
                : SizedBox(
                    width: constraints.maxWidth,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        leftGroup,
                        if (showSearchOnTopRow) ...[
                          SizedBox(width: compactHeader ? 6 : 10),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: compactHeader ? 165 : 230,
                                ),
                                child: _buildProductSearchBar(
                                  compact: true,
                                  denseHeight: compactHeader ? 36 : 40,
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: compactHeader ? 6 : 10),
                        ] else
                          const Spacer(),
                        rightGroup,
                      ],
                    ),
                  );

            if (!twoRowHeader ||
                (_viewMode != PosViewMode.pos && !hasSelectedTable)) {
              return topRow;
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                topRow,
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (_viewMode == PosViewMode.pos)
                      Expanded(
                        child: _buildProductSearchBar(
                          compact: true,
                          denseHeight: 38,
                        ),
                      ),
                    if (_viewMode == PosViewMode.pos && hasSelectedTable)
                      const SizedBox(width: 8),
                    if (hasSelectedTable)
                      _buildSelectedTableChip(colors, posService, compact: true),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildSelectedTableChip(
    AppThemeColors colors,
    PosService posService, {
    bool compact = false,
  }) {
    return Container(
      margin: EdgeInsets.only(right: compact ? 6 : 12),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 9 : 12,
        vertical: compact ? 5 : 6,
      ),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.primary.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.table_bar, size: compact ? 14 : 16, color: colors.primary),
          const SizedBox(width: 6),
          Text(
            posService.selectedTableName ?? 'Table',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: compact ? 12 : 13,
              color: colors.primary,
            ),
          ),
          if (posService.tableOccupiedAt != null)
            _OccupancyDurationWidget(
              occupiedAt: posService.tableOccupiedAt!,
              color: Colors.red[700],
              fontSize: compact ? 12 : 13,
            ),
        ],
      ),
    );
  }

  Widget _buildPrinterSettingsButton() {
    return PosPrinterSettingsIconButton(
      onTap: () => PrinterSettingsDialog.show(context),
    );
  }

  Widget _buildRegisterButton(BuildContext context) {
    final isOpen = _currentRegisterSession != null;
    return PosRegisterStatusIconButton(
      isOpen: isOpen,
      onTap: isOpen
          ? () => _showCloseRegisterDialog(context)
          : () => _showOpenRegisterDialog(context),
    );
  }

  Widget _buildCashDrawerButton(BuildContext context, {bool compact = false}) {
    final colors = context.appColors;
    return Tooltip(
      message: 'Open Cash Drawer (No Sale)',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _showManualCashDrawerDialog(context),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 12,
              vertical: compact ? 7 : 8,
            ),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.point_of_sale_rounded,
                    size: 16, color: colors.primary),
                SizedBox(width: compact ? 5 : 6),
                Text(
                  'Open Drawer',
                  style: TextStyle(
                    fontSize: compact ? 11.5 : 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showManualCashDrawerDialog(BuildContext context) async {
    final userScope = context.read<UserScopeService>();
    final pos = context.read<PosService>();
    final branchId = pos.activeBranchId ??
        context
            .read<BranchFilterService>()
            .effectiveSelectedBranchId(userScope.branchIds) ??
        '';

    final branchName = branchId.isNotEmpty
        ? context.read<BranchFilterService>().getBranchName(branchId)
        : 'Branch';
    final actorName = userScope.userEmail.isNotEmpty
        ? userScope.userEmail
        : userScope.displayName;

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => PosCashManagementDialog(
        branchId: branchId,
        branchName: branchName.isNotEmpty ? branchName : 'Branch',
        actorName: actorName,
        session: _currentRegisterSession,
        registerService: _registerService,
        canViewXReport: userScope.isSuperAdmin ||
            PosService.canApproveCancellation(userScope),
      ),
    );
    return;
  }

  // Register session check is now handled by StreamBuilder in _buildBranchCheckWrapper

  Future<void> _showOpenRegisterDialog(BuildContext context) async {
    if (_isRegisterDialogOpen) return;
    if (!mounted) return;
    if (!_isPosSubFeatureEnabled('cash_register')) {
      _showPosMessage(
          'Cash register management is disabled for this installation.');
      return;
    }
    _isRegisterDialogOpen = true;

    try {
      final branchFilter = context.read<BranchFilterService>();
      final userScope = context.read<UserScopeService>();
      final activeBranchId = _resolveActiveBranchId(userScope, branchFilter);
      if (activeBranchId == null || activeBranchId.isEmpty) {
        _showPosMessage(
          'Please select a specific branch before opening the register.',
          isError: true,
        );
        return;
      }

      final branchName = branchFilter.getBranchName(activeBranchId);

      PosRegisterSession? staleSession;
      bool staleCheckTimedOut = false;
      String? staleCheckWarning;
      try {
        final isOnline =
            Provider.of<ConnectivityService>(context, listen: false).isOnline;
        staleSession = await runWithPosLoadingOverlay(
          context,
          message: 'Checking register session...',
          subtitle: 'Verifying open or stale shifts for $branchName',
          task: () => _registerService
              .getStaleOpenSession(activeBranchId, isOnline: isOnline)
              .timeout(const Duration(seconds: 6), onTimeout: () {
            staleCheckTimedOut = true;
            return null;
          }),
        );
      } catch (e) {
        debugPrint('Error checking for stale session: $e');
        staleCheckWarning =
            'Could not verify previous register sessions: ${PosRegisterService.displayError(e)}';
      }

      if (!context.mounted) return;
      if (staleCheckTimedOut) {
        staleCheckWarning =
            'Previous register check timed out. Verify connectivity before opening.';
      }

      final result = await showDialog<dynamic>(
        context: context,
        barrierDismissible:
            true, // Allow clicking outside to dismiss (opts out)
        builder: (_) => PosRegisterOpeningDialog(
          branchId: activeBranchId,
          branchName: branchName,
          userEmail: userScope.userEmail.isNotEmpty
              ? userScope.userEmail
              : userScope.userIdentifier,
          registerService: _registerService,
          staleSession: staleSession,
          staleCheckWarning: staleCheckWarning,
          requireManagerPinForForceClose:
              !PosService.canApproveCancellation(userScope),
        ),
      );
      if (result is PosRegisterSession && context.mounted) {
        setState(() {
          _currentRegisterSession = result;
          _optedOutRegisterOpen = false;
        });
      } else if (result == 'cancel' && context.mounted) {
        setState(() {
          _optedOutRegisterOpen = true;
        });
      }
    } catch (e) {
      debugPrint('Error opening register dialog: $e');
    } finally {
      if (mounted) {
        _isRegisterDialogOpen = false;
      }
    }
  }

  void _showPosMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
      if (isCurrent) {
        showAppErrorDialog(context, Exception(message));
        return;
      }
    }
    /* snackbar suppressed in POS */
  }

  Future<void> _showCloseRegisterDialog(BuildContext context) async {
    if (_currentRegisterSession == null) return;
    if (_isRegisterDialogOpen) return;
    // EC-POS-7 FIX: Prevent closing register while a payment dialog is active
    if (_isPaymentDialogOpen) {
      _showPosMessage('Please complete or cancel the active payment transaction before closing the register.');
      return;
    }
    if (!_isPosSubFeatureEnabled('cash_register')) {
      _showPosMessage(
          'Cash register management is disabled for this installation.');
      return;
    }

    _isRegisterDialogOpen = true;

    try {
      // ✅ NEW: Prevent closing register from "All Branches" view
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      if (branchFilter.selectedBranchId ==
          BranchFilterService.allBranchesValue) {
        if (context.mounted) {
          _showMenuItemBlockedDialog(
            context,
            title: 'Select a Branch First',
            message:
                'You are currently viewing "All Branches". Please select the specific branch associated with this register session before attemptimg to close it.',
          );
        }
        return;
      }

      // Capture session reference before any async gap
      final session = _currentRegisterSession!;
      final sessionBranchId = _registerSessionBranchId(session);
      if (sessionBranchId.isEmpty) {
        _showMenuItemBlockedDialog(
          context,
          title: 'Register Branch Missing',
          message:
              'This register session is missing branch information. Please select a branch and reopen the register before closing it.',
        );
        return;
      }
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      final isSuperAdmin = userScope.isSuperAdmin;
      final canForceCloseDirectly =
          isSuperAdmin || PosService.canApproveCancellation(userScope);

      // ── Check if there are active ongoing orders that need completing ──
      List<String> activeOrderNumbers = [];
      try {
        activeOrderNumbers = await runWithPosLoadingOverlay(
          context,
          message: 'Checking active orders...',
          subtitle: 'Verifying open tickets before closing register',
          task: () => _registerService.getActiveOrderIds(sessionBranchId),
        );
      } catch (e) {
        if (context.mounted) {
          _showPosMessage(
            'Could not verify active orders before closing: ${PosRegisterService.displayError(e)}',
            isError: true,
          );
        }
        return;
      }

      bool managerPinVerified = false;
      if (activeOrderNumbers.isNotEmpty && !canForceCloseDirectly) {
        if (!context.mounted) return;
        final pin = await showForceClearPinDialog(
          context,
          tableName: 'Register (${activeOrderNumbers.length} active)',
          message:
              'Active orders remain (${activeOrderNumbers.join(", ")}). Enter the Manager PIN to force-close the register now, or complete/cancel the active orders first.',
        );
        if (pin == null || pin.trim().isEmpty || !context.mounted) return;
        try {
          await runWithPosLoadingOverlay(
            context,
            message: 'Verifying Manager PIN...',
            task: () => PosFirestoreMutationService.instance.verifyManagerPin(
              branchId: sessionBranchId,
              tableId: 'register_force_close_${session.id}',
              managerPin: pin,
              actor: PosService.actorFromScope(userScope),
            ),
          );
          managerPinVerified = true;
        } catch (e) {
          if (context.mounted) {
            _showPosMessage(
              PosService.displayTableActionError(e),
              isError: true,
            );
          }
          return;
        }
      }

      if (!context.mounted) return;
      final RegisterSessionMetrics metrics;
      try {
        metrics = await runWithPosLoadingOverlay(
          context,
          message: 'Loading shift summary...',
          subtitle: 'Calculating sales & cash drawer totals',
          task: () => _registerService.computeSessionMetrics(
            sessionBranchId,
            session.openedAt,
            sessionId: session.id,
          ),
        );
      } catch (e) {
        if (context.mounted) {
          _showPosMessage(
            'Could not load shift sales & cash movements: ${PosRegisterService.displayError(e)}',
            isError: true,
          );
        }
        return;
      }
      final double totalSales = metrics.totalSales;

      if (!context.mounted) return;

      final actorIdentity = userScope.userEmail.isNotEmpty
          ? userScope.userEmail
          : userScope.userIdentifier;
      final branchName =
          Provider.of<BranchFilterService>(context, listen: false)
              .getBranchName(sessionBranchId);
      final result = await showDialog<bool?>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PosRegisterClosingDialog(
          session: session,
          userEmail: actorIdentity,
          registerService: _registerService,
          totalSales: totalSales,
          metrics: metrics,
          isForceClosed: activeOrderNumbers.isNotEmpty,
          activeOrderCount: activeOrderNumbers.length,
          isSuperAdmin: canForceCloseDirectly || managerPinVerified,
          branchName: branchName.isNotEmpty ? branchName : sessionBranchId,
        ),
      );
      if (result == true && context.mounted) {
        // SEC-2 & R1 FIX: Write audit log when register is force-closed with active orders
        if (activeOrderNumbers.isNotEmpty &&
            (canForceCloseDirectly || managerPinVerified)) {
          try {
            await FirebaseFirestore.instance.collection('audit_logs').add({
              'action': 'register_force_closed',
              'branchId': sessionBranchId,
              'branchIds': [sessionBranchId],
              'sessionId': session.id,
              'activeOrderIds': activeOrderNumbers,
              'closedBy': actorIdentity,
              'actorUid': FirebaseAuth.instance.currentUser?.uid ?? '',
              'managerPinVerified': managerPinVerified,
              'createdAt': FieldValue.serverTimestamp(),
              'timestamp': FieldValue.serverTimestamp(),
              'reason': managerPinVerified
                  ? 'Cashier force-close with Manager PIN (${activeOrderNumbers.length} active orders)'
                  : 'Manager/Admin force-close with ${activeOrderNumbers.length} active orders',
            });
          } catch (auditErr) {
            debugPrint('Error writing force-close audit log: $auditErr');
          }
        }
        setState(() {
          _currentRegisterSession = null;
          // StreamBuilder will detect null session and re-show dialog
        });
        // Clear the registerSessionId on PosService
        final pos = context.read<PosService>();
        pos.setRegisterSessionId(null);
      }
    } catch (e) {
      debugPrint('Error during register close: $e');
    } finally {
      if (context.mounted) {
        _isRegisterDialogOpen = false;
      }
    }
  }

  String _registerSessionBranchId(PosRegisterSession session) {
    for (final raw in session.branchIds) {
      final id = raw.toString().trim();
      if (id.isNotEmpty) return id;
    }
    final activeBranch =
        context.read<PosService>().activeBranchId?.trim() ?? '';
    if (activeBranch.isNotEmpty) return activeBranch;
    final branchFilter = context.read<BranchFilterService>();
    if (branchFilter.selectedBranchId != null &&
        branchFilter.selectedBranchId != BranchFilterService.allBranchesValue) {
      return branchFilter.selectedBranchId!.trim();
    }
    return '';
  }

  // ── Animated POS / Delivery / Dine In / Reservations Toggle ─────────────────
  Widget _buildViewToggle({bool compact = false}) {
    final colors = context.appColors;
    final showDelivery = _isPosSubFeatureEnabled('delivery_orders');
    final activeBranch = context.read<PosService>().activeBranchId?.trim();
    final effectiveBranchId = (activeBranch != null && activeBranch.isNotEmpty)
        ? activeBranch
        : (_resolveActiveBranchId(
              context.read<UserScopeService>(),
              context.read<BranchFilterService>(),
            ) ??
            '');
    final showFloor = _isPosSubFeatureEnabled('floor_management') &&
        PosOrderSettingsService.instance.shouldShowFloorPlan(
          effectiveBranchId.isEmpty ? null : effectiveBranchId,
        );
    final showReservations =
        showFloor && _isPosSubFeatureEnabled('table_reservations');
    final showBulkOrders = _isPosSubFeatureEnabled('bulk_orders');

    return Container(
      padding: EdgeInsets.all(compact ? 3 : 4),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildToggleButton(
            label: 'POS',
            icon: Icons.point_of_sale,
            isSelected: _viewMode == PosViewMode.pos,
            color: colors.primary,
            compact: compact,
            onTap: () => setState(() => _viewMode = PosViewMode.pos),
          ),
          if (showDelivery) ...[
            SizedBox(width: compact ? 2 : 4),
            _buildToggleButton(
              label: 'Orders',
              icon: Icons.receipt_long,
              isSelected: _viewMode == PosViewMode.delivery,
              color: const Color(0xFFFF6F00),
              compact: compact,
              onTap: () => setState(() => _viewMode = PosViewMode.delivery),
            ),
          ],
          if (showFloor) ...[
            SizedBox(width: compact ? 2 : 4),
            _buildToggleButton(
              label: 'Floor',
              icon: Icons.table_bar,
              isSelected: _viewMode == PosViewMode.dineIn,
              color: Colors.teal,
              compact: compact,
              onTap: () => setState(() => _viewMode = PosViewMode.dineIn),
            ),
          ],
          if (showReservations) ...[
            SizedBox(width: compact ? 2 : 4),
            _buildToggleButton(
              label: compact ? 'Tables' : 'Reservations',
              icon: Icons.event_available_rounded,
              isSelected: _viewMode == PosViewMode.reservation,
              color: const Color(0xFFAB47BC),
              compact: compact,
              onTap: () => setState(() => _viewMode = PosViewMode.reservation),
            ),
          ],
          if (showBulkOrders) ...[
            SizedBox(width: compact ? 2 : 4),
            _buildToggleButton(
              label: compact ? 'Events' : 'Events & Bulk',
              icon: Icons.celebration_rounded,
              isSelected: _viewMode == PosViewMode.bulkOrder,
              color: const Color(0xFF7B1FA2),
              compact: compact,
              onTap: () => setState(() => _viewMode = PosViewMode.bulkOrder),
            ),
          ],
          if (showDelivery) ...[
            SizedBox(width: compact ? 2 : 4),
            _buildToggleButton(
              label: compact ? 'Online' : 'Online Orders',
              icon: Icons.hub_rounded,
              isSelected: _viewMode == PosViewMode.onlineOrders,
              color: const Color(0xFFC82313),
              compact: compact,
              onTap: () => setState(() => _viewMode = PosViewMode.onlineOrders),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildToggleButton({
    required String label,
    required IconData icon,
    required bool isSelected,
    required Color color,
    required VoidCallback onTap,
    bool compact = false,
  }) {
    final colors = context.appColors;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: isSelected ? color : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 7 : 12,
              vertical: compact ? 6 : 9,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: compact ? 13 : 15,
                  color: isSelected ? Colors.white : colors.textSecondary,
                ),
                SizedBox(width: compact ? 3 : 5),
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: compact ? 10.5 : 12,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                    letterSpacing: compact ? 0.1 : 0.4,
                    color: isSelected ? Colors.white : colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _handleSearchChanged(String value) {
    _searchDebounce?.cancel();
    final nextQuery = value.trim().toLowerCase();
    // UX-5 FIX: Increase debounce to 250ms for smooth typing
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _searchQuery = nextQuery);
    });
  }

  void _clearProductSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() => _searchQuery = '');
    _searchFocus.unfocus();
    TouchKeyboardScope.controllerOf(context)?.hide();
  }

  Widget _buildProductSearchBar({
    bool compact = false,
    double denseHeight = 42,
  }) {
    final colors = context.appColors;
    final field = Builder(
      builder: (searchCtx) => TextField(
        controller: _searchController,
        focusNode: _searchFocus,
        onChanged: _handleSearchChanged,
        onTap: () {
          TouchKeyboardScope.openFor(
            searchCtx,
            _searchController,
            label: 'Search Menu',
            onChanged: _handleSearchChanged,
          );
        },
        decoration: InputDecoration(
          hintText: compact
              ? 'Search...'
              : 'Search menu items, category, SKU, or barcode',
          hintStyle:
              TextStyle(color: colors.textMuted, fontSize: compact ? 13 : 14),
          prefixIcon: Icon(Icons.search_rounded,
              color: colors.primary, size: compact ? 18 : 20),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  tooltip: 'Clear search',
                  icon: Icon(Icons.close_rounded,
                      color: colors.textMuted, size: 18),
                  onPressed: _clearProductSearch,
                )
              : TouchKeyboardSuffixButton(
                  textController: _searchController,
                  label: 'Search Menu',
                  onChanged: _handleSearchChanged,
                ),
          filled: true,
          fillColor: colors.surfaceSubtle,
          contentPadding: EdgeInsets.symmetric(
            vertical: 0,
            horizontal: compact ? 10 : 12,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(compact ? 10 : 12),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(compact ? 10 : 12),
            borderSide: BorderSide(color: colors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(compact ? 10 : 12),
            borderSide: BorderSide(color: colors.primary, width: 1.5),
          ),
        ),
      ),
    );
    return compact ? SizedBox(height: denseHeight, child: field) : field;
  }

  int? _menuSortOrder(Map<String, dynamic> data) {
    final raw = data['sortOrder'];
    if (raw is num && raw.isFinite) return raw.round();
    if (raw is String) {
      final parsed = num.tryParse(raw.trim());
      if (parsed != null && parsed.isFinite) return parsed.round();
    }
    return null;
  }

  int _compareMenuDocs(QueryDocumentSnapshot a, QueryDocumentSnapshot b) {
    final rawA = a.data();
    final rawB = b.data();
    final dataA = rawA is Map<String, dynamic>
        ? rawA
        : rawA is Map
            ? Map<String, dynamic>.from(rawA)
            : <String, dynamic>{};
    final dataB = rawB is Map<String, dynamic>
        ? rawB
        : rawB is Map
            ? Map<String, dynamic>.from(rawB)
            : <String, dynamic>{};
    final sortA = _menuSortOrder(dataA);
    final sortB = _menuSortOrder(dataB);

    if (sortA != null && sortB != null && sortA != sortB) {
      return sortA.compareTo(sortB);
    }
    if (sortA != null && sortB == null) return -1;
    if (sortA == null && sortB != null) return 1;

    final nameA = (dataA['name'] ?? '').toString().toLowerCase();
    final nameB = (dataB['name'] ?? '').toString().toLowerCase();
    final nameCompare = nameA.compareTo(nameB);
    if (nameCompare != 0) return nameCompare;
    return a.id.compareTo(b.id);
  }

  bool _matchesProductSearch(
    QueryDocumentSnapshot doc,
    Map<String, dynamic> data,
    Map<String, String> categoryMap,
  ) {
    if (_searchQuery.isEmpty) return true;
    final categoryId = data['categoryId']?.toString();
    // EC-POS-1 FIX: Handle null categoryId and fallback gracefully
    final categoryName = ((categoryId != null && categoryMap.containsKey(categoryId))
            ? categoryMap[categoryId]
            : (data['categoryName'] ?? data['category'] ?? ''))
        .toString();
    final sortOrder = _menuSortOrder(data);
    final values = <String>[
      doc.id,
      if (sortOrder != null) sortOrder.toString(),
      data['sortOrder']?.toString() ?? '',
      data['name']?.toString() ?? '',
      data['name_ar']?.toString() ?? '',
      data['nameAr']?.toString() ?? '',
      categoryName,
      data['sku']?.toString() ?? '',
      data['barcode']?.toString() ?? '',
      data['itemCode']?.toString() ?? '',
      data['productCode']?.toString() ?? '',
      // EC-POS-2 FIX: Allow searching by price
      data['price']?.toString() ?? '',
    ];
    return values.any((value) => value.toLowerCase().contains(_searchQuery));
  }

  // ── Category Sidebar ────────────────────────────────────────
  Color _getCategoryColor(String? name) {
    if (name == null) return context.appColors.primary;
    final normalized = name.toLowerCase();
    if (normalized.contains('drink') ||
        normalized.contains('beverage') ||
        normalized.contains('juice') ||
        normalized.contains('water')) {
      return Colors.red[400]!;
    }
    if (normalized.contains('dessert') ||
        normalized.contains('sweet') ||
        normalized.contains('cake') ||
        normalized.contains('ice cream')) {
      return Colors.amber[600]!;
    }
    if (normalized.contains('starter') ||
        normalized.contains('appetizer') ||
        normalized.contains('snack')) {
      return Colors.teal[400]!;
    }
    if (normalized.contains('main') ||
        normalized.contains('food') ||
        normalized.contains('dish') ||
        normalized.contains('dinner')) {
      return Colors.blue[600]!;
    }
    if (normalized.contains('burger') ||
        normalized.contains('pizza') ||
        normalized.contains('fast food')) {
      return Colors.orange[700]!;
    }
    if (normalized.contains('vegan') ||
        normalized.contains('salad') ||
        normalized.contains('healthy')) {
      return Colors.green[600]!;
    }
    // EC-POS-3 FIX: Expand fallback palette to 15 colors to prevent collisions
    final hash = name.hashCode.abs();
    final colList = [
      Colors.deepPurple[400]!,
      Colors.indigo[400]!,
      Colors.cyan[600]!,
      Colors.pink[400]!,
      Colors.brown[400]!,
      Colors.deepOrange[400]!,
      Colors.lime[800]!,
      Colors.amber[800]!,
      Colors.purple[400]!,
      Colors.teal[700]!,
      Colors.blueGrey[600]!,
      Colors.lightGreen[700]!,
      Colors.indigo[700]!,
      Colors.redAccent[400]!,
      Colors.deepPurple[700]!,
    ];
    return colList[hash % colList.length];
  }

  Widget _buildCategorySidebar(
    BuildContext context,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> categories, {
    double? width,
    bool compact = false,
    bool isLoadingCategories = false,
    VoidCallback? onRefreshCategories,
  }) {
    return Container(
      width: width ?? (compact ? 80 : 112),
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // "All" category
          _buildCategoryItem(
            null,
            'All Items',
            Icons.apps_rounded,
            context.appColors.primary,
            compact: compact,
          ),
          const Divider(height: 1),
          // Categories passed from parent
          Expanded(
            child: categories.isEmpty
                ? _buildCategoryEmptyState(
                    isLoading: isLoadingCategories,
                    onRefresh: onRefreshCategories,
                  )
                : _buildCategoryList(categories, compact: compact),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryEmptyState({
    required bool isLoading,
    VoidCallback? onRefresh,
  }) {
    final colors = context.appColors;
    if (isLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Loading',
              style: TextStyle(fontSize: 10, color: colors.textSecondary),
            ),
          ],
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'No categories',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10, color: colors.textSecondary),
            ),
            if (onRefresh != null) ...[
              const SizedBox(height: 6),
              IconButton(
                tooltip: 'Refresh categories',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: onRefresh,
                icon: Icon(Icons.refresh_rounded, color: colors.primary),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _safeCategoryData(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    return Map<String, dynamic>.from(doc.data());
  }

  String _categoryNameFromDoc(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = _safeCategoryData(doc);
    return data['name']?.toString() ?? 'Category';
  }

  Widget _buildCategoryList(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> categories, {
    bool compact = false,
  }) {
    return Scrollbar(
      controller: _categoryScrollController,
      thumbVisibility: true,
      interactive: true,
      thickness: 8,
      radius: const Radius.circular(8),
      child: ListView.separated(
        key: const PageStorageKey('pos-category-sidebar-scroll'),
        controller: _categoryScrollController,
        primary: false,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: categories.length,
        separatorBuilder: (_, __) => const SizedBox(height: 2),
        itemBuilder: (context, index) {
          final cat = categories[index];
          final name = _categoryNameFromDoc(cat);
          final color = _getCategoryColor(name);
          return _buildCategoryItem(
            cat.id,
            name,
            Icons.restaurant_menu,
            color,
            compact: compact,
          );
        },
      ),
    );
  }

  Widget _buildCategoryItem(
    String? id,
    String name,
    IconData icon,
    Color color, {
    bool compact = false,
  }) {
    final isSelected = _selectedCategoryId == id;
    final colors = context.appColors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          if (_selectedCategoryId == id) return;
          setState(() => _selectedCategoryId = id);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 6 : 12,
            vertical: compact ? 10 : 14,
          ),
          decoration: BoxDecoration(
            color: isSelected
                ? color.withValues(alpha: 0.15)
                : color.withValues(alpha: 0.02),
            border: Border(
              left: BorderSide(
                color: isSelected ? color : Colors.transparent,
                width: 4,
              ),
            ),
          ),
          child: Column(
            children: [
              Container(
                padding: EdgeInsets.all(compact ? 7 : 8),
                decoration: BoxDecoration(
                  color: isSelected ? color : color.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: compact ? 18 : 20,
                  color: isSelected ? Colors.white : color,
                ),
              ),
              SizedBox(height: compact ? 6 : 8),
              Text(
                name,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: compact ? 10 : 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                  color: isSelected
                      ? color.withValues(alpha: 0.9)
                      : colors.textSecondary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Product Grid ──────────────────────────────────────────
  Widget _buildProductGrid(BuildContext context,
      Map<String, String> categoryMap, String activeBranchId) {
    final colors = context.appColors;
    final menuInventoryIntegrationEnabled = FeatureAccessMatrix
        .menuInventoryIntegration
        .allowsOperational(context.watch<AppFeatureService>());
    // S2 & EC-POS-8 FIX: Guard stream creation and prevent full collection query on empty branchId
    if (activeBranchId.trim().isEmpty) {
      _productStream = const Stream.empty();
    } else if (_lastProductBranchId != activeBranchId ||
        _lastCategoryId != _selectedCategoryId ||
        _productStream == null) {
      _lastProductBranchId = activeBranchId;
      _lastCategoryId = _selectedCategoryId;

      Query query = FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuItems);
      query = query.where('branchIds', arrayContains: activeBranchId);

      if (_selectedCategoryId != null) {
        query = query.where('categoryId', isEqualTo: _selectedCategoryId);
      }

      // ORDER BY 'name' removed to avoid composite index requirements with branchIds + categoryId filters.
      // We sort client-side in the StreamBuilder.
      _productStream = query.snapshots();
    }

    return StreamBuilder<QuerySnapshot>(
      stream: _productStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return Center(
              child: CircularProgressIndicator(color: colors.primary));
        }

        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.error_outline, size: 48, color: Colors.red[300]),
                const SizedBox(height: 12),
                Text(
                  'Failed to load products',
                  style: TextStyle(
                    fontSize: 14,
                    color: colors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      _productStream = null;
                    });
                  },
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ),
          );
        }

        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.restaurant_menu, size: 64, color: Colors.grey[300]),
                const SizedBox(height: 16),
                Text(
                  'No products found',
                  style: TextStyle(
                    fontSize: 16,
                    color: colors.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          );
        }

        var docs = List<QueryDocumentSnapshot>.from(snapshot.data!.docs);

        // Sort client-side consistently to avoid index-related query failures.
        docs.sort(_compareMenuDocs);

        // Apply search filter client-side
        if (_searchQuery.isNotEmpty) {
          docs = docs.where((doc) {
            final raw = doc.data();
            final data = raw is Map<String, dynamic>
                ? raw
                : raw is Map
                    ? Map<String, dynamic>.from(raw)
                    : <String, dynamic>{};
            return _matchesProductSearch(doc, data, categoryMap);
          }).toList();
        }

        if (docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.search_off, size: 64, color: Colors.grey[300]),
                const SizedBox(height: 16),
                Text(
                  'No results for "$_searchQuery"',
                  style: TextStyle(fontSize: 14, color: colors.textMuted),
                ),
              ],
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final layout =
                PosGridLayoutSpec.resolveForGridWidth(constraints.maxWidth);

            return Scrollbar(
              controller: _productScrollController,
              thumbVisibility: true,
              interactive: true,
              thickness: 10,
              radius: const Radius.circular(8),
              child: GridView.builder(
                key: PageStorageKey<String>(
                  'pos-product-grid-${activeBranchId}_${_selectedCategoryId ?? 'all'}',
                ),
                controller: _productScrollController,
                primary: false,
                padding: EdgeInsets.fromLTRB(
                  layout.padding,
                  layout.padding,
                  layout.rightPadding,
                  layout.padding,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: layout.crossAxisCount,
                  crossAxisSpacing: layout.spacing,
                  mainAxisSpacing: layout.spacing,
                  childAspectRatio: layout.childAspectRatio,
                ),
                itemCount: docs.length,
                itemBuilder: (context, index) {
                final doc = docs[index];
                final raw = doc.data();
                final data = raw is Map<String, dynamic>
                    ? raw
                    : raw is Map
                        ? Map<String, dynamic>.from(raw)
                        : <String, dynamic>{};
                final name = data['name']?.toString() ?? 'Item';
                // SEC-5 FIX: Validate price is valid, finite, and non-negative;
                // honor optional channelPrices.pos override when configured in Dish Editor.
                final parsedChannelPrices =
                    PosCartItem.parseChannelPrices(data['channelPrices']);
                final rawPosOverride = parsedChannelPrices['pos'];
                final rawPrice = (rawPosOverride != null && rawPosOverride > 0)
                    ? rawPosOverride
                    : (data['price'] is num
                        ? (data['price'] as num).toDouble()
                        : double.tryParse(data['price']?.toString() ?? '') ??
                            0.0);
                final price = (rawPrice.isNaN || rawPrice.isInfinite || rawPrice < 0) ? 0.0 : rawPrice;
                final imageUrl = data['imageUrl']?.toString();
                final sortOrder = _menuSortOrder(data);
                final availability = _effectivePosItemAvailability(
                  menuItemId: doc.id,
                  data: data,
                  activeBranchId: activeBranchId,
                  itemName: name,
                  menuInventoryIntegrationEnabled:
                      menuInventoryIntegrationEnabled,
                );

                final catId = data['categoryId']?.toString();
                final catName =
                    categoryMap[catId] ?? data['categoryName']?.toString();
                final chinColor = _getCategoryColor(catName);

                return PosProductTile(
                  name: name,
                  price: price,
                  sortOrder: sortOrder,
                  imageUrl: imageUrl,
                  isAvailable: availability.canSell,
                  disableTapWhenUnavailable: false,
                  unavailableLabel: availability.label,
                  unavailableReason: availability.tooltipReason,
                  chinColor: chinColor,
                  onLongPress: (availability.canSell &&
                          _isPosSubFeatureEnabled('bulk_orders'))
                      ? () async {
                          if (_tappingProductIds.contains(doc.id)) return;
                          _tappingProductIds.add(doc.id);
                          try {
                            final rawVariants = data['variants'];
                            final variants = rawVariants is Map
                                ? Map<String, dynamic>.from(rawVariants)
                                : null;

                            List<PosAddon> selectedAddons = [];
                            if (variants != null && variants.isNotEmpty) {
                              if (!mounted) return;
                              final variantRes = await showDialog<List<PosAddon>>(
                                context: this.context,
                                builder: (ctx) => VariantSelectionDialog(
                                  productName: name,
                                  variants: variants,
                                ),
                              );
                              if (variantRes == null || !mounted) return;
                              selectedAddons = variantRes;
                            }

                            final result = await showBulkOrderDialog(
                              context,
                              productId: doc.id,
                              productName: name,
                              price: price,
                              imageUrl: imageUrl,
                              categoryName: catName,
                              addons: selectedAddons,
                            );
                            if (result == null || !mounted) return;

                            // EC-POS-4 FIX: Run stock assessment before adding bulk order items
                            final recipeId = (data['recipeId'] ?? '').toString().trim();
                            final pos = this.context.read<PosService>();
                            final currentCartQty = pos.cartItems
                                .where((item) => item.productId == doc.id)
                                .fold<int>(0, (totalQty, item) => totalQty + item.quantity);

                            if (menuInventoryIntegrationEnabled) {
                              final assessment = await _stockAssessmentService.assessMenuItem(
                                menuItemId: doc.id,
                                menuItemName: name,
                                explicitRecipeId: recipeId,
                                quantity: currentCartQty + result.quantity,
                                branchId: activeBranchId,
                              );
                              if (!mounted) return;

                              final canProceed = await _confirmStockAssessmentForAdd(
                                context: this.context,
                                itemName: name,
                                assessment: assessment,
                              );
                              if (!canProceed || !mounted) return;
                            }

                            final taxPercent =
                                (data['taxPercent'] as num?)?.toDouble() ??
                                    (data['vatPercent'] as num?)?.toDouble() ??
                                    0.0;
                            final taxLabel = data['taxLabel']?.toString() ?? '';
                            final isTaxInclusive =
                                data['isTaxInclusive'] as bool? ?? true;

                            final added = pos.addItem(PosCartItem(
                              productId: doc.id,
                              name: name,
                              nameAr: (data['name_ar'] ?? data['nameAr'])
                                  ?.toString(),
                              price: price,
                              imageUrl: imageUrl,
                              categoryId: catId,
                              categoryName: catName,
                              quantity: result.quantity,
                              notes: result.notes,
                              addons: selectedAddons,
                              taxPercent: taxPercent,
                              taxLabel: taxLabel,
                              isTaxInclusive: isTaxInclusive,
                              channelPrices: PosCartItem.parseChannelPrices(
                                data['channelPrices'],
                              ),
                              channelCommissions:
                                  PosCartItem.parseChannelCommissions(
                                data['channelCommissions'],
                              ),
                            ));
                            if (!added && mounted) {
                              _showPosMessage(
                                'Cart limit reached (max ${PosService.maxCartItems} distinct items).',
                                isError: true,
                              );
                            }
                          } finally {
                            _tappingProductIds.remove(doc.id);
                          }
                        }
                      : null,
                  onTap: () async {
                    if (_tappingProductIds.contains(doc.id)) return;
                    _tappingProductIds.add(doc.id);

                    try {
                      if (!availability.canSell) {
                        await _showMenuItemBlockedDialog(
                          context,
                          title: availability.popupTitle,
                          message: availability.popupMessage,
                        );
                        return;
                      }

                      // ── Fast-path: instant recipe check (no Firestore round-trip) ──
                      final recipeId =
                          (data['recipeId'] ?? '').toString().trim();
                      // EC-POS-5 FIX: Skip repeat prompt if already acknowledged during this session
                      if (menuInventoryIntegrationEnabled &&
                          recipeId.isEmpty &&
                          !_warnedUnlinkedItemIds.contains(doc.id)) {
                        // No recipe linked — show warning instantly
                        final proceed = await showDialog<bool>(
                          context: this.context,
                          builder: (dialogContext) => AlertDialog(
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(18)),
                            title: Row(children: [
                              Icon(Icons.link_off, color: Colors.orange[700]),
                              const SizedBox(width: 10),
                              const Expanded(
                                  child: Text('Recipe Not Integrated')),
                            ]),
                            content: Text(
                              '"$name" does not have a recipe linked. Inventory tracking will not work for this item. Do you want to add it anyway?',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, false),
                                child: const Text('Cancel'),
                              ),
                              ElevatedButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, true),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.orange,
                                  foregroundColor: Colors.white,
                                ),
                                child: const Text('Add Anyway'),
                              ),
                            ],
                          ),
                        );
                        if (proceed != true || !mounted) return;
                        _warnedUnlinkedItemIds.add(doc.id);
                      }

                      final pos = this.context.read<PosService>();
                      final currentCartQty = pos.cartItems
                          .where((item) => item.productId == doc.id)
                          .fold<int>(0, (totalQty, item) => totalQty + item.quantity);

                      if (menuInventoryIntegrationEnabled &&
                          (availability.hasLowStockWarning || currentCartQty > 0)) {
                        // ── Assess stock with current cart quantity considered
                        final assessment =
                            await _stockAssessmentService.assessMenuItem(
                          menuItemId: doc.id,
                          menuItemName: name,
                          explicitRecipeId: recipeId,
                          quantity: currentCartQty + 1,
                          branchId: activeBranchId,
                        );
                        if (!mounted) return;

                        final canProceed = await _confirmStockAssessmentForAdd(
                          context: this.context,
                          itemName: name,
                          assessment: assessment,
                        );
                        if (!canProceed || !mounted) return;
                      }

                      final rawVariants = data['variants'];
                      final variants = rawVariants is Map
                          ? Map<String, dynamic>.from(rawVariants)
                          : null;

                      List<PosAddon> selectedAddons = [];
                      if (variants != null && variants.isNotEmpty) {
                        if (!mounted) return;
                        final result = await showDialog<List<PosAddon>>(
                          context: this.context,
                          builder: (ctx) => VariantSelectionDialog(
                            productName: name,
                            variants: variants,
                          ),
                        );
                        if (result == null) return; // User cancelled
                        selectedAddons = result;
                      }

                      final taxPercent =
                          (data['taxPercent'] as num?)?.toDouble() ??
                              (data['vatPercent'] as num?)?.toDouble() ??
                              0.0;
                      final taxLabel = data['taxLabel']?.toString() ?? '';
                      final isTaxInclusive =
                          data['isTaxInclusive'] as bool? ?? true;

                      final added = pos.addItem(PosCartItem(
                        productId: doc.id,
                        name: name,
                        nameAr: (data['name_ar'] ?? data['nameAr'])?.toString(),
                        price: price,
                        imageUrl: imageUrl,
                        categoryId: catId,
                        categoryName: catName,
                        addons: selectedAddons,
                        taxPercent: taxPercent,
                        taxLabel: taxLabel,
                        isTaxInclusive: isTaxInclusive,
                        channelPrices: PosCartItem.parseChannelPrices(
                          data['channelPrices'],
                        ),
                        channelCommissions:
                            PosCartItem.parseChannelCommissions(
                          data['channelCommissions'],
                        ),
                      ));
                      if (!added && mounted) {
                        _showPosMessage(
                          'Cart limit reached (max ${PosService.maxCartItems} distinct items).',
                          isError: true,
                        );
                      }
                    } finally {
                      _tappingProductIds.remove(doc.id);
                    }
                  },
                );
              },
              ),
            );
          },
        );
      },
    );
  }

  _PosItemAvailability _effectivePosItemAvailability({
    required String menuItemId,
    required Map<String, dynamic> data,
    required String activeBranchId,
    required String itemName,
    required bool menuInventoryIntegrationEnabled,
  }) {
    final menuEnabled = data['isAvailable'] == true;
    final rawChannelAvail = data['channelAvailability'];
    final rawBranchAvail = data['channelAvailabilityByBranch'];
    final branchChannelAvail = (rawBranchAvail is Map &&
            activeBranchId.isNotEmpty &&
            rawBranchAvail[activeBranchId] is Map)
        ? rawBranchAvail[activeBranchId] as Map
        : null;
    final posChannelEnabled = (branchChannelAvail == null ||
            branchChannelAvail['pos'] != false) &&
        (rawChannelAvail is! Map || rawChannelAvail['pos'] != false);
    final isManualOut =
        MenuItemStockAssessmentService.isManuallyOutOfStockForBranch(
            data, activeBranchId);
    final isLiveOutOfStock = menuInventoryIntegrationEnabled &&
        _liveOutOfStockItemIds.contains(menuItemId);
    final isPersistedIngredientOut = menuInventoryIntegrationEnabled &&
        MenuItemStockAssessmentService.isComputedUnavailableForBranch(
            data, activeBranchId);
    final hasLowStockWarning = menuInventoryIntegrationEnabled &&
        MenuItemStockAssessmentService.isComputedLowStockForBranch(
            data, activeBranchId);
    final persistedReason =
        MenuItemStockAssessmentService.computedUnavailableReasonForBranch(
                data, activeBranchId)
            ?.trim();
    final stockReason = persistedReason != null && persistedReason.isNotEmpty
        ? persistedReason
        : 'Required ingredients are out of stock or expired for this branch.';

    if (!menuEnabled || !posChannelEnabled) {
      return _PosItemAvailability(
        canSell: false,
        hasLowStockWarning: hasLowStockWarning,
        label: 'Unavailable',
        popupTitle: 'Dish Unavailable',
        popupMessage: !menuEnabled
            ? '"$itemName" is currently disabled in menu settings for this branch.'
            : '"$itemName" is currently turned off (86) for In-Store POS.',
        tooltipReason: !menuEnabled
            ? 'Disabled in menu settings for this branch.'
            : 'Turned off (86) for In-Store POS.',
      );
    }

    if (isManualOut) {
      const message =
          'This dish is manually marked out of stock for this branch.';
      return _PosItemAvailability(
        canSell: false,
        hasLowStockWarning: hasLowStockWarning,
        label: 'Out of Stock',
        popupTitle: 'Out of Stock',
        popupMessage:
            '"$itemName" is out of stock for this branch. Clear the manual out-of-stock override before adding it.',
        tooltipReason: message,
      );
    }

    if (isLiveOutOfStock || isPersistedIngredientOut) {
      return _PosItemAvailability(
        canSell: false,
        hasLowStockWarning: hasLowStockWarning,
        label: 'Out of Stock',
        popupTitle: 'Out of Stock',
        popupMessage:
            '"$itemName" is out of stock for this branch.\n\n$stockReason',
        tooltipReason: stockReason,
      );
    }

    return _PosItemAvailability(
      canSell: true,
      hasLowStockWarning: hasLowStockWarning,
      label: 'Available',
      popupTitle: '',
      popupMessage: '',
    );
  }

  Future<void> _showMenuItemBlockedDialog(
    BuildContext context, {
    required String title,
    required String message,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red[600]),
            const SizedBox(width: 10),
            Expanded(child: Text(title)),
          ],
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmStockAssessmentForAdd({
    required BuildContext context,
    required String itemName,
    required MenuItemStockAssessment assessment,
  }) async {
    if (!assessment.needsAttention) {
      return true;
    }

    final hasBlockingIssues = assessment.hasBlockingIssues;
    final hasLowStockIssues = assessment.hasLowStockIssues;
    final accentColor = hasBlockingIssues
        ? Colors.red
        : hasLowStockIssues
            ? Colors.orange
            : Colors.blue;
    final summaryColor = hasBlockingIssues
        ? Colors.red.shade700
        : hasLowStockIssues
            ? Colors.orange.shade800
            : Colors.blue.shade700;
    final title = hasBlockingIssues
        ? 'Out of Stock'
        : hasLowStockIssues
            ? 'Low Stock Warning'
            : 'Inventory Tracking Warning';
    final summary = hasBlockingIssues
        ? '"$itemName" uses ingredients that are currently out of stock.'
        : hasLowStockIssues
            ? '"$itemName" uses low-stock ingredients.'
            : '"$itemName" is not fully connected to inventory tracking.';
    final primaryLabel = hasBlockingIssues
        ? 'Close'
        : hasLowStockIssues
            ? 'Add Anyway'
            : 'Continue';

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: !hasBlockingIssues,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(
              hasBlockingIssues
                  ? Icons.cancel_rounded
                  : Icons.inventory_2_rounded,
              color: accentColor,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(title)),
          ],
        ),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: accentColor.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Text(
                    summary,
                    style: TextStyle(
                      color: summaryColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (assessment.warnings.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Warnings',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...assessment.warnings.map(
                    (warning) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: accentColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: Text(warning)),
                        ],
                      ),
                    ),
                  ),
                ],
                if (assessment.ingredientIssues.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Affected Ingredients',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ...assessment.ingredientIssues.map(
                    (issue) => Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: issue.isBlocking
                            ? Colors.red.withValues(alpha: 0.05)
                            : Colors.orange.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: issue.isBlocking
                              ? Colors.red.withValues(alpha: 0.18)
                              : Colors.orange.withValues(alpha: 0.22),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  issue.ingredientName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyLarge
                                        ?.color
                                        ?.withValues(alpha: 0.87),
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: issue.isBlocking
                                      ? Colors.red.withValues(alpha: 0.12)
                                      : Colors.orange.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  issue.statusLabel,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: issue.isBlocking
                                        ? Colors.red.shade700
                                        : Colors.orange.shade800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Available: ${issue.availableStock.toStringAsFixed(2)} ${issue.unit}  |  Need: ${issue.requiredStock.toStringAsFixed(2)} ${issue.unit}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[700],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Possible servings at current stock: ${issue.possibleServings}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[700],
                            ),
                          ),
                          if (issue.note?.isNotEmpty == true) ...[
                            const SizedBox(height: 4),
                            Text(
                              issue.note!,
                              style: TextStyle(
                                fontSize: 12,
                                color: issue.isBlocking
                                    ? Colors.red.shade700
                                    : Colors.orange.shade800,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (!hasBlockingIssues)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, !hasBlockingIssues),
            style: ElevatedButton.styleFrom(
              backgroundColor: accentColor,
              foregroundColor: Colors.white,
            ),
            child: Text(primaryLabel),
          ),
        ],
      ),
    );

    return result ?? false;
  }

  // ── Actions ─────────────────────────────────────────────────
  Future<void> _submitOrder(BuildContext context, String activeBranchId) async {
    if (_isSubmittingOrder) return;
    setState(() => _isSubmittingOrder = true);
    try {
      // ── REGISTER GUARD: Block orders when register is closed ──
      if (_isPosSubFeatureEnabled('cash_register') &&
          _currentRegisterSession == null) {
        if (mounted) {
          _showMenuItemBlockedDialog(
            context,
            title: 'Register Not Open',
            message:
                'You must open the register before submitting orders. This ensures accurate cash tracking and end-of-day reconciliation.',
          );
        }
        return;
      }

      final pos = context.read<PosService>();
      final userScope = context.read<UserScopeService>();
      final wasOffline = context.read<ConnectivityService>().isOffline;
      final printerConfig = context.read<PrinterConfigService>();

      if (pos.orderType == PosOrderType.dineIn &&
          pos.selectedTableId == null &&
          PosOrderSettingsService.instance
              .isTableRequiredForDineIn(activeBranchId)) {
        if (mounted) {
          _showPosMessage(
            'Please select a table for dine-in orders',
            isError: true,
          );
        }
        return;
      }

      final orderId = await pos.submitOrder(
        userScope: userScope,
        branchIds: [activeBranchId],
      );

      final addOnRound = pos.lastSubmittedAddOnRound ?? 1;

      if (mounted) {
        _searchFocus.unfocus();
        final successMsg = addOnRound > 1
            ? 'Round $addOnRound sent to kitchen!'
            : 'Order sent to kitchen!';
        _showPosMessage(successMsg, isError: false);
        if (wasOffline) {
          /* snackbar suppressed in POS */
        }

        // Option A: respect configured KOT printer toggles even for
        // direct-to-preparing POS orders (POS Auto-Accept OFF).
        final isDirectPreparing = !PosOrderSettingsService.instance
            .resolveForBranch(activeBranchId)
            .autoAcceptEnabled;
        final shouldPrintDirectKot = printerConfig.autoPrintKotOnAccept ||
            printerConfig.autoPrintKotOnPosSubmit;
        if (printerConfig.autoPrintKotOnPosSubmit ||
            (isDirectPreparing && shouldPrintDirectKot)) {
          unawaited(_printKotForOrder(orderId, expectedRound: addOnRound));
        }
      }
    } catch (e) {
      final errorMessage = PosService.displayError(e);
      if (context.mounted) {
        _showPosMessage(
          'Failed to place order: $errorMessage',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmittingOrder = false);
    }
  }

  Future<void> _openPaymentDialog(
      BuildContext context, String activeBranchId) async {
    if (_isPaymentDialogOpen) return;
    setState(() => _isPaymentDialogOpen = true);

    try {
      // ── REGISTER GUARD: Block payment when register is closed ──
      if (_isPosSubFeatureEnabled('cash_register') &&
          _currentRegisterSession == null) {
        if (mounted) {
          _showMenuItemBlockedDialog(
            context,
            title: 'Register Not Open',
            message:
                'You must open the register before processing payments. This ensures accurate cash tracking and end-of-day reconciliation.',
          );
        }
        return;
      }

      final pos = context.read<PosService>();

      // ── CASH DRAWER CLOSE GUARD: Prompt before starting next payment
      // when enabled in Printer Settings (physical sensor + USB fallback). ──
      final drawerClosed = await CashDrawerCloseGuard.ensureClosedBeforePayment(
        context,
        actionLabel: 'starting the next payment',
        branchId: activeBranchId,
        registerSessionId: _currentRegisterSession?.id,
      );
      if (!drawerClosed || !mounted || !context.mounted) {
        return;
      }

      if (pos.orderType == PosOrderType.dineIn &&
          pos.selectedTableId == null &&
          PosOrderSettingsService.instance
              .isTableRequiredForDineIn(activeBranchId)) {
        if (mounted) {
          _showPosMessage(
            'Please select a table for dine-in orders before payment.',
            isError: true,
          );
        }
        return;
      }

      // Re-read active table orders immediately before payment so stale table
      // totals cannot be paid from an old listener snapshot.
      double existingTableTotal = 0.0;
      List<DocumentSnapshot> existingOrders = pos.ongoingOrders;
      if (pos.orderType == PosOrderType.dineIn && pos.selectedTableId != null) {
        try {
          final freshOrders = await pos.fetchActiveDineInOrdersForTable(
            tableId: pos.selectedTableId!,
            branchIds: [activeBranchId],
          );
          existingOrders = List<DocumentSnapshot>.from(freshOrders);
        } catch (e) {
          if (mounted) {
            _showPosMessage(
              'Could not refresh active table orders before payment: ${PosService.displayError(e)}',
              isError: true,
            );
          }
          return;
        }
      } else if (pos.existingOrderId != null) {
        try {
          final freshDoc = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(pos.existingOrderId)
              .get();
          if (freshDoc.exists) {
            existingOrders = [freshDoc];
          }
        } catch (e) {
          debugPrint('⚠️ Could not refresh single order before payment: $e');
        }
      }
      for (final order in existingOrders) {
        final raw = order.data();
        if (raw is Map<String, dynamic>) {
          existingTableTotal += PosService.getOutstandingAmount(
            PosService.normalizeOrderDataForPos(raw, fallbackOrderId: order.id),
          );
        } else if (raw is Map) {
          existingTableTotal += PosService.getOutstandingAmount(
            PosService.normalizeOrderDataForPos(
              raw.cast<String, dynamic>(),
              fallbackOrderId: order.id,
            ),
          );
        }
      }

      final isComplimentaryCart = !pos.isEmpty && pos.orderDiscount >= 99.99;
      if ((pos.total + existingTableTotal) <= 0.001) {
        if (mounted) {
          _showPosMessage(
            isComplimentaryCart
                ? 'This order is 100% complimentary (NC). Use the Order / NC button to submit it without opening payment.'
                : (pos.orderType == PosOrderType.dineIn
                    ? 'No outstanding balance. Active table orders are already prepaid.'
                    : 'No outstanding balance. This order is already prepaid.'),
            isError: true,
          );
        }
        return;
      }

      if (!context.mounted) return;

      String? completedOrderId;
      PosPayment? completedPayment;
      final criticalLease =
          context.read<CriticalModalService>().acquire('pos_payment_flow');
      try {
        completedPayment = await showDialog<PosPayment>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => ChangeNotifierProvider.value(
            value: pos,
            child: PosPaymentDialog(
              totalAmount: pos.total,
              branchIds: [activeBranchId],
              existingTableTotal: existingTableTotal,
              existingOrders: existingOrders,
              onPaymentComplete: (orderId) {
                completedOrderId = orderId;
              },
            ),
          ),
        );
      } catch (e) {
        debugPrint('⚠️ POS payment flow closed with an error: $e');
      } finally {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          criticalLease.release();
        });
      }

      final orderId = completedOrderId;
      if (orderId == null || !mounted) return;

      // Keep category/search context after payment so returning from the
      // payment route does not collapse the product workspace.
      _searchFocus.unfocus();

      await _showPaymentSuccessPrompt(
        orderId,
        isManualAggregator: completedPayment?.isAggregator == true,
      );
    } finally {
      // S4 FIX: Unified single payment dialog flag reset
      if (mounted) {
        setState(() => _isPaymentDialogOpen = false);
      }
    }
  }

  Future<void> _showPaymentSuccessPrompt(
    String orderId, {
    bool isManualAggregator = false,
  }) async {
    if (!mounted) return;
    final printerConfig = PrinterConfigService.instance;
    final activeBranchId = context.read<PosService>().activeBranchId;
    final isDirectPreparing = isManualAggregator ||
        (activeBranchId != null &&
            activeBranchId.trim().isNotEmpty &&
            !PosOrderSettingsService.instance
                .resolveForBranch(activeBranchId)
                .autoAcceptEnabled);
    final shouldPrintDirectKot = printerConfig.autoPrintKotOnAccept ||
        printerConfig.autoPrintKotOnPosSubmit;
    if (printerConfig.autoPrintReceiptOnPayment) {
      unawaited(_printReceiptWithSnackBar(orderId));
      // Manual aggregator orders start directly in preparing — also fire KOT immediately.
      if (isManualAggregator && shouldPrintDirectKot) {
        unawaited(_printKotForOrder(orderId));
      }
    } else if (printerConfig.autoPrintKotOnPosSubmit ||
        (isDirectPreparing && shouldPrintDirectKot)) {
      unawaited(_printKotForOrder(orderId));
    }
  }

  Future<void> _printReceiptWithSnackBar(String orderId) async {
    if (!mounted) return;
    final scaffoldMessenger = ScaffoldMessenger.of(context);

    try {
      DocumentSnapshot? orderDoc;
      final online = await ConnectionUtils.hasInternetConnection();
      // Read local cache immediately when offline; cap server wait at 2s when online.
      final maxAttempts = online ? 18 : 10;
      final retryDelay = Duration(milliseconds: online ? 250 : 150);
      for (int i = 0; i < maxAttempts; i++) {
        DocumentSnapshot? doc;
        if (!online) {
          try {
            doc = await FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .doc(orderId)
                .get(const GetOptions(source: Source.cache));
          } catch (_) {}
        } else {
          try {
            doc = await FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .doc(orderId)
                .get(const GetOptions(source: Source.serverAndCache))
                .timeout(const Duration(seconds: 2));
          } catch (_) {
            try {
              doc = await FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .doc(orderId)
                  .get(const GetOptions(source: Source.cache));
            } catch (_) {}
          }
        }
        if (doc != null && doc.exists) {
          orderDoc = doc;
          break;
        }
        await Future.delayed(retryDelay);
      }

      if (orderDoc != null && orderDoc.exists && mounted) {
        await PrintingService.printReceipt(context, orderDoc);
        // When a pending kiosk order is paid at the cashier, a POS order skips
        // pending (auto-accept OFF), OR an offline POS order is submitted with
        // autoPrintKotOnPosSubmit ON, print the KOT right after the receipt.
        // PrintingService.printKOT deduplicates within 60s.
        final rawData = orderDoc.data();
        final data = rawData is Map
            ? Map<String, dynamic>.from(rawData)
            : const <String, dynamic>{};
        final isPreparing =
            AppConstants.normalizeStatus(data['status']?.toString()) ==
                AppConstants.statusPreparing;
        final kotPrintConfig = PrinterConfigService.instance;
        final shouldPrintDirectKot = kotPrintConfig.autoPrintKotOnAccept ||
            kotPrintConfig.autoPrintKotOnPosSubmit;
        final isOfflinePosKot = PosOrderLifecycle.isPosOrder(data) &&
            kotPrintConfig.autoPrintKotOnPosSubmit &&
            (data['offlineCreated'] == true || !online);
        final isDirectPosPreparing = isPreparing &&
            PosOrderLifecycle.isPosOrder(data) &&
            (kotPrintConfig.autoPrintKotOnPosSubmit ||
                ((data['acceptedBy']?.toString() == 'pos_auto_accept' ||
                        data['isAutoAccepted'] == true) &&
                    shouldPrintDirectKot));
        final isKioskPreparing = isPreparing &&
            kotPrintConfig.autoPrintKotOnAccept &&
            PosOrderLifecycle.isKioskOrder(data);
        if (mounted &&
            (isKioskPreparing || isDirectPosPreparing || isOfflinePosKot)) {
          unawaited(PrintingService.printKOT(context, orderDoc));
        }
      } else {
        if (mounted) {
          scaffoldMessenger.hideCurrentSnackBar();
          /* snackbar suppressed in POS */
        }
      }
    } catch (e) {
      debugPrint('⚠️ Error printing receipt: $e');
      if (mounted) {
        scaffoldMessenger.hideCurrentSnackBar();
        // E5 FIX: Distinguish printer communication errors from network/server errors
        final errStr = e.toString().toLowerCase();
        final isPrinterError = errStr.contains('printer') ||
            errStr.contains('bluetooth') ||
            errStr.contains('socket') ||
            errStr.contains('connection refused') ||
            errStr.contains('offline');
        final errorDescription = isPrinterError
            ? 'Printer appears offline or unreachable. Check device connection.'
            : 'Receipt print failed: ${PosService.displayError(e)}';

        /* snackbar suppressed in POS */
      }
    }
  }

  Future<void> _printKotForOrder(String orderId, {int? expectedRound}) async {
    if (!mounted) return;
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    try {
      DocumentSnapshot? orderDoc;
      final targetRound = expectedRound ?? 1;
      final online = await ConnectionUtils.hasInternetConnection();
      final maxAttempts = online ? 15 : 10;
      final retryDelay = Duration(milliseconds: online ? 250 : 150);
      for (int i = 0; i < maxAttempts; i++) {
        DocumentSnapshot? doc;
        if (!online) {
          try {
            doc = await FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .doc(orderId)
                .get(const GetOptions(source: Source.cache));
          } catch (_) {}
        } else {
          try {
            doc = await FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .doc(orderId)
                .get(const GetOptions(source: Source.serverAndCache))
                .timeout(const Duration(seconds: 2));
          } catch (_) {
            try {
              doc = await FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .doc(orderId)
                  .get(const GetOptions(source: Source.cache));
            } catch (_) {}
          }
        }
        if (doc != null && doc.exists) {
          orderDoc = doc;
          final rawData = doc.data();
          final data = rawData is Map ? rawData : null;
          final currentRound = (data?['addOnRound'] as num?)?.toInt() ?? 1;
          if (targetRound <= 1 || currentRound >= targetRound) {
            break;
          }
        }
        await Future.delayed(retryDelay);
      }

      if (orderDoc != null && orderDoc.exists && mounted) {
        debugPrint('🖨️ [PosScreen] Auto-printing KOT for order $orderId (Round $targetRound)');
        await PrintingService.printKOT(context, orderDoc, targetRound: targetRound);
      } else if (mounted) {
        scaffoldMessenger.hideCurrentSnackBar();
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      debugPrint('⚠️ Error auto-printing KOT on POS submit: $e');
      if (mounted) {
        scaffoldMessenger.hideCurrentSnackBar();
        final errStr = e.toString().toLowerCase();
        final isPrinterError = errStr.contains('printer') ||
            errStr.contains('bluetooth') ||
            errStr.contains('socket') ||
            errStr.contains('connection refused') ||
            errStr.contains('offline');
        final errorDescription = isPrinterError
            ? 'Printer appears offline or unreachable. Check device connection.'
            : 'KOT print failed: ${PosService.displayError(e)}';
        /* snackbar suppressed in POS */
      }
    }
  }

  Widget _buildPosBrowserFullscreenButton(
      AppThemeColors colors, KioskModeProvider kioskMode) {
    final isBrowserFs = !kioskMode.isKioskUser && kioskMode.isBrowserFullscreen;
    return Tooltip(
      message: kioskMode.isKioskUser
          ? 'Enter Full Screen'
          : (isBrowserFs
              ? 'Exit Browser Fullscreen'
              : 'Fullscreen (Hide Browser & Taskbar)'),
      child: Container(
        height: 38,
        width: 38,
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.border),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              if (kioskMode.isKioskUser) {
                kioskMode.enterBrowserFullscreen();
              } else {
                kioskMode.toggleBrowserFullscreen();
              }
            },
            borderRadius: BorderRadius.circular(10),
            child: Icon(
              isBrowserFs
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              color: colors.textPrimary,
              size: 20,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPosKioskExitButton(AppThemeColors colors, KioskModeProvider kioskMode) {
    return Tooltip(
      message: 'Exit Fullscreen',
      child: Container(
        height: 38,
        width: 38,
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.border),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              kioskMode.exitAllFullscreen();
            },
            borderRadius: BorderRadius.circular(10),
            child: Icon(
              Icons.fullscreen_exit_rounded,
              color: colors.textPrimary,
              size: 20,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPosKioskLogoutButton(AppThemeColors colors) {
    return PosLogoutIconButton(
      colors: colors,
      onTap: () {
        final authService = context.read<AuthService>();
        _showLogoutDialog(context, authService);
      },
    );
  }

  void _showLogoutDialog(
    BuildContext context,
    AuthService authService,
  ) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign Out'),
        content: const Text('Are you sure you want to sign out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              await authService.signOut();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );
  }
}

class _KitchenCancellationAlert {
  final String orderId;
  final String orderLabel;
  final String reason;

  const _KitchenCancellationAlert({
    required this.orderId,
    required this.orderLabel,
    required this.reason,
  });

  factory _KitchenCancellationAlert.fromOrder(
    String orderId,
    Map<String, dynamic> data,
  ) {
    final dailyNumber = data['dailyOrderNumber']?.toString();
    final tableName = data['tableName']?.toString();
    final customerName = data['customerName']?.toString();
    final reason =
        (data['cancellationReason']?.toString().trim().isNotEmpty ?? false)
            ? data['cancellationReason'].toString().trim()
            : 'No reason provided';

    final labelBuffer = StringBuffer(
      dailyNumber != null && dailyNumber.isNotEmpty
          ? 'Order #$dailyNumber'
          : 'Order ${orderId.substring(0, orderId.length < 6 ? orderId.length : 6).toUpperCase()}',
    );

    if (tableName != null && tableName.isNotEmpty) {
      labelBuffer.write(' · $tableName');
    } else if (customerName != null && customerName.isNotEmpty) {
      labelBuffer.write(' · $customerName');
    }

    return _KitchenCancellationAlert(
      orderId: orderId,
      orderLabel: labelBuffer.toString(),
      reason: reason,
    );
  }
}

class _OccupancyDurationWidget extends StatelessWidget {
  final DateTime occupiedAt;
  final Color? color;
  final double? fontSize;

  const _OccupancyDurationWidget(
      {required this.occupiedAt, this.color, this.fontSize});

  // P5 FIX: Shared broadcast ticker avoids creating multiple periodic streams
  static final Stream<int> _ticker =
      Stream.periodic(const Duration(seconds: 30), (i) => i).asBroadcastStream();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: _ticker,
      builder: (context, _) {
        final duration = TimeUtils.nowQatar().difference(occupiedAt);
        final minutes = duration.inMinutes;
        final hours = duration.inHours;
        final remainingMinutes = minutes % 60;
        final text =
            hours > 0 ? '${hours}h ${remainingMinutes}m' : '${minutes}m';
        final isLongOccupied = hours >= 2; // UX-10: Visually differentiate tables occupied >2h

        return Container(
          padding: isLongOccupied
              ? const EdgeInsets.symmetric(horizontal: 5, vertical: 1)
              : EdgeInsets.zero,
          decoration: isLongOccupied
              ? BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Colors.red.shade400, width: 0.8),
                )
              : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLongOccupied) ...[
                Icon(
                  Icons.warning_amber_rounded,
                  size: (fontSize ?? 12) + 1,
                  color: Colors.red.shade700,
                ),
                const SizedBox(width: 2),
              ],
              Text(
                ' ($text)',
                style: TextStyle(
                  fontSize: fontSize ?? 12,
                  fontWeight: FontWeight.bold,
                  color: isLongOccupied ? Colors.red.shade800 : (color ?? Colors.red),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Shared square icon button frame used by POS header controls.
class _PosHeaderIconFrame extends StatelessWidget {
  const _PosHeaderIconFrame({
    required this.buttonKey,
    required this.tooltip,
    required this.backgroundColor,
    required this.borderColor,
    required this.onTap,
    required this.child,
    this.borderWidth = 1.0,
  });

  final Key buttonKey;
  final String tooltip;
  final Color backgroundColor;
  final Color borderColor;
  final double borderWidth;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Container(
        height: 38,
        width: 38,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor, width: borderWidth),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: buttonKey,
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Center(child: child),
          ),
        ),
      ),
    );
  }
}

/// Icon-only logout action button shown in the POS header.
class PosLogoutIconButton extends StatelessWidget {
  const PosLogoutIconButton({
    super.key,
    required this.onTap,
    this.colors,
  });

  final VoidCallback onTap;
  final AppThemeColors? colors;

  @override
  Widget build(BuildContext context) {
    final resolvedColors = colors ?? context.appColors;
    return _PosHeaderIconFrame(
      buttonKey: const Key('pos_kiosk_close_or_logout_btn'),
      tooltip: 'Logout',
      backgroundColor: resolvedColors.danger.withValues(alpha: 0.08),
      borderColor: resolvedColors.danger.withValues(alpha: 0.2),
      onTap: onTap,
      child: Icon(
        Icons.logout_rounded,
        color: resolvedColors.danger,
        size: 20,
      ),
    );
  }
}

/// Icon-only thermal printer settings button shown next to POS logout.
class PosPrinterSettingsIconButton extends StatelessWidget {
  const PosPrinterSettingsIconButton({
    super.key,
    required this.onTap,
    this.colors,
  });

  final VoidCallback onTap;
  final AppThemeColors? colors;

  @override
  Widget build(BuildContext context) {
    final resolvedColors = colors ?? context.appColors;
    return _PosHeaderIconFrame(
      buttonKey: const Key('pos_header_printer_settings_btn'),
      tooltip: 'Printer Settings',
      backgroundColor: resolvedColors.surfaceSubtle,
      borderColor: resolvedColors.border,
      onTap: onTap,
      child: Icon(
        Icons.print_rounded,
        size: 19,
        color: resolvedColors.textSecondary,
      ),
    );
  }
}

/// Icon-only register open/close status toggle button in the POS header.
class PosRegisterStatusIconButton extends StatelessWidget {
  const PosRegisterStatusIconButton({
    super.key,
    required this.isOpen,
    required this.onTap,
  });

  final bool isOpen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _PosHeaderIconFrame(
      buttonKey: const Key('pos_header_register_btn'),
      tooltip: isOpen
          ? 'Register Open — Tap to Close Register'
          : 'Register Closed — Tap to Open Register',
      backgroundColor: isOpen
          ? Colors.green.withValues(alpha: 0.08)
          : Colors.amber.shade700.withValues(alpha: 0.15),
      borderColor: isOpen
          ? Colors.green.withValues(alpha: 0.35)
          : Colors.amber.shade700.withValues(alpha: 0.65),
      borderWidth: isOpen ? 1.0 : 1.5,
      onTap: onTap,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(
            isOpen ? Icons.lock_open_rounded : Icons.lock_rounded,
            size: 19,
            color: isOpen ? Colors.green[700] : Colors.amber[800],
          ),
          Positioned(
            top: 6,
            right: 6,
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: isOpen ? Colors.green : Colors.amber.shade800,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
