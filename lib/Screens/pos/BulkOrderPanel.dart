// lib/Screens/pos/BulkOrderPanel.dart
// Full-screen panel for Bulk / Event Order management in the POS.
// Handles: create, confirm (with ingredient reservation), cancel, fulfill.

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../services/core/app_feature_service.dart';
import '../../Models/IngredientModel.dart';
import '../management/table_data_utils.dart';
import 'components/BulkOrderDialog.dart';
import 'components/cash_drawer_close_guard.dart';
import '../../services/pos/bulk_order_model.dart';
import '../../services/pos/bulk_order_service.dart';
import '../../services/pos/reservation_model.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/pos_models.dart';
import '../../services/pos/pos_register_service.dart';
import '../../services/print/printer_config_service.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import '../../Widgets/PrintingService.dart';
import '../../theme/app_theme_tokens.dart';
import 'pos_payment_dialog.dart';

class _BulkOrderTabItem {
  final String label;
  final IconData icon;
  const _BulkOrderTabItem(this.label, this.icon);
}

enum _BulkOrderListFilter {
  all('All'),
  confirmed('Confirmed'),
  draft('Draft'),
  needsReview('Needs Review'),
  fulfilled('Fulfilled'),
  cancelled('Cancelled');

  const _BulkOrderListFilter(this.label);
  final String label;
}

class _KeepAliveTab extends StatefulWidget {
  final Widget child;
  const _KeepAliveTab({required this.child});

  @override
  State<_KeepAliveTab> createState() => _KeepAliveTabState();
}

class _KeepAliveTabState extends State<_KeepAliveTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// Broadcast stream wrapper that caches the latest emitted event/error and
/// replays it immediately to new subscribers (preventing infinite loading when
/// `TabBarView` or responsive layouts re-subscribe `StreamBuilder`).
class _ReplayLatestStream<T> {
  _ReplayLatestStream(Stream<T> source) {
    _sub = source.listen(
      (value) {
        _hasValue = true;
        _latestValue = value;
        _latestError = null;
        for (final c in List<StreamController<T>>.from(_controllers)) {
          if (!c.isClosed) c.add(value);
        }
      },
      onError: (Object error, StackTrace stack) {
        _latestError = error;
        for (final c in List<StreamController<T>>.from(_controllers)) {
          if (!c.isClosed) c.addError(error, stack);
        }
      },
    );
  }

  late final StreamSubscription<T> _sub;
  final List<StreamController<T>> _controllers = [];
  bool _hasValue = false;
  late T _latestValue;
  Object? _latestError;
  bool _disposed = false;

  bool get hasValue => _hasValue;
  T? get latestValue => _hasValue ? _latestValue : null;

  Stream<T> get stream {
    late StreamController<T> controller;
    controller = StreamController<T>(
      onListen: () {
        if (_disposed) return;
        _controllers.add(controller);
        if (_hasValue) {
          controller.add(_latestValue);
        } else if (_latestError != null) {
          controller.addError(_latestError!);
        }
      },
      onCancel: () {
        _controllers.remove(controller);
        if (!controller.isClosed) {
          controller.close();
        }
      },
    );
    return controller.stream;
  }

  void dispose() {
    _disposed = true;
    _sub.cancel();
    for (final c in List<StreamController<T>>.from(_controllers)) {
      if (!c.isClosed) c.close();
    }
    _controllers.clear();
  }
}

class BulkOrderPanel extends StatefulWidget {
  final VoidCallback? onSwitchToPos;
  final BulkOrderService? service;

  const BulkOrderPanel({
    super.key,
    this.onSwitchToPos,
    this.service,
  });

  @override
  State<BulkOrderPanel> createState() => _BulkOrderPanelState();
}

class _BulkOrderPanelState extends State<BulkOrderPanel>
    with SingleTickerProviderStateMixin {
  static final List<TextInputFormatter> _phoneFormatters = [
    FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-\s()]')),
  ];

  late final BulkOrderService _service = widget.service ?? BulkOrderService();
  late TabController _tabController;

  // Form state
  final _formKey = GlobalKey<FormState>();
  final _eventNameCtrl = TextEditingController();
  final _customerCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _depositCtrl = TextEditingController(text: '0');
  final _deliveryAddressCtrl = TextEditingController();
  final _deliveryPhoneCtrl = TextEditingController();
  final _driverNotesCtrl = TextEditingController();
  final _orderSearchCtrl = TextEditingController();
  String _orderSearchQuery = '';
  _BulkOrderListFilter _orderStatusFilter = _BulkOrderListFilter.all;
  TimeOfDay? _dispatchTime;
  int _partySize = 10;
  DateTime _eventDate = TimeUtils.nowQatar().add(const Duration(days: 3));
  TimeOfDay _eventTime = const TimeOfDay(hour: 19, minute: 0);
  BulkOrderFulfillmentType _fulfillmentType =
      BulkOrderFulfillmentType.dineInEvent;
  int _eventDurationMinutes = 180;
  int _setupBufferMinutes = 0;
  List<String> _selectedTableIds = [];
  List<String> _selectedTableNames = [];
  Map<String, dynamic> _availableTables = {};
  Map<String, dynamic>? _branchData;
  List<TableReservation> _liveReservations = const [];
  List<BulkOrder> _liveBulkOrders = const [];
  StreamSubscription<Map<String, dynamic>>? _branchTablesSub;
  StreamSubscription<List<TableReservation>>? _reservationsSub;
  StreamSubscription<List<BulkOrder>>? _bulkOrdersSub;
  Timer? _liveClockTimer;
  bool _isLoadingTables = true;
  bool _isSubmitting = false;
  TouchKeyboardController? _touchKeyboard;

  BulkOrder? _editingOrder;
  String? _pendingDraftOrderId;

  // Line items being built
  final List<BulkOrderLineItem> _lineItems = [];
  List<BulkIngredientReservation> _previewReservations = [];
  Map<String, IngredientModel> _previewIngredientModels = {};
  bool _isLoadingPreview = false;

  // Menu item search
  final _menuSearchCtrl = TextEditingController();
  String _menuSearchQuery = '';
  String? _lastMenuBranchId;

  bool _hasLoadedBulkOrders = false;
  String? _activeBranchId;
  _ReplayLatestStream<List<BulkOrder>>? _upcomingReplay;
  _ReplayLatestStream<List<BulkOrder>>? _allOrdersReplay;
  _ReplayLatestStream<Map<String, double>>? _reservationSummaryReplay;
  _ReplayLatestStream<QuerySnapshot<Map<String, dynamic>>>? _menuReplay;
  Stream<List<BulkOrder>>? get _upcomingStream => _upcomingReplay?.stream;
  Stream<List<BulkOrder>>? get _allOrdersStream => _allOrdersReplay?.stream;
  Stream<Map<String, double>>? get _reservationSummaryStream =>
      _reservationSummaryReplay?.stream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? get _menuStream =>
      _menuReplay?.stream;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (mounted && !_tabController.indexIsChanging) {
        setState(() {});
      }
    });
    _liveClockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchKeyboard = TouchKeyboardScope.maybeOf(context);
    final branchFilter = Provider.of<BranchFilterService>(context);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final pos = Provider.of<PosService>(context, listen: false);
    final branchId = pos.activeBranchId ??
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    if (branchId == null || branchId.isEmpty) {
      if (_activeBranchId != null) {
        _cancelAvailabilityStreams();
        _disposeReplayStreams();
        setState(() {
          _activeBranchId = null;
          _lastMenuBranchId = null;
          _availableTables = {};
          _branchData = null;
          _liveReservations = const [];
          _liveBulkOrders = const [];
          _hasLoadedBulkOrders = false;
          _isLoadingTables = false;
        });
      }
      return;
    }
    if (branchId != _activeBranchId) {
      _activeBranchId = branchId;
      _updateStream();
      _loadTables(branchId);
      _refreshMenuStream(branchId);
    }
  }

  void _cancelAvailabilityStreams() {
    _branchTablesSub?.cancel();
    _branchTablesSub = null;
    _reservationsSub?.cancel();
    _reservationsSub = null;
    _bulkOrdersSub?.cancel();
    _bulkOrdersSub = null;
  }

  void _disposeReplayStreams({bool includeMenu = true}) {
    _upcomingReplay?.dispose();
    _upcomingReplay = null;
    _allOrdersReplay?.dispose();
    _allOrdersReplay = null;
    _reservationSummaryReplay?.dispose();
    _reservationSummaryReplay = null;
    if (includeMenu) {
      _menuReplay?.dispose();
      _menuReplay = null;
    }
  }

  void _updateStream() {
    final branchId = _activeBranchId;
    _disposeReplayStreams(includeMenu: false);
    if (branchId == null || branchId.isEmpty) {
      return;
    }
    _upcomingReplay =
        _ReplayLatestStream(_service.streamConfirmedUpcoming(branchId));
    _allOrdersReplay = _ReplayLatestStream(_service.streamBulkOrders(branchId));
    _reservationSummaryReplay = _ReplayLatestStream(
        _service.streamIngredientReservationMap(branchId));
  }

  Future<void> _loadTables(String branchId) async {
    _cancelAvailabilityStreams();
    setState(() => _isLoadingTables = true);
    try {
      _branchTablesSub = _service.streamBranchDocument(branchId).listen((data) {
        final rawTables =
            data['Tables'] ?? data['DineInTables'] ?? data['tables'];
        final tables = rawTables is Map<String, dynamic>
            ? Map<String, dynamic>.from(rawTables)
            : (rawTables is Map
                ? rawTables.map((k, v) => MapEntry(k.toString(), v))
                : <String, dynamic>{});
        if (!mounted) return;
        setState(() {
          _branchData = data.isEmpty ? null : Map<String, dynamic>.from(data);
          _availableTables = tables;
          _isLoadingTables = false;
        });
      }, onError: (_) {
        if (mounted) setState(() => _isLoadingTables = false);
      });

      _reservationsSub =
          _service.streamActiveFloorReservations(branchId).listen((list) {
        if (!mounted) return;
        setState(() => _liveReservations = list);
      }, onError: (e) {
        debugPrint('BulkOrderPanel: reservations stream error: $e');
      });

      _bulkOrdersSub = _service.streamBulkOrders(branchId).listen((orders) {
        if (!mounted) return;
        setState(() {
          _liveBulkOrders = orders;
          _hasLoadedBulkOrders = true;
        });
      }, onError: (e) {
        debugPrint('BulkOrderPanel: bulk orders stream error: $e');
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingTables = false);
    }
  }

  void _refreshMenuStream(String branchId) {
    if (_lastMenuBranchId == branchId && _menuReplay != null) return;
    _lastMenuBranchId = branchId;
    _menuReplay?.dispose();
    _menuReplay = _ReplayLatestStream(_service.streamBranchMenuItems(branchId));
  }

  @override
  void dispose() {
    _liveClockTimer?.cancel();
    for (final ctrl in [
      _eventNameCtrl,
      _customerCtrl,
      _phoneCtrl,
      _notesCtrl,
      _depositCtrl,
      _deliveryAddressCtrl,
      _deliveryPhoneCtrl,
      _driverNotesCtrl,
      _menuSearchCtrl,
      _orderSearchCtrl,
    ]) {
      _touchKeyboard?.detachIfMatching(ctrl);
    }
    _cancelAvailabilityStreams();
    _disposeReplayStreams();
    _tabController.dispose();
    _eventNameCtrl.dispose();
    _customerCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    _depositCtrl.dispose();
    _deliveryAddressCtrl.dispose();
    _deliveryPhoneCtrl.dispose();
    _driverNotesCtrl.dispose();
    _menuSearchCtrl.dispose();
    _orderSearchCtrl.dispose();
    super.dispose();
  }

  // ── Ingredient Preview ────────────────────────────────────────────────────

  Future<void> _refreshIngredientPreview() async {
    if (_lineItems.isEmpty || _activeBranchId == null) {
      setState(() {
        _previewReservations = [];
        _previewIngredientModels = {};
      });
      return;
    }
    setState(() => _isLoadingPreview = true);
    try {
      final res = await _service.previewIngredientReservations(
        branchId: _activeBranchId!,
        lineItems: List.from(_lineItems),
        eventDate: TimeUtils.restaurantDateTime(
          _eventDate.year,
          _eventDate.month,
          _eventDate.day,
          _eventTime.hour,
          _eventTime.minute,
        ),
      );

      final models = <String, IngredientModel>{};
      final ingredientIds = res.map((r) => r.ingredientId).toSet().toList();
      if (ingredientIds.isNotEmpty) {
        final docs = await _service.getIngredientDocsByIds(ingredientIds);
        docs.forEach((id, data) {
          models[id] = IngredientModel.fromMap(id, data);
        });
      }

      if (mounted) {
        setState(() {
          _previewReservations = res;
          _previewIngredientModels = models;
        });
      }
    } catch (e) {
      debugPrint('BulkOrderPanel: preview error: $e');
    } finally {
      if (mounted) setState(() => _isLoadingPreview = false);
    }
  }

  // ── Create Draft + Confirm ────────────────────────────────────────────────

  Future<void> _submitOrder({bool saveAsDraft = false}) async {
    if (_isSubmitting) return;
    if (!_formKey.currentState!.validate()) return;
    if (_lineItems.isEmpty) {
      _showSnack('Add at least one menu item.', isError: true);
      return;
    }
    if (_activeBranchId == null) {
      _showSnack('No branch selected.', isError: true);
      return;
    }
    if (_editingOrder != null &&
        (_editingOrder!.isFulfilled || _editingOrder!.isCancelled)) {
      _showSnack('Fulfilled or cancelled bulk orders cannot be edited.',
          isError: true);
      return;
    }

    final userScope = context.read<UserScopeService>();
    final eventDateTime = _currentEventDateTime();
    if (eventDateTime.isBefore(TimeUtils.nowQatar())) {
      _showSnack('Event time has already passed. Choose a future date and time.',
          isError: true);
      return;
    }
    final depositRaw = _depositCtrl.text.trim();
    final deposit =
        depositRaw.isEmpty ? 0.0 : double.tryParse(depositRaw);
    if (deposit == null || !deposit.isFinite) {
      _showSnack('Enter a valid advance deposit amount.', isError: true);
      return;
    }
    final totalAmount = _lineItems.fold<double>(
        0.0, (runningTotal, item) => runningTotal + item.subtotal);
    if (deposit < 0) {
      _showSnack('Advance deposit cannot be negative.', isError: true);
      return;
    }
    if (deposit > totalAmount + 0.01) {
      _showSnack('Advance deposit cannot exceed the event total.',
          isError: true);
      return;
    }

    final tableIdsSnapshot =
        _fulfillmentType == BulkOrderFulfillmentType.dineInEvent
            ? List<String>.from(_selectedTableIds)
            : const <String>[];

    // Pre-flight authoritative server overlap check BEFORE locking ingredients
    if (tableIdsSnapshot.isNotEmpty) {
      setState(() => _isSubmitting = true);
      try {
        final conflictReport = await _service.checkTableConflicts(
          branchId: _activeBranchId!,
          tableIds: tableIdsSnapshot,
          eventDate: eventDateTime,
          eventDurationMinutes: _eventDurationMinutes,
          setupBufferMinutes: _setupBufferMinutes,
          partySize: _partySize,
          excludeOrderId: _editingOrder?.id ?? _pendingDraftOrderId,
        );
        if (conflictReport.hasConflict && mounted) {
          setState(() => _isSubmitting = false);
          final resolved = await _showTableConflictDialog(
            conflictReport,
            forSubmit: true,
          );
          if (resolved != true) return;
        }
      } catch (e) {
        if (mounted) {
          setState(() => _isSubmitting = false);
          _showSnack('Could not verify table availability: $e', isError: true);
        }
        return;
      }
      if (mounted) setState(() => _isSubmitting = false);
    }

    final finalTableIds =
        _fulfillmentType == BulkOrderFulfillmentType.dineInEvent
            ? List<String>.from(_selectedTableIds)
            : const <String>[];
    final finalTableNames =
        _fulfillmentType == BulkOrderFulfillmentType.dineInEvent
            ? List<String>.from(_selectedTableNames)
            : const <String>[];
    final primaryTableId =
        finalTableIds.isNotEmpty ? finalTableIds.first : null;
    final primaryTableName =
        finalTableNames.isNotEmpty ? finalTableNames.first : null;

    final deliveryAddress =
        _fulfillmentType == BulkOrderFulfillmentType.cateringDelivery
            ? _deliveryAddressCtrl.text.trim()
            : null;
    final deliveryPhone =
        _fulfillmentType == BulkOrderFulfillmentType.cateringDelivery
            ? (_deliveryPhoneCtrl.text.trim().isEmpty
                ? _phoneCtrl.text.trim()
                : _deliveryPhoneCtrl.text.trim())
            : null;
    final driverNotes =
        _fulfillmentType == BulkOrderFulfillmentType.cateringDelivery &&
                _driverNotesCtrl.text.trim().isNotEmpty
            ? _driverNotesCtrl.text.trim()
            : null;
    final DateTime? dispatchDateTime =
        _fulfillmentType == BulkOrderFulfillmentType.cateringDelivery &&
                _dispatchTime != null
            ? TimeUtils.restaurantDateTime(
                _eventDate.year,
                _eventDate.month,
                _eventDate.day,
                _dispatchTime!.hour,
                _dispatchTime!.minute,
              )
            : null;

    setState(() => _isSubmitting = true);
    try {
      final editing = _editingOrder;
      final isConfirmingExistingDraftOrFailed = editing != null &&
          !saveAsDraft &&
          (editing.isDraft || editing.isConfirmationFailed);
      if (editing != null && !isConfirmingExistingDraftOrFailed) {
        final newReservations = await _service.updateBulkOrder(
          branchId: _activeBranchId!,
          orderId: editing.id,
          eventName: _eventNameCtrl.text.trim(),
          customerName: _customerCtrl.text.trim(),
          customerPhone: _phoneCtrl.text.trim(),
          partySize: _partySize,
          eventDate: eventDateTime,
          tableId: primaryTableId,
          tableName: primaryTableName,
          tableIds: finalTableIds,
          tableNames: finalTableNames,
          fulfillmentType: _fulfillmentType,
          deliveryAddress: deliveryAddress,
          deliveryPhone: deliveryPhone,
          dispatchTime: dispatchDateTime,
          driverNotes: driverNotes,
          eventDurationMinutes: _eventDurationMinutes,
          setupBufferMinutes: _setupBufferMinutes,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          lineItems: List.from(_lineItems),
          advanceDeposit: deposit,
          oldReservations: editing.ingredientReservations,
          isConfirmed: !saveAsDraft && editing.isConfirmed,
        );

        if (!mounted) return;
        _showSnack(
          saveAsDraft
              ? 'Draft bulk order updated.'
              : 'Bulk order updated! ${newReservations.length} ingredient${newReservations.length == 1 ? '' : 's'} reserved.',
        );
      } else {
        // Reuse existing draft/failed ID when editing, otherwise allocate one
        // before the first write so retries remain idempotent.
        final orderId = editing != null
            ? editing.id
            : (_pendingDraftOrderId ??=
                _service.newBulkOrderId(_activeBranchId!));

        if (editing != null) {
          await _service.updateBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            eventName: _eventNameCtrl.text.trim(),
            customerName: _customerCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            partySize: _partySize,
            eventDate: eventDateTime,
            tableId: primaryTableId,
            tableName: primaryTableName,
            tableIds: finalTableIds,
            tableNames: finalTableNames,
            fulfillmentType: _fulfillmentType,
            deliveryAddress: deliveryAddress,
            deliveryPhone: deliveryPhone,
            dispatchTime: dispatchDateTime,
            driverNotes: driverNotes,
            eventDurationMinutes: _eventDurationMinutes,
            setupBufferMinutes: _setupBufferMinutes,
            notes:
                _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
            lineItems: List.from(_lineItems),
            advanceDeposit: deposit,
            oldReservations: editing.ingredientReservations,
            isConfirmed: false,
          );
        } else {
          // 1. Create or refresh the idempotent draft.
          await _service.createBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            eventName: _eventNameCtrl.text.trim(),
            customerName: _customerCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            partySize: _partySize,
            eventDate: eventDateTime,
            tableId: primaryTableId,
            tableName: primaryTableName,
            tableIds: finalTableIds,
            tableNames: finalTableNames,
            fulfillmentType: _fulfillmentType,
            deliveryAddress: deliveryAddress,
            deliveryPhone: deliveryPhone,
            dispatchTime: dispatchDateTime,
            driverNotes: driverNotes,
            eventDurationMinutes: _eventDurationMinutes,
            setupBufferMinutes: _setupBufferMinutes,
            notes:
                _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
            lineItems: List.from(_lineItems),
            advanceDeposit: deposit,
            createdBy: userScope.userIdentifier.isNotEmpty
                ? userScope.userIdentifier
                : (userScope.userEmail.isNotEmpty
                    ? userScope.userEmail
                    : 'Cashier'),
          );
        }

        if (saveAsDraft) {
          if (!mounted) return;
          _showSnack('Bulk order draft saved. Booking ID: $orderId.');
          _resetForm();
          _tabController.animateTo(1);
          return;
        }

        // 2. Confirm (locks non-perishable ingredients, defers perishable)
        late final List<BulkIngredientReservation> reservations;
        try {
          reservations = await _service.confirmBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            lineItems: List.from(_lineItems),
            eventDate: eventDateTime,
          );
        } on BulkOrderReservationSyncException {
          // Confirmation committed; keep the same ID so the next tap retries
          // only the linked reservation synchronization.
          rethrow;
        } on BulkOrderTableConflictException {
          rethrow;
        } catch (e) {
          try {
            await _service.markConfirmationFailed(
              branchId: _activeBranchId!,
              orderId: orderId,
              error: e,
            );
          } catch (markError) {
            debugPrint(
              'Could not record bulk-order confirmation failure for $orderId: $markError',
            );
          }
          rethrow;
        }

        final immediate = reservations.where((r) => !r.isDeferred).length;
        final deferred = reservations.where((r) => r.isDeferred).length;
        if (!mounted) return;
        _showSnack(
          'Bulk order confirmed! Booking ID: $orderId. '
          '$immediate ingredient${immediate == 1 ? '' : 's'} reserved'
          '${deferred > 0 ? ', $deferred perishable deferred to procurement' : ''}.',
        );
      }

      _resetForm();
      // Switch to upcoming tab
      _tabController.animateTo(0);
    } on BulkOrderTableConflictException catch (ce) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        await _showTableConflictDialog(ce.report, forSubmit: true);
      }
    } catch (e) {
      if (mounted) {
        if (e is BulkOrderReservationSyncException) {
          final report = _evaluateLiveConflicts();
          if (report.hasConflict) {
            setState(() => _isSubmitting = false);
            await _showTableConflictDialog(
              report,
              forSubmit: true,
              extraMessage: e.cause.toString(),
            );
            return;
          }
        }
        final bookingId = _pendingDraftOrderId ?? _editingOrder?.id;
        final message = e is FirebaseException && e.code == 'permission-denied'
            ? 'This cashier account cannot save bookings to the selected branch. '
                'Verify the active staff profile includes this branch in '
                'branchIds or assignedBranchIds and deploy the updated Firestore rules.'
                '${bookingId == null ? '' : ' Booking ID: $bookingId.'}'
            : e.toString().replaceFirst('Exception: ', '').replaceFirst('Bad state: ', '');
        _showSnack(message, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _resetForm() {
    _eventNameCtrl.clear();
    _customerCtrl.clear();
    _phoneCtrl.clear();
    _notesCtrl.clear();
    _depositCtrl.text = '0';
    _deliveryAddressCtrl.clear();
    _deliveryPhoneCtrl.clear();
    _driverNotesCtrl.clear();
    _menuSearchCtrl.clear();
    _touchKeyboard?.hide();
    setState(() {
      _partySize = 10;
      _eventDate = TimeUtils.nowQatar().add(const Duration(days: 3));
      _eventTime = const TimeOfDay(hour: 19, minute: 0);
      _fulfillmentType = BulkOrderFulfillmentType.dineInEvent;
      _dispatchTime = null;
      _eventDurationMinutes = 180;
      _setupBufferMinutes = 0;
      _selectedTableIds = [];
      _selectedTableNames = [];
      _lineItems.clear();
      _previewReservations = [];
      _previewIngredientModels = {};
      _menuSearchQuery = '';
      _editingOrder = null;
      _pendingDraftOrderId = null;
    });
  }

  void _editOrder(BulkOrder order) {
    final restaurantDate = order.restaurantEventDate;
    setState(() {
      _pendingDraftOrderId = null;
      _editingOrder = order;
      _eventNameCtrl.text = order.eventName;
      _customerCtrl.text = order.customerName;
      _phoneCtrl.text = order.customerPhone ?? '';
      _notesCtrl.text = order.notes ?? '';
      _depositCtrl.text = order.advanceDeposit.toStringAsFixed(2);
      _deliveryAddressCtrl.text = order.deliveryAddress ?? '';
      _deliveryPhoneCtrl.text = order.deliveryPhone ?? '';
      _driverNotesCtrl.text = order.driverNotes ?? '';
      final localDispatch = order.dispatchTime == null
          ? null
          : TimeUtils.getRestaurantTime(order.dispatchTime!);
      _dispatchTime = localDispatch == null
          ? null
          : TimeOfDay(hour: localDispatch.hour, minute: localDispatch.minute);
      _partySize = order.partySize;
      _eventDate = restaurantDate;
      _eventTime = TimeOfDay(
        hour: restaurantDate.hour,
        minute: restaurantDate.minute,
      );
      _fulfillmentType = order.fulfillmentType;
      _eventDurationMinutes = order.eventDurationMinutes;
      _setupBufferMinutes = order.setupBufferMinutes;
      _selectedTableIds = List<String>.from(order.effectiveTableIds);
      _selectedTableNames = List<String>.from(order.effectiveTableNames);
      _lineItems.clear();
      _lineItems.addAll(order.lineItems);
      _previewReservations = order.ingredientReservations;
    });
    _refreshIngredientPreview();
    _tabController.animateTo(2); // Go to form tab
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      showAppErrorDialog(context, Exception(msg));
      return;
    }
    /* snackbar suppressed in POS */
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          _buildTabBar(isDark),
          Expanded(child: _buildTabContent(isDark)),
        ],
      ),
    );
  }

  Widget _buildReservationSummaryBadge() {
    return StreamBuilder<Map<String, double>>(
      initialData: _reservationSummaryReplay?.latestValue,
      stream: _reservationSummaryStream,
      builder: (context, snap) {
        final map = snap.data ?? {};
        final count = map.values.where((v) => v > 0).length;
        if (count == 0) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_clock_rounded,
                    color: Colors.orange, size: 16),
                const SizedBox(width: 6),
                Text(
                  '$count ingredient${count == 1 ? '' : 's'} reserved',
                  style: GoogleFonts.outfit(
                    color: Colors.orange,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── Tab Bar ───────────────────────────────────────────────────────────────

  Widget _buildTabBar(bool isDark) {
    final colors = context.appColors;
    final primary = colors.primary;
    final glassBorder = colors.border;
    final currentIndex = _tabController.index;

    const tabs = [
      _BulkOrderTabItem('Upcoming', Icons.upcoming_rounded),
      _BulkOrderTabItem('All Orders', Icons.history_rounded),
      _BulkOrderTabItem('New Booking', Icons.add_circle_outline_rounded),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          bottom: BorderSide(
            color: colors.border,
          ),
        ),
        boxShadow: colors.panelShadow(blur: 4, y: 2),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showBadge =
              _activeBranchId != null && constraints.maxWidth >= 560;
          return Row(
            children: [
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: glassBorder.withValues(alpha: 0.6)),
                  ),
                  child: Row(
                    children: [
                      for (int i = 0; i < tabs.length; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        Expanded(
                          child: Builder(
                            builder: (context) {
                              final selected = currentIndex == i;
                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                decoration: BoxDecoration(
                                  color:
                                      selected ? primary : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Material(
                                  color: Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  child: InkWell(
                                    onTap: () {
                                      _tabController.animateTo(i);
                                      setState(() {});
                                    },
                                    borderRadius: BorderRadius.circular(10),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        mainAxisSize: MainAxisSize.max,
                                        children: [
                                          Icon(
                                            tabs[i].icon,
                                            size: 16,
                                            color: selected
                                                ? Colors.white
                                                : colors.textSecondary,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              tabs[i].label.toUpperCase(),
                                              textAlign: TextAlign.center,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: GoogleFonts.outfit(
                                                color: selected
                                                    ? Colors.white
                                                    : colors.textSecondary,
                                                fontWeight: selected
                                                    ? FontWeight.w800
                                                    : FontWeight.w600,
                                                fontSize:
                                                    constraints.maxWidth < 460
                                                        ? 11
                                                        : 13,
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (showBadge) _buildReservationSummaryBadge(),
            ],
          );
        },
      ),
    );
  }

  // ── Tab Content ───────────────────────────────────────────────────────────

  Widget _buildTabContent(bool isDark) {
    if (_activeBranchId == null) return _buildNoBranchState();
    return TabBarView(
      controller: _tabController,
      children: [
        _KeepAliveTab(child: _buildOrderList(isDark, upcomingOnly: true)),
        _KeepAliveTab(child: _buildOrderList(isDark, upcomingOnly: false)),
        _KeepAliveTab(child: _buildNewOrderForm(isDark)),
      ],
    );
  }

  Widget _buildNoBranchState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.storefront_outlined, size: 64, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text('No branch selected',
              style: GoogleFonts.outfit(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey[600])),
          const SizedBox(height: 8),
          Text('Select a branch from the top filter to manage bulk orders.',
              style: GoogleFonts.inter(fontSize: 14, color: Colors.grey[500]),
              textAlign: TextAlign.center),
        ],
      ),
    );
  }

  // ── Order List ────────────────────────────────────────────────────────────

  Widget _buildOrderList(bool isDark, {required bool upcomingOnly}) {
    final stream = upcomingOnly ? _upcomingStream : _allOrdersStream;
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          decoration: BoxDecoration(
            color: context.appColors.surface,
            border: Border(bottom: BorderSide(color: context.appColors.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _orderSearchCtrl,
                      onTap: () => TouchKeyboardScope.openFor(
                        context,
                        _orderSearchCtrl,
                        label: 'Search Bulk Orders',
                        onChanged: (v) => setState(() => _orderSearchQuery = v),
                      ),
                      onChanged: (v) => setState(() => _orderSearchQuery = v),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText:
                            'Search event, guest, phone, table, or booking ID...',
                        hintStyle: TextStyle(
                            color: Colors.grey[400], fontSize: 13),
                        prefixIcon: Icon(Icons.search_rounded,
                            size: 18, color: Colors.grey[500]),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_orderSearchQuery.isNotEmpty)
                              IconButton(
                                tooltip: 'Clear search',
                                icon: Icon(Icons.close_rounded,
                                    size: 17, color: Colors.grey[500]),
                                onPressed: () {
                                  _orderSearchCtrl.clear();
                                  setState(() => _orderSearchQuery = '');
                                },
                              ),
                            TouchKeyboardSuffixButton(
                              textController: _orderSearchCtrl,
                              label: 'Search Bulk Orders',
                              onChanged: (v) =>
                                  setState(() => _orderSearchQuery = v),
                            ),
                          ],
                        ),
                        filled: true,
                        fillColor: context.appColors.surfaceSubtle,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide:
                              BorderSide(color: context.appColors.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide:
                              BorderSide(color: context.appColors.border),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Refresh orders & tables',
                    onPressed: () {
                      final branchId = _activeBranchId;
                      if (branchId == null) return;
                      setState(() => _updateStream());
                      _loadTables(branchId);
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
              if (!upcomingOnly) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _BulkOrderListFilter.values.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, idx) {
                      final f = _BulkOrderListFilter.values[idx];
                      final selected = _orderStatusFilter == f;
                      return ChoiceChip(
                        showCheckmark: false,
                        selected: selected,
                        label: Text(f.label),
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            setState(() => _orderStatusFilter = f),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: StreamBuilder<List<BulkOrder>>(
            initialData: _hasLoadedBulkOrders
                ? (upcomingOnly
                    ? (_liveBulkOrders.where((o) => o.isConfirmed).toList()
                      ..sort((a, b) => a.eventDate.compareTo(b.eventDate)))
                    : _liveBulkOrders)
                : (upcomingOnly
                    ? _upcomingReplay?.latestValue
                    : _allOrdersReplay?.latestValue),
            stream: stream,
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: 54, color: Colors.orange[600]),
                        const SizedBox(height: 14),
                        Text(
                          'Could not load bulk orders',
                          style: GoogleFonts.outfit(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          snap.error.toString(),
                          textAlign: TextAlign.center,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: Colors.grey[500],
                          ),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: () {
                            final branchId = _activeBranchId;
                            if (branchId == null) return;
                            setState(() => _updateStream());
                            _loadTables(branchId);
                          },
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                );
              }
              if (snap.connectionState == ConnectionState.waiting &&
                  !snap.hasData) {
                return const Center(
                    child: CircularProgressIndicator(color: Color(0xFF8AB4F8)));
              }
              final rawOrders = snap.data ?? [];
              if (rawOrders.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.event_busy_rounded,
                          size: 64, color: Colors.grey[300]),
                      const SizedBox(height: 16),
                      Text(
                        upcomingOnly
                            ? 'No upcoming confirmed events'
                            : 'No bulk orders yet',
                        style: GoogleFonts.outfit(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Colors.grey[600]),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Create a new event booking using the "New Booking" tab.',
                        style: GoogleFonts.inter(
                            fontSize: 13, color: Colors.grey[500]),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                );
              }

              final orders = _filterBulkOrders(
                rawOrders,
                applyStatusFilter: !upcomingOnly,
              );
              if (orders.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.filter_list_off_rounded,
                            size: 56, color: Colors.grey[400]),
                        const SizedBox(height: 12),
                        Text(
                          'No matching bulk orders',
                          style: GoogleFonts.outfit(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: Colors.grey[600],
                          ),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () {
                            _orderSearchCtrl.clear();
                            setState(() {
                              _orderSearchQuery = '';
                              _orderStatusFilter = _BulkOrderListFilter.all;
                            });
                          },
                          icon: const Icon(Icons.clear_all_rounded, size: 18),
                          label: const Text('Clear Filters'),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: orders.length,
                itemBuilder: (_, i) => _BulkOrderCard(
                  order: orders[i],
                  service: _service,
                  branchId: _activeBranchId!,
                  branchData: _branchData,
                  onEdit: _editOrder,
                  onCancelled: () =>
                      _showSnack('Bulk order cancelled & stock released.'),
                  onError: (e) => _showSnack(e, isError: true),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  List<BulkOrder> _filterBulkOrders(
    List<BulkOrder> source, {
    required bool applyStatusFilter,
  }) {
    final q = _orderSearchQuery.trim().toLowerCase();
    return source.where((o) {
      if (applyStatusFilter) {
        final ok = switch (_orderStatusFilter) {
          _BulkOrderListFilter.all => true,
          _BulkOrderListFilter.confirmed => o.isConfirmed,
          _BulkOrderListFilter.draft => o.isDraft,
          _BulkOrderListFilter.needsReview => o.needsManagerReview,
          _BulkOrderListFilter.fulfilled => o.isFulfilled,
          _BulkOrderListFilter.cancelled => o.isCancelled,
        };
        if (!ok) return false;
      }
      if (q.isEmpty) return true;
      return o.eventName.toLowerCase().contains(q) ||
          o.customerName.toLowerCase().contains(q) ||
          (o.customerPhone?.toLowerCase().contains(q) ?? false) ||
          o.tableDisplayLabel.toLowerCase().contains(q) ||
          o.id.toLowerCase().contains(q) ||
          (o.deliveryAddress?.toLowerCase().contains(q) ?? false);
    }).toList();
  }

  // ── New Order Form ─────────────────────────────────────────────────────────

  Widget _buildNewOrderForm(bool isDark) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 880) {
          return DefaultTabController(
            length: 2,
            child: Column(
              children: [
                TabBar(
                  labelColor: Theme.of(context).colorScheme.primary,
                  unselectedLabelColor: Theme.of(context).hintColor,
                  indicatorColor: Theme.of(context).colorScheme.primary,
                  tabs: [
                    Tab(
                      text: _lineItems.isEmpty
                          ? 'Event Details'
                          : 'Event Details (${_lineItems.length})',
                    ),
                    const Tab(text: 'Menu Picker'),
                  ],
                ),
                const Divider(height: 1),
                Expanded(
                  child: TabBarView(
                    children: [
                      _buildLeftColumn(isDark),
                      _buildMenuPicker(isDark),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Left: Event details + line items
            Expanded(
              flex: 55,
              child: _buildLeftColumn(isDark),
            ),
            const VerticalDivider(width: 1),
            // Right: Menu item picker
            Expanded(
              flex: 45,
              child: _buildMenuPicker(isDark),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLeftColumn(bool isDark) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _fieldLabel('EVENT NAME *'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _eventNameCtrl,
              maxLength: 200,
              onTap: () => TouchKeyboardScope.openFor(
                context,
                _eventNameCtrl,
                label: 'Event Name',
                maxLength: 200,
              ),
              decoration: _inputDeco(
                hint: 'e.g. Birthday Party - Ahmed',
                icon: Icons.celebration_rounded,
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _eventNameCtrl,
                  label: 'Event Name',
                  maxLength: 200,
                ),
              ),
              validator: (v) {
                if (v?.trim().isEmpty ?? true) return 'Required';
                if (v!.trim().length > 200) return 'Maximum 200 characters';
                return null;
              },
              textCapitalization: TextCapitalization.words,
            ),
            const SizedBox(height: 14),

            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('CUSTOMER NAME *'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _customerCtrl,
                        maxLength: 120,
                        onTap: () => TouchKeyboardScope.openFor(
                          context,
                          _customerCtrl,
                          label: 'Customer Name',
                          maxLength: 120,
                        ),
                        decoration: _inputDeco(
                          hint: 'Full name',
                          icon: Icons.person_outline_rounded,
                          suffixIcon: TouchKeyboardSuffixButton(
                            textController: _customerCtrl,
                            label: 'Customer Name',
                            maxLength: 120,
                          ),
                        ),
                        validator: (v) {
                          if (v?.trim().isEmpty ?? true) return 'Required';
                          if (v!.trim().length > 120) {
                            return 'Maximum 120 characters';
                          }
                          return null;
                        },
                        textCapitalization: TextCapitalization.words,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('PHONE *'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _phoneCtrl,
                        maxLength: 30,
                        inputFormatters: _phoneFormatters,
                        onTap: () => TouchKeyboardScope.openFor(
                          context,
                          _phoneCtrl,
                          label: 'Phone',
                          initialSymbols: true,
                          inputFormatters: _phoneFormatters,
                          maxLength: 30,
                        ),
                        decoration: _inputDeco(
                          hint: 'Required',
                          icon: Icons.phone_outlined,
                          suffixIcon: TouchKeyboardSuffixButton(
                            textController: _phoneCtrl,
                            label: 'Phone',
                            initialSymbols: true,
                            inputFormatters: _phoneFormatters,
                            maxLength: 30,
                          ),
                        ),
                        keyboardType: TextInputType.phone,
                        validator: (v) {
                          final trimmed = v?.trim() ?? '';
                          if (trimmed.isEmpty) return 'Required';
                          if (trimmed.length < 3) return 'Min 3 characters';
                          if (trimmed.length > 30) {
                            return 'Maximum 30 characters';
                          }
                          return null;
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            _fieldLabel('EVENT TYPE *'),
            const SizedBox(height: 6),
            _buildFulfillmentTypeSelector(),
            const SizedBox(height: 14),

            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('EVENT DATE *'),
                      const SizedBox(height: 6),
                      InkWell(
                        onTap: _pickDate,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 13),
                          decoration: BoxDecoration(
                            color: Theme.of(context).scaffoldBackgroundColor,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: Theme.of(context).dividerColor),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.calendar_today_rounded,
                                  size: 16, color: Color(0xFF8AB4F8)),
                              const SizedBox(width: 8),
                              Text(
                                _formatDate(_eventDate),
                                style: GoogleFonts.outfit(
                                    fontWeight: FontWeight.w600, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('START TIME *'),
                      const SizedBox(height: 6),
                      InkWell(
                        onTap: _pickTime,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 13),
                          decoration: BoxDecoration(
                            color: Theme.of(context).scaffoldBackgroundColor,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: Theme.of(context).dividerColor),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.schedule_rounded,
                                  size: 16, color: Color(0xFF8AB4F8)),
                              const SizedBox(width: 8),
                              Text(
                                BulkOrder.formatClockTime(_currentEventDateTime()),
                                style: GoogleFonts.outfit(
                                    fontWeight: FontWeight.w600, fontSize: 13),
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
            const SizedBox(height: 12),
            _buildDurationAndWindowCard(),
            const SizedBox(height: 14),

            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('PARTY SIZE *'),
                      const SizedBox(height: 6),
                      _buildPartySizePicker(),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _fieldLabel('ADVANCE DEPOSIT (QAR)'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _depositCtrl,
                        readOnly: _editingOrder?.isConfirmed == true,
                        onTap: _editingOrder?.isConfirmed == true
                            ? null
                            : () => TouchKeyboardScope.openFor(
                                  context,
                                  _depositCtrl,
                                  label: 'Advance Deposit (QAR)',
                                  initialSymbols: true,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                        RegExp(r'^\d+\.?\d{0,2}')),
                                  ],
                                ),
                        decoration: _inputDeco(
                          hint: '0.00',
                          icon: Icons.payments_outlined,
                          suffixIcon: _editingOrder?.isConfirmed == true
                              ? const Icon(Icons.lock_outline_rounded,
                                  size: 16, color: Colors.grey)
                              : TouchKeyboardSuffixButton(
                                  textController: _depositCtrl,
                                  label: 'Advance Deposit (QAR)',
                                  initialSymbols: true,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                        RegExp(r'^\d+\.?\d{0,2}')),
                                  ],
                                ),
                        ),
                        validator: (v) {
                          final raw = v?.trim() ?? '';
                          if (raw.isEmpty) return null;
                          final parsed = double.tryParse(raw);
                          if (parsed == null || !parsed.isFinite || parsed < 0) {
                            return 'Enter a valid amount';
                          }
                          return null;
                        },
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'^\d+\.?\d{0,2}')),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            _fieldLabel(_fulfillmentType == BulkOrderFulfillmentType.dineInEvent
                ? 'TABLES (LIVE AVAILABILITY · OPTIONAL)'
                : 'VENUE TABLES'),
            const SizedBox(height: 6),
            _buildTableDropdown(isDark),
            const SizedBox(height: 14),

            _fieldLabel('NOTES'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _notesCtrl,
              onTap: () => TouchKeyboardScope.openFor(
                context,
                _notesCtrl,
                label: 'Notes',
                maxLength: 300,
              ),
              decoration: _inputDeco(
                hint: 'Special requests, dietary needs, setup notes...',
                icon: Icons.notes_rounded,
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _notesCtrl,
                  label: 'Notes',
                  maxLength: 300,
                ),
              ),
              maxLines: 2,
              maxLength: 300,
            ),
            const SizedBox(height: 16),

            // Line items summary
            if (_lineItems.isNotEmpty) ...[
              _buildLineItemsSummary(isDark),
              const SizedBox(height: 16),
            ],

            // Ingredient preview
            if (_isLoadingPreview)
              const LinearProgressIndicator(color: Colors.amber)
            else if (_previewReservations.isNotEmpty)
              _buildIngredientPreview(isDark),

            const SizedBox(height: 20),

            Row(
              children: [
                if (_editingOrder != null) ...[
                  Expanded(
                    child: SizedBox(
                      height: 52,
                      child: OutlinedButton.icon(
                        onPressed: _isSubmitting ? null : _resetForm,
                        icon: const Icon(Icons.close_rounded, size: 18),
                        label: Text(
                          'Cancel Edit',
                          style: GoogleFonts.outfit(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ] else ...[
                  Expanded(
                    child: SizedBox(
                      height: 52,
                      child: OutlinedButton.icon(
                        onPressed: _isSubmitting
                            ? null
                            : () => _submitOrder(saveAsDraft: true),
                        icon: const Icon(Icons.save_outlined, size: 18),
                        label: Text(
                          'Save Draft',
                          style: GoogleFonts.outfit(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  flex: 2,
                  child: SizedBox(
                    height: 52,
                    child: ElevatedButton.icon(
                      onPressed: _isSubmitting ? null : () => _submitOrder(),
                      icon: _isSubmitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.check_circle_rounded, size: 20),
                      label: Text(
                        _isSubmitting
                            ? (_editingOrder != null
                                ? 'Saving...'
                                : 'Confirming...')
                            : (_editingOrder?.isConfirmationFailed == true
                                ? 'Retry Confirmation'
                                : _editingOrder?.isDraft == true
                                    ? 'Confirm Event Booking'
                                    : _editingOrder != null
                                        ? 'Update Event Booking'
                                        : 'Confirm Event Booking'),
                        style: GoogleFonts.outfit(
                            fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF8AB4F8),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor:
                            const Color(0xFF8AB4F8).withValues(alpha: 0.5),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        elevation: 2,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLineItemsSummary(bool isDark) {
    final total = _lineItems.fold<double>(0, (s, i) => s + i.subtotal);
    return Container(
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.04) : Colors.grey[50],
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Icon(Icons.restaurant_menu_rounded,
                    size: 16, color: const Color(0xFF8AB4F8)),
                const SizedBox(width: 8),
                Text(
                  'Selected Items (${_lineItems.length})',
                  style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: Theme.of(context).textTheme.bodyLarge?.color),
                ),
                const Spacer(),
                Text(
                  'Total: ${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                  style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: const Color(0xFF8AB4F8)),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _lineItems.length,
            itemBuilder: (_, i) {
              final item = _lineItems[i];
              return ListTile(
                dense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor:
                      const Color(0xFF8AB4F8).withValues(alpha: 0.1),
                  child: Text(
                    '${item.quantity}',
                    style: GoogleFonts.outfit(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF8AB4F8)),
                  ),
                ),
                title: Text(item.menuItemName,
                    style: GoogleFonts.outfit(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                subtitle: (item.categoryName.isNotEmpty ||
                        (item.notes?.trim().isNotEmpty ?? false))
                    ? Text(
                        [
                          if (item.categoryName.isNotEmpty) item.categoryName,
                          if (item.notes?.trim().isNotEmpty ?? false)
                            'Note: ${item.notes!.trim()}',
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                            fontSize: 11, color: Colors.grey[500]),
                      )
                    : null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${AppConstants.currencySymbol}${item.subtotal.toStringAsFixed(2)}',
                      style: GoogleFonts.outfit(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Colors.deepPurple[700]),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Edit quantity & kitchen notes',
                      icon: const Icon(Icons.edit_outlined,
                          color: Color(0xFF8AB4F8), size: 18),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () => _openMenuLineDialog(
                        id: item.menuItemId,
                        name: item.menuItemName,
                        price: item.unitPrice,
                        category: item.categoryName,
                        recipeId: item.recipeId ?? '',
                        existing: item,
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Remove item',
                      icon: const Icon(Icons.remove_circle_outline_rounded,
                          color: Colors.red, size: 18),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () {
                        setState(() => _lineItems.removeAt(i));
                        _refreshIngredientPreview();
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildIngredientPreview(bool isDark) {
    final immediate = _previewReservations.where((r) => !r.isDeferred).toList();
    final deferred = _previewReservations.where((r) => r.isDeferred).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Immediate reservations (locked now)
        if (immediate.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(children: [
                    const Icon(Icons.lock_rounded,
                        size: 16, color: Colors.amber),
                    const SizedBox(width: 8),
                    Text('Immediate Reservations (${immediate.length})',
                        style: GoogleFonts.outfit(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: Colors.amber[800])),
                    const Spacer(),
                    Text('Locked in stock now',
                        style: GoogleFonts.inter(
                            fontSize: 10, color: Colors.amber[600])),
                  ]),
                ),
                const Divider(height: 1, color: Colors.amber),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: immediate.map((r) {
                      final ing = _previewIngredientModels[r.ingredientId];
                      Color chipBg = Colors.amber.withValues(alpha: 0.1);
                      Color borderCol = Colors.amber.withValues(alpha: 0.3);
                      Color textCol = Colors.amber[900]!;
                      Color iconCol = Colors.amber[700]!;
                      IconData icon = Icons.inventory_2_outlined;
                      String statusSuffix = '';

                      if (ing != null) {
                        final available = ing.getAvailable(_activeBranchId!);
                        final minThreshold =
                            ing.getMinThreshold(_activeBranchId!);
                        final double short = r.totalQty - available;

                        if (short > 0.0001) {
                          chipBg = Colors.red.withValues(alpha: 0.1);
                          borderCol = Colors.red.withValues(alpha: 0.3);
                          textCol = Colors.red[900]!;
                          iconCol = Colors.red[700]!;
                          icon = Icons.error_outline_rounded;
                          statusSuffix =
                              ' · Short: ${short.toStringAsFixed(1)} ${r.unit}';
                        } else if (available - r.totalQty <= minThreshold) {
                          chipBg = Colors.orange.withValues(alpha: 0.1);
                          borderCol = Colors.orange.withValues(alpha: 0.3);
                          textCol = Colors.orange[900]!;
                          iconCol = Colors.orange[700]!;
                          icon = Icons.warning_amber_rounded;
                          statusSuffix = ' · Low Stock';
                        } else {
                          chipBg = Colors.green.withValues(alpha: 0.1);
                          borderCol = Colors.green.withValues(alpha: 0.3);
                          textCol = Colors.green[900]!;
                          iconCol = Colors.green[700]!;
                          icon = Icons.check_circle_outline_rounded;
                          statusSuffix = ' · OK';
                        }
                      }

                      return Chip(
                        avatar: Icon(icon, size: 14, color: iconCol),
                        label: Text(
                          '${r.ingredientName} · ${r.totalQty.toStringAsFixed(2)} ${r.unit}$statusSuffix',
                          style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: textCol),
                        ),
                        backgroundColor: chipBg,
                        side: BorderSide(color: borderCol),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),

        // Deferred perishable reservations (procure later)
        if (deferred.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: Colors.blue.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(children: [
                    const Icon(Icons.schedule_rounded,
                        size: 16, color: Colors.blue),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(
                      'Perishable — Procurement Schedule (${deferred.length})',
                      style: GoogleFonts.outfit(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: Colors.blue[800]),
                    )),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'These perishable ingredients will NOT be locked now to prevent spoilage. '
                    'Procurement reminders will be shown before the event.',
                    style: GoogleFonts.inter(
                        fontSize: 11, color: Colors.blue[600], height: 1.4),
                  ),
                ),
                const SizedBox(height: 8),
                const Divider(height: 1, color: Colors.blue),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: deferred.map((r) {
                      final ing = _previewIngredientModels[r.ingredientId];
                      Color chipBg = Colors.blue.withValues(alpha: 0.1);
                      Color borderCol = Colors.blue.withValues(alpha: 0.3);
                      Color textCol = Colors.blue[900]!;
                      IconData icon = Icons.eco_rounded;
                      String statusSuffix = '';

                      if (ing != null) {
                        final available = ing.getAvailable(_activeBranchId!);
                        if (available <= 0) {
                          statusSuffix = ' · Out of Stock';
                        } else if (available < r.totalQty) {
                          statusSuffix = ' · Low Stock';
                        } else {
                          statusSuffix = ' · Stock OK';
                        }
                      }

                      return Chip(
                        avatar: Icon(icon, size: 14, color: Colors.blue),
                        label: Text(
                          '${r.ingredientName} · ${r.totalQty.toStringAsFixed(2)} ${r.unit}$statusSuffix · ${r.procurementLabel}',
                          style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: textCol),
                        ),
                        backgroundColor: chipBg,
                        side: BorderSide(color: borderCol),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ── Menu Item Picker (Right Column) ──────────────────────────────────────

  Widget _buildMenuPicker(bool isDark) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: _menuSearchCtrl,
            onTap: () => TouchKeyboardScope.openFor(
              context,
              _menuSearchCtrl,
              label: 'Search Menu Items',
              onChanged: (v) =>
                  setState(() => _menuSearchQuery = v.toLowerCase()),
            ),
            onChanged: (v) =>
                setState(() => _menuSearchQuery = v.toLowerCase()),
            decoration: InputDecoration(
              hintText: 'Search menu items...',
              hintStyle: TextStyle(color: Colors.grey[400], fontSize: 13),
              prefixIcon: Icon(Icons.search, color: Colors.grey[400], size: 18),
              suffixIcon: _menuSearchQuery.isNotEmpty
                  ? IconButton(
                      icon:
                          Icon(Icons.close, color: Colors.grey[400], size: 16),
                      onPressed: () {
                        _menuSearchCtrl.clear();
                        setState(() => _menuSearchQuery = '');
                      },
                    )
                  : TouchKeyboardSuffixButton(
                      textController: _menuSearchCtrl,
                      label: 'Search Menu Items',
                      onChanged: (v) =>
                          setState(() => _menuSearchQuery = v.toLowerCase()),
                    ),
              filled: true,
              fillColor: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.grey[100],
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Theme.of(context).dividerColor),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide:
                    const BorderSide(color: Color(0xFF8AB4F8), width: 1.5),
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 0),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            initialData: _menuReplay?.latestValue,
            stream: _menuStream,
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: 44, color: Colors.orange[600]),
                        const SizedBox(height: 12),
                        Text(
                          'Could not load menu items',
                          style: GoogleFonts.outfit(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          snap.error.toString(),
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: Colors.grey[500],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
              if (snap.connectionState == ConnectionState.waiting &&
                  !snap.hasData) {
                return const Center(
                    child: CircularProgressIndicator(color: Color(0xFF8AB4F8)));
              }
              final docs = snap.data?.docs ?? [];
              final filtered = docs.where((d) {
                final data = d.data();
                final activeRaw = data['isActive'] ?? data['isAvailable'];
                final isActive = activeRaw is bool
                    ? activeRaw
                    : activeRaw == null ||
                        activeRaw.toString().trim().toLowerCase() != 'false';
                if (!isActive) return false;
                final name = (data['name'] ?? data['itemName'] ?? '')
                    .toString()
                    .toLowerCase();
                final cat = (data['category'] ?? data['categoryName'] ?? '')
                    .toString()
                    .toLowerCase();
                return _menuSearchQuery.isEmpty ||
                    name.contains(_menuSearchQuery) ||
                    cat.contains(_menuSearchQuery);
              }).toList();

              if (filtered.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.dinner_dining_rounded,
                          size: 48, color: Colors.grey[300]),
                      const SizedBox(height: 12),
                      Text('No items found',
                          style: GoogleFonts.outfit(
                              fontSize: 15, color: Colors.grey[500])),
                    ],
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: filtered.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  final d = filtered[i];
                  final data = d.data();
                  final name =
                      (data['name'] ?? data['itemName'] ?? 'Item').toString();
                  final price = data['price'] is num
                      ? (data['price'] as num).toDouble()
                      : double.tryParse(data['price']?.toString() ?? '') ?? 0.0;
                  final cat = (data['category'] ?? data['categoryName'] ?? '')
                      .toString();
                  final recipeId = (data['recipeId'] ?? '').toString().trim();

                  final existingIdx =
                      _lineItems.indexWhere((li) => li.menuItemId == d.id);
                  final existing =
                      existingIdx >= 0 ? _lineItems[existingIdx] : null;

                  return _MenuPickerTile(
                    id: d.id,
                    name: name,
                    price: price,
                    category: cat,
                    recipeId: recipeId,
                    existingQty: existing?.quantity ?? 0,
                    isDark: isDark,
                    onEditQuantityAndNotes: () => _openMenuLineDialog(
                      id: d.id,
                      name: name,
                      price: price,
                      category: cat,
                      recipeId: recipeId,
                      existing: existing,
                    ),
                    onAdd: (qty) {
                      setState(() {
                        if (existingIdx >= 0) {
                          _lineItems[existingIdx] = BulkOrderLineItem(
                            lineId: existing?.lineId,
                            menuItemId: d.id,
                            menuItemName: name,
                            categoryName: cat,
                            recipeId: recipeId.isEmpty ? null : recipeId,
                            quantity: qty,
                            unitPrice: price,
                            notes: existing?.notes,
                          );
                        } else {
                          _lineItems.add(BulkOrderLineItem(
                            menuItemId: d.id,
                            menuItemName: name,
                            categoryName: cat,
                            recipeId: recipeId.isEmpty ? null : recipeId,
                            quantity: qty,
                            unitPrice: price,
                          ));
                        }
                      });
                      _refreshIngredientPreview();
                    },
                    onRemove: () {
                      setState(() => _lineItems
                          .removeWhere((li) => li.menuItemId == d.id));
                      _refreshIngredientPreview();
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  Future<void> _openMenuLineDialog({
    required String id,
    required String name,
    required double price,
    required String category,
    required String recipeId,
    BulkOrderLineItem? existing,
  }) async {
    final result = await showBulkOrderDialog(
      context,
      productId: id,
      productName: name,
      price: price,
      categoryName: category.isEmpty ? null : category,
      initialQuantity: existing?.quantity ?? 1,
      initialNotes: existing?.notes ?? '',
      maxQuantity: 999,
      confirmButtonLabel: existing != null ? 'Update Item' : 'Add to Event',
    );
    if (result == null || !mounted) return;
    setState(() {
      final idx = _lineItems.indexWhere((li) => li.menuItemId == id);
      final updated = BulkOrderLineItem(
        lineId: existing?.lineId,
        menuItemId: id,
        menuItemName: name,
        categoryName: category,
        recipeId: recipeId.isEmpty ? null : recipeId,
        quantity: result.quantity,
        unitPrice: price,
        notes: result.notes.isEmpty ? null : result.notes,
      );
      if (idx >= 0) {
        _lineItems[idx] = updated;
      } else {
        _lineItems.add(updated);
      }
    });
    await _refreshIngredientPreview();
  }

  Future<void> _pickPartySizeWithNumpad() async {
    final nextSize = await showDialog<int>(
      context: context,
      builder: (_) => _PartySizeNumpadDialog(initialSize: _partySize),
    );
    if (nextSize != null && mounted) {
      setState(() => _partySize = nextSize);
    }
  }

  Widget _buildPartySizePicker() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          Icon(Icons.groups_rounded, size: 16, color: Colors.grey[500]),
          const SizedBox(width: 8),
          Expanded(
            child: InkWell(
              onTap: _pickPartySizeWithNumpad,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        '$_partySize guests',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                            fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.dialpad_rounded,
                        size: 13, color: Colors.grey[500]),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _SmallBtn(
            icon: Icons.remove_rounded,
            onTap: _partySize > 1 ? () => setState(() => _partySize--) : null,
            color: Colors.red,
          ),
          const SizedBox(width: 6),
          _SmallBtn(
            icon: Icons.add_rounded,
            onTap: _partySize < 500 ? () => setState(() => _partySize++) : null,
            color: Colors.green,
          ),
        ],
      ),
    );
  }

  DateTime _currentEventDateTime() => TimeUtils.restaurantDateTime(
        _eventDate.year,
        _eventDate.month,
        _eventDate.day,
        _eventTime.hour,
        _eventTime.minute,
      );

  DateTime _currentEventEndTime() =>
      _currentEventDateTime().add(Duration(minutes: _eventDurationMinutes));

  BulkOrderTableConflictReport _evaluateLiveConflicts({
    List<String>? overrideTableIds,
  }) {
    return BulkOrderService.evaluateTableConflicts(
      branchTables: _availableTables,
      reservations: _liveReservations,
      bulkOrders: _liveBulkOrders,
      selectedTableIds: overrideTableIds ?? _selectedTableIds,
      eventDate: _currentEventDateTime(),
      eventDurationMinutes: _eventDurationMinutes,
      setupBufferMinutes: _setupBufferMinutes,
      partySize: _partySize,
      excludeOrderId: _editingOrder?.id ?? _pendingDraftOrderId,
    );
  }

  int _selectedSeatsTotal() {
    var total = 0;
    for (final tid in _selectedTableIds) {
      final raw = _availableTables[tid];
      if (raw is Map) {
        total += TableDataUtils.parseSeats(
              raw['seats'] ?? raw['capacity'] ?? raw['seatCount'],
            ) ??
            0;
      }
    }
    return total;
  }

  Widget _buildFulfillmentTypeSelector() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: BulkOrderFulfillmentType.values.map((type) {
        final selected = _fulfillmentType == type;
        final icon = type == BulkOrderFulfillmentType.dineInEvent
            ? Icons.table_restaurant_rounded
            : type == BulkOrderFulfillmentType.pickup
                ? Icons.shopping_bag_outlined
                : Icons.local_shipping_outlined;
        return ChoiceChip(
          selected: selected,
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15),
              const SizedBox(width: 6),
              Text(type.displayLabel),
            ],
          ),
          onSelected: (_) {
            setState(() {
              _fulfillmentType = type;
              if (type != BulkOrderFulfillmentType.dineInEvent) {
                _selectedTableIds = [];
                _selectedTableNames = [];
              }
            });
          },
        );
      }).toList(),
    );
  }

  Widget _buildDurationAndWindowCard() {
    final start = _currentEventDateTime();
    final end = _currentEventEndTime();
    final isPast = start.isBefore(TimeUtils.nowQatar());
    final durationOptions = <int, String>{
      60: '1 hr',
      90: '1.5 hrs',
      120: '2 hrs',
      180: '3 hrs',
      240: '4 hrs',
      300: '5 hrs',
      360: '6 hrs',
    };
    final bufferOptions = <int, String>{
      0: 'No setup buffer',
      30: '+30m setup before',
      60: '+1h setup before',
      90: '+1.5h setup before',
    };
    final bufferStart = start.subtract(Duration(minutes: _setupBufferMinutes));

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isPast
            ? Colors.red.withValues(alpha: 0.08)
            : const Color(0xFF8AB4F8).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isPast
              ? Colors.red.withValues(alpha: 0.4)
              : const Color(0xFF8AB4F8).withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isPast ? Icons.error_outline_rounded : Icons.event_available_rounded,
                size: 16,
                color: isPast ? Colors.red : const Color(0xFF8AB4F8),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isPast
                      ? 'Selected time (${BulkOrder.formatClockTime(start)}) has already passed.'
                      : 'Event Window: ${_formatDate(start)} · ${BulkOrder.formatClockTime(start)} – ${BulkOrder.formatClockTime(end)}'
                          '${_setupBufferMinutes > 0 ? ' (table blocked from ${BulkOrder.formatClockTime(bufferStart)})' : ''}',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isPast ? Colors.red[700] : null,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Duration:',
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.grey[600],
                ),
              ),
              ...durationOptions.entries.map((opt) {
                final active = _eventDurationMinutes == opt.key;
                return ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(opt.value, style: const TextStyle(fontSize: 11)),
                  selected: active,
                  onSelected: (_) => _onDurationChanged(opt.key),
                );
              }),
              if (_fulfillmentType == BulkOrderFulfillmentType.dineInEvent)
                DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    value: bufferOptions.containsKey(_setupBufferMinutes)
                        ? _setupBufferMinutes
                        : 0,
                    isDense: true,
                    style: GoogleFonts.inter(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).textTheme.bodyMedium?.color,
                    ),
                    items: bufferOptions.entries
                        .map((b) => DropdownMenuItem<int>(
                              value: b.key,
                              child: Text(b.value),
                            ))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) _onBufferChanged(val);
                    },
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _onDurationChanged(int minutes) async {
    setState(() => _eventDurationMinutes = minutes);
    await _checkAndPromptIfSelectedConflicts();
  }

  Future<void> _onBufferChanged(int minutes) async {
    setState(() => _setupBufferMinutes = minutes);
    await _checkAndPromptIfSelectedConflicts();
  }

  Future<void> _checkAndPromptIfSelectedConflicts() async {
    if (_fulfillmentType != BulkOrderFulfillmentType.dineInEvent ||
        _selectedTableIds.isEmpty) {
      return;
    }
    final report = _evaluateLiveConflicts();
    if (report.hasConflict && mounted) {
      await _showTableConflictDialog(report);
    }
  }

  Future<bool?> _showTableConflictDialog(
    BulkOrderTableConflictReport report, {
    String? focusTableId,
    bool forSubmit = false,
    String? extraMessage,
  }) async {
    final start = _currentEventDateTime();
    final end = _currentEventEndTime();
    final displayedConflicts = focusTableId == null
        ? report.conflicts
        : (report.conflictsByTableId[focusTableId] ?? report.conflicts);

    final action = await showDialog<dynamic>(
      context: context,
      barrierDismissible: !forSubmit,
      builder: (ctx) {
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.event_busy_rounded,
                    color: Colors.red, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Table Booking Overlap',
                      style: GoogleFonts.outfit(
                        fontWeight: FontWeight.bold,
                        fontSize: 18,
                      ),
                    ),
                    Text(
                      '${_formatDate(start)} · ${BulkOrder.formatClockTime(start)} – ${BulkOrder.formatClockTime(end)}',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (extraMessage != null && extraMessage.trim().isNotEmpty) ...[
                    Text(
                      extraMessage,
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        color: Colors.red[700],
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  ...displayedConflicts.map(
                    (c) => Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: Colors.red.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.warning_amber_rounded,
                              size: 18, color: Colors.red),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              c.summary,
                              style: GoogleFonts.inter(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (report.combinedSuggestion != null ||
                      report.freeTableSuggestions.isNotEmpty) ...[
                    Text(
                      'Available Free Tables for This Slot:',
                      style: GoogleFonts.outfit(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (report.combinedSuggestion != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(
                                color: Colors.green.withValues(alpha: 0.45)),
                          ),
                          tileColor: Colors.green.withValues(alpha: 0.07),
                          leading: const Icon(Icons.auto_awesome_rounded,
                              color: Colors.green, size: 18),
                          title: Text(
                            'Auto-Combine: ${report.combinedSuggestion!.label}',
                            style: GoogleFonts.inter(
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                          ),
                          subtitle: Text(
                            'Covers $_partySize guests with zero conflicts',
                            style: GoogleFonts.inter(fontSize: 11),
                          ),
                          trailing: FilledButton(
                            onPressed: () =>
                                Navigator.pop(ctx, report.combinedSuggestion),
                            child: const Text('Use Combo'),
                          ),
                        ),
                      ),
                    ...report.freeTableSuggestions.take(5).map((s) {
                      final fits = s.totalSeats == 0 || s.totalSeats >= _partySize;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(
                                color: Theme.of(ctx).dividerColor),
                          ),
                          leading: Icon(
                            Icons.table_bar_rounded,
                            size: 18,
                            color: fits ? Colors.green[700] : Colors.orange[700],
                          ),
                          title: Text(
                            s.label,
                            style: GoogleFonts.inter(
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                          subtitle: !fits
                              ? Text(
                                  'Smaller than $_partySize guests (you can add multiple tables)',
                                  style: GoogleFonts.inter(fontSize: 11),
                                )
                              : null,
                          trailing: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx, s),
                            child: const Text('Switch'),
                          ),
                        ),
                      );
                    }),
                  ] else
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'No free tables are available for this exact time slot. Change the time/date or proceed without locking a table.',
                        style: GoogleFonts.inter(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            OverflowBar(
              spacing: 8,
              overflowSpacing: 6,
              alignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'change_time'),
                  child: const Text('Change Time'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'clear_table'),
                  child: const Text('Proceed Without Table'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, 'cancel'),
                  child: const Text('Close'),
                ),
              ],
            ),
          ],
        );
      },
    );

    if (!mounted) return false;
    if (action is BulkOrderTableSuggestion) {
      setState(() {
        _selectedTableIds = List<String>.from(action.tableIds);
        _selectedTableNames = List<String>.from(action.tableNames);
      });
      return true;
    }
    if (action == 'clear_table') {
      setState(() {
        _selectedTableIds = [];
        _selectedTableNames = [];
      });
      return true;
    }
    if (action == 'change_time') {
      await _pickTime();
      return false;
    }
    return false;
  }

  Future<void> _pickDispatchTime() async {
    final fallbackHour = (_eventTime.hour - 1 + 24) % 24;
    final picked = await showTimePicker(
      context: context,
      initialTime: _dispatchTime ?? TimeOfDay(hour: fallbackHour, minute: _eventTime.minute),
    );
    if (picked != null && mounted) {
      setState(() => _dispatchTime = picked);
    }
  }

  Widget _buildTableDropdown(bool isDark) {
    if (_fulfillmentType == BulkOrderFulfillmentType.pickup) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.grey.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Row(
          children: [
            Icon(Icons.shopping_bag_outlined, size: 16, color: Colors.grey[600]),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Self-Pickup: dining table reservation is skipped.',
                style: GoogleFonts.inter(fontSize: 12, color: Colors.grey[600]),
              ),
            ),
          ],
        ),
      );
    }
    if (_fulfillmentType == BulkOrderFulfillmentType.cateringDelivery) {
      final dispatchLabel = _dispatchTime == null
          ? 'Set dispatch time (optional)'
          : BulkOrder.formatClockTime(TimeUtils.restaurantDateTime(
              _eventDate.year,
              _eventDate.month,
              _eventDate.day,
              _dispatchTime!.hour,
              _dispatchTime!.minute,
            ));
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.local_shipping_outlined,
                    size: 16, color: Color(0xFF8AB4F8)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Catering / Delivery Details (dining tables skipped)',
                    style: GoogleFonts.inter(
                        fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _deliveryAddressCtrl,
              maxLength: 1000,
              maxLines: 2,
              onTap: () => TouchKeyboardScope.openFor(
                context,
                _deliveryAddressCtrl,
                label: 'Delivery Address',
                maxLength: 1000,
              ),
              decoration: _inputDeco(
                hint: 'Delivery address / venue drop-off *',
                icon: Icons.location_on_outlined,
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _deliveryAddressCtrl,
                  label: 'Delivery Address',
                  maxLength: 1000,
                ),
              ),
              validator: (v) {
                if (_fulfillmentType ==
                        BulkOrderFulfillmentType.cateringDelivery &&
                    (v?.trim().isEmpty ?? true)) {
                  return 'Delivery address is required for catering/delivery';
                }
                return null;
              },
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _deliveryPhoneCtrl,
                    maxLength: 30,
                    inputFormatters: _phoneFormatters,
                    keyboardType: TextInputType.phone,
                    onTap: () => TouchKeyboardScope.openFor(
                      context,
                      _deliveryPhoneCtrl,
                      label: 'Receiver Phone',
                      initialSymbols: true,
                      inputFormatters: _phoneFormatters,
                      maxLength: 30,
                    ),
                    decoration: _inputDeco(
                      hint: 'Receiver phone (defaults to main phone)',
                      icon: Icons.phone_forwarded_outlined,
                      suffixIcon: TouchKeyboardSuffixButton(
                        textController: _deliveryPhoneCtrl,
                        label: 'Receiver Phone',
                        initialSymbols: true,
                        inputFormatters: _phoneFormatters,
                        maxLength: 30,
                      ),
                    ),
                    validator: (v) {
                      final trimmed = v?.trim() ?? '';
                      if (trimmed.isNotEmpty && trimmed.length < 3) {
                        return 'Min 3 characters';
                      }
                      if (trimmed.length > 30) return 'Max 30 characters';
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: _pickDispatchTime,
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 13),
                      decoration: BoxDecoration(
                        color: Theme.of(context).scaffoldBackgroundColor,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: Theme.of(context).dividerColor),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.departure_board_rounded,
                              size: 16, color: Color(0xFF8AB4F8)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              dispatchLabel,
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (_dispatchTime != null)
                            IconButton(
                              tooltip: 'Clear dispatch time',
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 24,
                                minHeight: 24,
                              ),
                              onPressed: () =>
                                  setState(() => _dispatchTime = null),
                              icon: const Icon(Icons.close, size: 15),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _driverNotesCtrl,
              maxLength: 300,
              onTap: () => TouchKeyboardScope.openFor(
                context,
                _driverNotesCtrl,
                label: 'Driver / Setup Instructions',
                maxLength: 300,
              ),
              decoration: _inputDeco(
                hint: 'Driver / setup drop-off instructions (optional)',
                icon: Icons.directions_car_outlined,
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _driverNotesCtrl,
                  label: 'Driver / Setup Instructions',
                  maxLength: 300,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (_isLoadingTables) {
      return const LinearProgressIndicator(color: Color(0xFF8AB4F8));
    }
    if (_availableTables.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.grey.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Text(
          'No tables configured – event venue to be confirmed separately.',
          style: GoogleFonts.inter(fontSize: 12, color: Colors.grey[500]),
        ),
      );
    }

    final entries = _availableTables.entries
        .where((e) => e.value is Map)
        .map((e) => MapEntry(
              e.key,
              Map<String, dynamic>.from(e.value as Map),
            ))
        .toList()
      ..sort((a, b) => (a.value['name'] ?? a.key)
          .toString()
          .compareTo((b.value['name'] ?? b.key).toString()));

    final report = _evaluateLiveConflicts();
    final selectedSeats = _selectedSeatsTotal();
    final seatsShort = _selectedTableIds.isNotEmpty &&
        selectedSeats > 0 &&
        selectedSeats < _partySize;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: report.hasConflict
              ? Colors.red.withValues(alpha: 0.6)
              : Theme.of(context).dividerColor,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _selectedTableIds.isEmpty
                      ? 'Tap free tables below (multi-table supported)'
                      : 'Selected (${_selectedTableIds.length}): ${_selectedTableNames.join(' + ')}'
                          '${selectedSeats > 0 ? ' · $selectedSeats/$_partySize seats' : ''}',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: report.hasConflict
                        ? Colors.red[700]
                        : seatsShort
                            ? Colors.orange[800]
                            : null,
                  ),
                ),
              ),
              if (report.freeTableSuggestions.isNotEmpty ||
                  report.combinedSuggestion != null)
                TextButton.icon(
                  onPressed: () {
                    final best = report.combinedSuggestion ??
                        report.freeTableSuggestions.first;
                    setState(() {
                      _selectedTableIds = List<String>.from(best.tableIds);
                      _selectedTableNames = List<String>.from(best.tableNames);
                    });
                  },
                  icon: const Icon(Icons.auto_fix_high_rounded, size: 14),
                  label: const Text('Auto-pick', style: TextStyle(fontSize: 11.5)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              if (_selectedTableIds.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() {
                    _selectedTableIds = [];
                    _selectedTableNames = [];
                  }),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: const Text('Clear', style: TextStyle(fontSize: 11.5)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: entries.map((e) {
              final tid = e.key;
              final name = e.value['name']?.toString() ?? 'Table $tid';
              final seats = TableDataUtils.parseSeats(
                e.value['seats'] ?? e.value['capacity'] ?? e.value['seatCount'],
              );
              final isSelected = _selectedTableIds.contains(tid);
              final tableConflicts = report.conflictsByTableId[tid] ?? const [];
              final hasConflict = tableConflicts.isNotEmpty;
              final firstConflict =
                  tableConflicts.isNotEmpty ? tableConflicts.first : null;

              final bgColor = isSelected
                  ? (hasConflict
                      ? Colors.red.withValues(alpha: 0.14)
                      : const Color(0xFF8AB4F8).withValues(alpha: 0.18))
                  : (hasConflict
                      ? Colors.orange.withValues(alpha: 0.08)
                      : Colors.green.withValues(alpha: 0.07));
              final borderColor = isSelected
                  ? (hasConflict ? Colors.red : const Color(0xFF8AB4F8))
                  : (hasConflict
                      ? Colors.orange.withValues(alpha: 0.45)
                      : Colors.green.withValues(alpha: 0.35));

              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () async {
                  if (isSelected) {
                    final idx = _selectedTableIds.indexOf(tid);
                    setState(() {
                      if (idx >= 0) {
                        _selectedTableIds.removeAt(idx);
                        if (idx < _selectedTableNames.length) {
                          _selectedTableNames.removeAt(idx);
                        }
                      }
                    });
                    return;
                  }
                  if (hasConflict) {
                    await _showTableConflictDialog(
                      report,
                      focusTableId: tid,
                    );
                    return;
                  }
                  setState(() {
                    _selectedTableIds.add(tid);
                    _selectedTableNames.add(name);
                  });
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: borderColor,
                      width: isSelected ? 1.6 : 1.0,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isSelected
                            ? (hasConflict
                                ? Icons.warning_amber_rounded
                                : Icons.check_circle_rounded)
                            : (hasConflict
                                ? Icons.event_busy_rounded
                                : Icons.table_bar_rounded),
                        size: 14,
                        color: hasConflict
                            ? (isSelected ? Colors.red : Colors.orange[800])
                            : (isSelected
                                ? const Color(0xFF8AB4F8)
                                : Colors.green[700]),
                      ),
                      const SizedBox(width: 6),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$name${seats != null ? ' ($seats)' : ''}',
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (firstConflict != null)
                            Text(
                              firstConflict.sourceType == 'table_status'
                                  ? firstConflict.sourceLabel
                                  : 'Overlap ${firstConflict.windowDisplay}',
                              style: GoogleFonts.inter(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: isSelected
                                    ? Colors.red[700]
                                    : Colors.orange[800],
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
          if (report.hasConflict) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded,
                      color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      report.conflicts.first.summary,
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.red[800],
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _showTableConflictDialog(report),
                    child: const Text('Resolve'),
                  ),
                ],
              ),
            ),
          ] else if (seatsShort) ...[
            const SizedBox(height: 8),
            Text(
              'Selected capacity ($selectedSeats seats) is less than party size ($_partySize guests). Tap another free table to combine.',
              style: GoogleFonts.inter(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.orange[800],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _fieldLabel(String text) => Text(
        text,
        style: GoogleFonts.inter(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Colors.grey[500],
          letterSpacing: 0.6,
        ),
      );

  InputDecoration _inputDeco({
    required String hint,
    required IconData icon,
    Widget? suffixIcon,
  }) =>
      InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey[400], fontSize: 13),
        prefixIcon: Icon(icon, size: 16, color: Colors.grey[500]),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: Theme.of(context).scaffoldBackgroundColor,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.grey[200]!)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Theme.of(context).dividerColor)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF8AB4F8), width: 1.5)),
        errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Colors.red)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      );

  Future<void> _pickDate() async {
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    final lastDate = now.add(const Duration(days: 365 * 2));
    var initial = _eventDate.isBefore(today) ? today : _eventDate;
    if (initial.isAfter(lastDate)) initial = lastDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: lastDate,
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context)
              .colorScheme
              .copyWith(primary: const Color(0xFF8AB4F8)),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() => _eventDate = TimeUtils.restaurantDateTime(
            picked.year,
            picked.month,
            picked.day,
            _eventTime.hour,
            _eventTime.minute,
          ));
      await _checkAndPromptIfSelectedConflicts();
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _eventTime,
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context)
              .colorScheme
              .copyWith(primary: const Color(0xFF8AB4F8)),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() => _eventTime = picked);
      await _checkAndPromptIfSelectedConflicts();
    }
  }

  String _formatDate(DateTime d) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[d.month]} ${d.day}, ${d.year}';
  }
}

// ── Bulk Order Card ────────────────────────────────────────────────────────────

class _BulkOrderCard extends StatefulWidget {
  final BulkOrder order;
  final BulkOrderService service;
  final String branchId;
  final Map<String, dynamic>? branchData;
  final void Function(BulkOrder) onEdit;
  final VoidCallback onCancelled;
  final void Function(String) onError;

  const _BulkOrderCard({
    required this.order,
    required this.service,
    required this.branchId,
    this.branchData,
    required this.onEdit,
    required this.onCancelled,
    required this.onError,
  });

  @override
  State<_BulkOrderCard> createState() => _BulkOrderCardState();
}

class _BulkOrderCardState extends State<_BulkOrderCard> {
  bool _isExpanded = false;
  bool _isBusy = false;

  Color get _statusColor {
    if (widget.order.isConfirmationFailed) {
      return Colors.red;
    }
    switch (widget.order.status) {
      case BulkOrderStatus.confirmed:
        return Colors.green;
      case BulkOrderStatus.draft:
        return Colors.orange;
      case BulkOrderStatus.fulfilled:
        return Colors.blue;
      case BulkOrderStatus.cancelled:
        return Colors.red;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final o = widget.order;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _statusColor.withValues(alpha: 0.3),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: _statusColor.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: Column(
        children: [
          if (_isBusy)
            ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
              child: LinearProgressIndicator(
                minHeight: 3,
                color: _statusColor,
                backgroundColor: _statusColor.withValues(alpha: 0.12),
              ),
            ),
          // ── Header Row ──
          InkWell(
            onTap: () => setState(() => _isExpanded = !_isExpanded),
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _statusColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.celebration_rounded,
                        color: _statusColor, size: 22),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                o.eventName,
                                style: GoogleFonts.outfit(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            _StatusChip(
                              status: o.status,
                              color: _statusColor,
                              isConfirmationFailed: o.isConfirmationFailed,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.person_outline_rounded,
                                    size: 13, color: Colors.grey[500]),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    o.customerName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                        fontSize: 12, color: Colors.grey[600]),
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.calendar_today_rounded,
                                    size: 13, color: Colors.grey[500]),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    o.eventDateDisplay,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                        fontSize: 12, color: Colors.grey[600]),
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  o.fulfillmentType ==
                                          BulkOrderFulfillmentType.dineInEvent
                                      ? Icons.table_bar_rounded
                                      : Icons.local_shipping_outlined,
                                  size: 13,
                                  color: Colors.grey[500],
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    o.fulfillmentType ==
                                            BulkOrderFulfillmentType.dineInEvent
                                        ? o.tableDisplayLabel
                                        : o.fulfillmentType.displayLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.grey[600]),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${AppConstants.currencySymbol}${o.totalAmount.toStringAsFixed(2)}',
                        style: GoogleFonts.outfit(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF8AB4F8),
                        ),
                      ),
                      Text(
                        '${o.partySize} guests',
                        style: GoogleFonts.inter(
                            fontSize: 11, color: Colors.grey[500]),
                      ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    _isExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: Colors.grey[400],
                  ),
                ],
              ),
            ),
          ),

          // ── Expanded Detail ──
          if (_isExpanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Event readiness / manager review / failed confirmation
                  if (o.isConfirmationFailed)
                    _buildConfirmationFailedBanner(
                        o.confirmationError ?? 'Unknown stock validation error',
                        isDark)
                  else if (o.needsManagerReview)
                    _buildManagerReviewBanner(isDark)
                  else if (o.daysUntilEvent >= 0 &&
                      !o.isCancelled &&
                      !o.isFulfilled)
                    _buildCountdownBanner(o.daysUntilEvent, isDark),

                  // Line items
                  _buildSectionTitle(
                      'Menu Items', Icons.restaurant_menu_rounded),
                  const SizedBox(height: 8),
                  ...o.lineItems.map((li) {
                    final double transferred = o.getTransferredPortions(li.menuItemId);
                    final bool isFullyReceived = transferred >= li.quantity;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF8AB4F8)
                                      .withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                alignment: Alignment.center,
                                child: Text('${li.quantity}x',
                                    style: GoogleFonts.outfit(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: const Color(0xFF8AB4F8))),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(li.menuItemName,
                                    style: GoogleFonts.inter(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600)),
                              ),
                              Text(
                                '${AppConstants.currencySymbol}${li.subtotal.toStringAsFixed(2)}',
                                style: GoogleFonts.outfit(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.deepPurple[700]),
                              ),
                            ],
                          ),
                          if (transferred > 0) ...[
                            const SizedBox(height: 4),
                            Padding(
                              padding: const EdgeInsets.only(left: 38),
                              child: Row(
                                children: [
                                  Icon(
                                    isFullyReceived
                                        ? Icons.check_circle_rounded
                                        : Icons.info_outline_rounded,
                                    size: 13,
                                    color: isFullyReceived
                                        ? Colors.teal
                                        : Colors.orange,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    isFullyReceived
                                        ? 'All ${li.quantity} prepared dishes stored in branch stock (Central Kitchen)'
                                        : '${transferred.toStringAsFixed(0)} of ${li.quantity} prepared dishes stored in branch stock',
                                    style: GoogleFonts.inter(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: isFullyReceived
                                          ? Colors.teal
                                          : Colors.orange,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  }),
                  if (o.hasTransferredPortions)
                    _buildPreparedDishesBanner(o, isDark),

                  if (o.ingredientReservations.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    _buildSectionTitle(
                        'Reserved Ingredients', Icons.lock_rounded),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: o.ingredientReservations
                          .map((r) => Chip(
                                avatar: const Icon(Icons.inventory_2_outlined,
                                    size: 14, color: Colors.amber),
                                label: Text(
                                  '${r.ingredientName} · ${r.totalQty.toStringAsFixed(2)} ${r.unit}',
                                  style: GoogleFonts.inter(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.amber[900]),
                                ),
                                backgroundColor:
                                    Colors.amber.withValues(alpha: 0.1),
                                side: BorderSide(
                                    color: Colors.amber.withValues(alpha: 0.3)),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                              ))
                          .toList(),
                    ),
                  ],

                  if (o.isConfirmed && o.pendingProcurementCount > 0) ...[
                    const SizedBox(height: 14),
                    _buildSectionTitle('Perishable Procurement Needed',
                        Icons.shopping_cart_checkout_rounded),
                    const SizedBox(height: 8),
                    ...o.procurementSchedule
                        .where((p) => !p.isProcured)
                        .map((proc) => Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: (proc.isOverdue
                                        ? Colors.red
                                        : Colors.deepOrange)
                                    .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: (proc.isOverdue
                                          ? Colors.red
                                          : Colors.deepOrange)
                                      .withValues(alpha: 0.3),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${proc.ingredientName} · ${proc.totalQty.toStringAsFixed(2)} ${proc.unit} (${proc.isOverdue ? 'OVERDUE' : proc.isDueSoon ? 'DUE SOON' : 'UPCOMING'})',
                                      style: GoogleFonts.inter(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: proc.isOverdue
                                            ? Colors.red[800]
                                            : Colors.deepOrange[800],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  OutlinedButton.icon(
                                    onPressed: _isBusy
                                        ? null
                                        : () => _markIngredientProcured(
                                            proc.ingredientId,
                                            proc.ingredientName),
                                    icon: const Icon(Icons.check_rounded,
                                        size: 14),
                                    label: const Text('Mark Procured'),
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: Colors.green[700],
                                      side: BorderSide(
                                          color: Colors.green.shade400),
                                    ),
                                  ),
                                ],
                              ),
                            )),
                  ],

                  if (o.needsCancellationDisposition) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: Colors.red.withValues(alpha: 0.3)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Cancelled Dishes Pending Disposition',
                            style: GoogleFonts.outfit(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                              color: Colors.red[800],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _isBusy
                                    ? null
                                    : () => _resolveCancellationDisposition(
                                        'return_to_pos'),
                                icon: const Icon(
                                    Icons.assignment_return_outlined,
                                    size: 15),
                                label: const Text('Return to POS Stock'),
                              ),
                              ElevatedButton.icon(
                                onPressed: _isBusy
                                    ? null
                                    : () =>
                                        _resolveCancellationDisposition('waste'),
                                icon: const Icon(Icons.delete_outline, size: 15),
                                label: const Text('Record Waste'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.red[700],
                                  foregroundColor: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (o.paidAmount > 0 || o.advanceDeposit > 0) ...[
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 12,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.payments_outlined,
                                size: 14, color: Colors.green),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Paid / Deposit: ${AppConstants.currencySymbol}${o.paidAmount.toStringAsFixed(2)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.green[700]),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'Balance Due: ${AppConstants.currencySymbol}${o.remainingBalance.toStringAsFixed(2)}',
                          style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: o.remainingBalance > 0
                                  ? Colors.red[700]
                                  : Colors.green[700]),
                        ),
                      ],
                    ),
                  ],

                  if (o.isCancelled &&
                      (o.advanceDeposit > 0 || o.refundStatus != null)) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: Colors.orange.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.receipt_long_outlined,
                              size: 15, color: Colors.orange[800]),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Cancellation Settlement (${o.refundStatus ?? 'recorded'}): '
                              'Fee ${AppConstants.currencySymbol}${o.cancellationFeeAmount.toStringAsFixed(2)} · '
                              'Refund ${AppConstants.currencySymbol}${o.refundedAmount.toStringAsFixed(2)}'
                              '${o.cancellationReason?.isNotEmpty == true ? ' · Reason: ${o.cancellationReason}' : ''}',
                              style: GoogleFonts.inter(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.orange[900],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (o.fulfillmentType ==
                          BulkOrderFulfillmentType.cateringDelivery &&
                      (o.deliveryAddress?.isNotEmpty == true ||
                          o.dispatchTime != null ||
                          o.driverNotes?.isNotEmpty == true)) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF8AB4F8).withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: const Color(0xFF8AB4F8)
                                .withValues(alpha: 0.25)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (o.deliveryAddress?.isNotEmpty == true)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.location_on_outlined,
                                    size: 14, color: Color(0xFF8AB4F8)),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Deliver to: ${o.deliveryAddress}'
                                    '${o.deliveryPhone?.isNotEmpty == true ? ' · ${o.deliveryPhone}' : ''}',
                                    style: GoogleFonts.inter(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          if (o.dispatchTime != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Dispatch: ${BulkOrder.formatClockTime(TimeUtils.getRestaurantTime(o.dispatchTime!))}',
                              style: GoogleFonts.inter(
                                  fontSize: 11.5, color: Colors.grey[700]),
                            ),
                          ],
                          if (o.driverNotes?.isNotEmpty == true) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Driver notes: ${o.driverNotes}',
                              style: GoogleFonts.inter(
                                  fontSize: 11.5, color: Colors.grey[600]),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],

                  if (o.notes?.isNotEmpty == true) ...[
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.notes_rounded,
                            size: 14, color: Colors.grey[500]),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(o.notes!,
                              style: GoogleFonts.inter(
                                  fontSize: 12, color: Colors.grey[600])),
                        ),
                      ],
                    ),
                  ],

                  // Print buttons
                  if (!o.isCancelled && !o.isDraft) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _isBusy
                                ? null
                                : () {
                                    PrintingService.printBulkOrderReceipt(
                                        context, o, widget.branchData);
                                  },
                            icon: const Icon(Icons.receipt_long_rounded,
                                size: 16),
                            label: Text('Print Receipt',
                                style: GoogleFonts.outfit(
                                    fontSize: 13, fontWeight: FontWeight.w600)),
                            style: OutlinedButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10)),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _isBusy
                                ? null
                                : () {
                                    PrintingService.printBulkOrderKOT(
                                        context, o, isReprint: true);
                                  },
                            icon: const Icon(Icons.kitchen_rounded, size: 16),
                            label: Text('Print KOT',
                                style: GoogleFonts.outfit(
                                    fontSize: 13, fontWeight: FontWeight.w600)),
                            style: OutlinedButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10)),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],

                  // Action buttons
                  if (!o.isCancelled && !o.isFulfilled) ...[
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _isBusy ? null : _cancelOrder,
                          icon: const Icon(Icons.cancel_outlined, size: 16),
                          label: Text('Cancel',
                              style: GoogleFonts.outfit(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red,
                            side: const BorderSide(color: Colors.red),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10)),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _isBusy ? null : () => widget.onEdit(o),
                          icon: const Icon(Icons.edit_rounded, size: 16),
                          label: Text('Edit',
                              style: GoogleFonts.outfit(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10)),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                          ),
                        ),
                        if (o.isConfirmed)
                          Builder(builder: (_) {
                            final nextPrep = switch (o.kitchenPrepStatus) {
                              BulkOrderPrepStatus.scheduled =>
                                BulkOrderPrepStatus.prepInProgress,
                              BulkOrderPrepStatus.prepInProgress =>
                                BulkOrderPrepStatus.readyForEvent,
                              BulkOrderPrepStatus.readyForEvent =>
                                o.fulfillmentType ==
                                        BulkOrderFulfillmentType.cateringDelivery
                                    ? BulkOrderPrepStatus.dispatched
                                    : null,
                              BulkOrderPrepStatus.dispatched => null,
                            };
                            if (nextPrep == null) {
                              return const SizedBox.shrink();
                            }
                            final label = switch (nextPrep) {
                              BulkOrderPrepStatus.prepInProgress =>
                                'Start Prep',
                              BulkOrderPrepStatus.readyForEvent => 'Mark Ready',
                              BulkOrderPrepStatus.dispatched =>
                                'Mark Dispatched',
                              BulkOrderPrepStatus.scheduled => 'Scheduled',
                            };
                            return OutlinedButton.icon(
                              onPressed: _isBusy
                                  ? null
                                  : () => _advancePrepStatus(nextPrep),
                              icon: const Icon(Icons.soup_kitchen_outlined,
                                  size: 16),
                              label: Text(
                                label,
                                style: GoogleFonts.outfit(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600),
                              ),
                              style: OutlinedButton.styleFrom(
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 10),
                              ),
                            );
                          }),
                        if (o.isConfirmed)
                          ElevatedButton.icon(
                            onPressed: _isBusy ? null : _fulfillOrder,
                            icon: const Icon(Icons.check_circle_rounded,
                                size: 16),
                            label: Text(
                              o.needsManagerReview
                                  ? 'Resolve / Fulfill'
                                  : 'Mark Fulfilled',
                              style: GoogleFonts.outfit(
                                  fontSize: 13, fontWeight: FontWeight.bold),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green[700],
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10)),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 18, vertical: 10),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCountdownBanner(int days, bool isDark) {
    final color = days == 0
        ? Colors.red
        : days <= 3
            ? Colors.orange
            : Colors.green;
    final label = days == 0
        ? 'Today'
        : days == 1
            ? 'Tomorrow'
            : 'In $days days';

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.event_rounded, size: 16, color: color),
          const SizedBox(width: 8),
          Text(
            'Event: $label',
            style: GoogleFonts.outfit(
              fontWeight: FontWeight.bold,
              fontSize: 13,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildManagerReviewBanner(bool isDark) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.assignment_late_rounded,
              size: 16, color: Colors.orange),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Needs manager review: event date has passed. Fulfill if served, or cancel to release reservations.',
              style: GoogleFonts.outfit(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: Colors.orange[800],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConfirmationFailedBanner(String error, bool isDark) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, size: 16, color: Colors.red),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Confirmation Failed (Stock Issue):\n$error\n\nClick Edit to load order details, view short ingredients in preview, adjust menu items/quantities, and try confirming again.',
              style: GoogleFonts.outfit(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: Colors.red[800],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreparedDishesBanner(BulkOrder o, bool isDark) {
    if (!o.hasTransferredPortions) return const SizedBox.shrink();

    final double totalReceived =
        o.transferredPortions.values.fold(0.0, (acc, v) => acc + v);
    final int totalNeeded =
        o.lineItems.fold(0, (acc, li) => acc + li.quantity);

    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.teal.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.teal.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.inventory_rounded, size: 16, color: Colors.teal),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Production Distribution Dishes Stored at Branch',
                  style: GoogleFonts.outfit(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.tealAccent : Colors.teal.shade800,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.teal.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${totalReceived.toInt()} / $totalNeeded Dishes Ready',
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.tealAccent : Colors.teal.shade900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Dishes were transferred from Central Kitchen or another branch. Upon fulfillment, stock will be deducted directly from these finished dishes, and branch raw ingredient reservations have been unfrozen accordingly.',
            style: GoogleFonts.inter(
              fontSize: 11,
              color: isDark ? Colors.grey[300] : Colors.grey[700],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title, IconData icon) => Row(
        children: [
          Icon(icon, size: 14, color: Colors.grey[500]),
          const SizedBox(width: 6),
          Text(
            title,
            style: GoogleFonts.inter(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Colors.grey[500],
              letterSpacing: 0.6,
            ),
          ),
        ],
      );

  Future<void> _markIngredientProcured(
    String ingredientId,
    String ingredientName,
  ) async {
    if (_isBusy) return;
    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'POS Staff');
    setState(() => _isBusy = true);
    try {
      await widget.service.markProcured(
        branchId: widget.branchId,
        orderId: widget.order.id,
        ingredientId: ingredientId,
        procuredBy: actor,
      );
      if (mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (mounted) {
        widget.onError('Procurement failed: ${PosService.displayError(e)}');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _resolveCancellationDisposition(String disposition) async {
    if (_isBusy) return;
    setState(() => _isBusy = true);
    try {
      await widget.service.resolveBulkCancellation(
        branchId: widget.branchId,
        orderId: widget.order.id,
        disposition: disposition,
      );
      if (mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (mounted) {
        widget.onError('Disposition failed: ${PosService.displayError(e)}');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _advancePrepStatus(BulkOrderPrepStatus nextPrep) async {
    if (_isBusy) return;
    setState(() => _isBusy = true);
    try {
      await widget.service.updatePrepStatus(
        branchId: widget.branchId,
        orderId: widget.order.id,
        prepStatus: nextPrep,
      );
      if (mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (mounted) {
        widget.onError('Failed to update prep: ${PosService.displayError(e)}');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _cancelOrder() async {
    if (_isBusy) return;
    final o = widget.order;
    final refundCalc =
        o.advanceDeposit > 0 ? o.calculateCancellationRefund() : null;
    final decision = await showDialog<({bool confirmed, String reason})>(
      context: context,
      builder: (_) => _CancelBulkOrderDialog(
        order: o,
        refundCalc: refundCalc,
      ),
    );
    if (decision == null || !decision.confirmed || !mounted) return;
    final cancelReason = decision.reason.trim();
    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'POS Staff');

    setState(() => _isBusy = true);
    try {
      await widget.service.cancelBulkOrder(
        branchId: widget.branchId,
        orderId: widget.order.id,
        ingredientReservations: widget.order.ingredientReservations,
        cancelledBy: actor,
        reason: cancelReason.isEmpty ? null : cancelReason,
      );
      if (mounted) widget.onCancelled();
    } catch (e) {
      if (mounted) {
        widget.onError('Failed to cancel: ${PosService.displayError(e)}');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _fulfillOrder() async {
    if (_isBusy) return;
    final hoursUntil = widget.order.restaurantEventDate
        .difference(TimeUtils.nowQatar())
        .inHours;
    if (hoursUntil > 24) {
      final days = widget.order.daysUntilEvent;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Row(
            children: [
              Icon(Icons.schedule, color: Colors.deepPurple, size: 26),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Fulfill Advance Order?',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This order is scheduled for ${widget.order.eventDateDisplay} ($days days away).',
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 10),
                Text(
                  'Fulfilling now will create the kitchen ticket and place it in the KDS "📅 Scheduled" tab.\n\n'
                  'It will NOT clutter the live kitchen cook queue or sound immediate alarms until the prep lead time (${widget.order.prepLeadTimeHours} hours prior to event).',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: Theme.of(ctx).textTheme.bodyMedium?.color,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.deepPurple,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text('Proceed to Fulfill'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      if (!mounted) return;
    }

    final balanceDue = widget.order.remainingBalance;
    PosPayment? payment;

    if (balanceDue > 0) {
      final posService = context.read<PosService>();
      final userScope = context.read<UserScopeService>();
      final appFeature = context.read<AppFeatureService>();
      final branchFilter = context.read<BranchFilterService>();
      final drawerClosed = await CashDrawerCloseGuard.ensureClosedBeforePayment(
        context,
        actionLabel: 'collecting payment',
        branchId: widget.branchId,
        registerSessionId: posService.registerSessionId,
      );
      if (!drawerClosed || !mounted) return;
      payment = await showDialog<PosPayment>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: posService),
            ChangeNotifierProvider.value(value: userScope),
            ChangeNotifierProvider.value(value: appFeature),
            ChangeNotifierProvider.value(value: branchFilter),
          ],
          child: PosPaymentDialog(
            totalAmount: balanceDue,
            branchIds: [widget.branchId],
            returnPaymentOnly: true,
            useExplicitOrdersOnly: true,
            additionalItems: widget.order.lineItems
                .map((li) => {
                      'productId': li.menuItemId,
                      'menuItemId': li.menuItemId,
                      'itemId': li.menuItemId,
                      'name': li.menuItemName,
                      'price': li.unitPrice,
                      'quantity': li.quantity,
                      'total': li.subtotal,
                    })
                .toList(),
            onPaymentComplete: (_) {},
          ),
        ),
      );

      if (payment == null) return; // User cancelled or dismissed the dialog
    }

    setState(() => _isBusy = true);
    try {
      final result = await widget.service.fulfillBulkOrder(
        branchId: widget.branchId,
        orderId: widget.order.id,
        payment: payment?.toMap(),
      );
      final fulfilledOrderId = result['orderId']?.toString().trim() ?? '';
      if (payment != null &&
          payment.includesCash &&
          payment.totalCashAmount > 0.005) {
        final cashAmount = payment.totalCashAmount;
        final actorEmail =
            context.read<UserScopeService>().userEmail;
        final regSessionId =
            context.read<PosService>().registerSessionId;
        unawaited(
          PrinterConfigService.instance.kickCashDrawerForPayment(
            includesCash: true,
            cashAmount: cashAmount,
            onAttempted: (kickResult) => PosRegisterService().logCashDrawerEvent(
              branchId: widget.branchId,
              registerSessionId: regSessionId,
              openedBy: actorEmail.isNotEmpty ? actorEmail : 'POS Cashier',
              trigger: 'cash_payment',
              orderId: fulfilledOrderId.isNotEmpty
                  ? fulfilledOrderId
                  : widget.order.id,
              amount: cashAmount,
              reason: kickResult.success
                  ? 'Bulk order cash payment'
                  : 'Bulk order cash payment (kick failed: ${kickResult.message})',
            ),
          ),
        );
      }
      if (payment != null && fulfilledOrderId.isNotEmpty) {
        WalletPosPaymentSettlement().capturePaymentEventually(
          payment: payment,
          branchId: widget.branchId,
          orderId: fulfilledOrderId,
          source: 'bulk_order',
        );
      }
      if (fulfilledOrderId.isNotEmpty && mounted) {
        unawaited(PrintingService.autoPrintReceiptAfterPayment(
          context,
          orderId: fulfilledOrderId,
          showFeedback: false,
        ));
      }
      if (mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (payment != null && payment.walletHoldIds.isNotEmpty) {
        WalletPosPaymentSettlement().releasePaymentEventually(
          payment: payment,
          branchId: widget.branchId,
          reason: 'bulk_order_fulfill_failed',
        );
      }
      if (mounted) {
        widget.onError('Failed to fulfill: ${PosService.displayError(e)}');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }
}

// ── Menu Picker Tile ───────────────────────────────────────────────────────────

class _MenuPickerTile extends StatefulWidget {
  final String id;
  final String name;
  final double price;
  final String category;
  final String recipeId;
  final int existingQty;
  final bool isDark;
  final void Function(int qty) onAdd;
  final VoidCallback onRemove;
  final VoidCallback? onEditQuantityAndNotes;

  const _MenuPickerTile({
    required this.id,
    required this.name,
    required this.price,
    required this.category,
    required this.recipeId,
    required this.existingQty,
    required this.isDark,
    required this.onAdd,
    required this.onRemove,
    this.onEditQuantityAndNotes,
  });

  @override
  State<_MenuPickerTile> createState() => _MenuPickerTileState();
}

class _MenuPickerTileState extends State<_MenuPickerTile> {
  late int _qty;

  @override
  void initState() {
    super.initState();
    _qty = widget.existingQty > 0 ? widget.existingQty : 1;
  }

  @override
  void didUpdateWidget(_MenuPickerTile old) {
    super.didUpdateWidget(old);
    if (old.existingQty != widget.existingQty) {
      setState(() {
        _qty = widget.existingQty > 0 ? widget.existingQty : 1;
      });
    }
  }

  bool get _isAdded => widget.existingQty > 0;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: _isAdded
            ? const Color(0xFF8AB4F8).withValues(alpha: 0.06)
            : widget.isDark
                ? Colors.white.withValues(alpha: 0.04)
                : Colors.grey[50],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _isAdded
              ? const Color(0xFF8AB4F8).withValues(alpha: 0.4)
              : Theme.of(context).dividerColor,
          width: _isAdded ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.name,
                    style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                    ),
                  ),
                  if (widget.category.isNotEmpty)
                    Text(
                      widget.category,
                      style: GoogleFonts.inter(
                          fontSize: 11, color: Colors.grey[500]),
                    ),
                  Text(
                    '${AppConstants.currencySymbol}${widget.price.toStringAsFixed(2)}',
                    style: GoogleFonts.outfit(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF8AB4F8),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (_isAdded) ...[
              _SmallBtn(
                icon: Icons.remove_rounded,
                onTap: _qty > 1 ? () => setState(() => _qty--) : null,
                color: Colors.red,
                size: 32,
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Tap to enter exact quantity or notes',
                child: InkWell(
                  onTap: widget.onEditQuantityAndNotes,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 38),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF8AB4F8).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFF8AB4F8).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      '$_qty',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.outfit(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF8AB4F8),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _SmallBtn(
                icon: Icons.add_rounded,
                onTap: _qty < 999 ? () => setState(() => _qty++) : null,
                color: Colors.green,
                size: 32,
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: () {
                  widget.onAdd(_qty);
                },
                icon: const Icon(Icons.check_circle_rounded,
                    color: Color(0xFF8AB4F8), size: 22),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Update quantity',
              ),
              const SizedBox(width: 4),
              IconButton(
                onPressed: widget.onRemove,
                icon: const Icon(Icons.delete_outline_rounded,
                    color: Colors.red, size: 20),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Remove',
              ),
            ] else ...[
              _SmallBtn(
                icon: Icons.add_rounded,
                onTap: () => widget.onAdd(_qty),
                color: const Color(0xFF8AB4F8),
                size: 36,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Status Chip ────────────────────────────────────────────────────────────────

class _StatusChip extends StatelessWidget {
  final BulkOrderStatus status;
  final Color color;
  final bool isConfirmationFailed;

  const _StatusChip({
    required this.status,
    required this.color,
    this.isConfirmationFailed = false,
  });

  @override
  Widget build(BuildContext context) {
    final label = isConfirmationFailed
        ? 'CONFIRM FAILED'
        : status.displayLabel.toUpperCase();
    final chipColor = isConfirmationFailed ? Colors.red : color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: chipColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: chipColor.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: chipColor,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

// ── Small Button ───────────────────────────────────────────────────────────────

class _SmallBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final Color color;
  final double size;

  const _SmallBtn({
    required this.icon,
    required this.onTap,
    required this.color,
    this.size = 28,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return AnimatedOpacity(
      opacity: enabled ? 1.0 : 0.35,
      duration: const Duration(milliseconds: 150),
      child: GestureDetector(
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                onTap!();
              }
            : null,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: Icon(icon, color: color, size: size * 0.55),
        ),
      ),
    );
  }
}

class _PartySizeNumpadDialog extends StatefulWidget {
  final int initialSize;

  const _PartySizeNumpadDialog({required this.initialSize});

  @override
  State<_PartySizeNumpadDialog> createState() => _PartySizeNumpadDialogState();
}

class _PartySizeNumpadDialogState extends State<_PartySizeNumpadDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: '${widget.initialSize}');

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        'Enter Party Size (1–500)',
        style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 18),
      ),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _ctrl,
              readOnly: true,
              textAlign: TextAlign.center,
              style: GoogleFonts.outfit(
                fontSize: 28,
                fontWeight: FontWeight.bold,
              ),
              decoration: InputDecoration(
                suffixText: 'guests',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 12),
            PosTouchNumpad(
              controller: _ctrl,
              allowDecimal: false,
              hideDotInIntMode: true,
              maxLength: 3,
              presets: const ['10', '20', '50', '100'],
              compact: true,
              submitLabel: 'Set',
              onSubmit: () {
                final parsed =
                    int.tryParse(_ctrl.text.trim()) ?? widget.initialSize;
                Navigator.pop(context, parsed.clamp(1, 500));
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

class _CancelBulkOrderDialog extends StatefulWidget {
  final BulkOrder order;
  final BulkOrderRefundCalculation? refundCalc;

  const _CancelBulkOrderDialog({
    required this.order,
    required this.refundCalc,
  });

  @override
  State<_CancelBulkOrderDialog> createState() => _CancelBulkOrderDialogState();
}

class _CancelBulkOrderDialogState extends State<_CancelBulkOrderDialog> {
  final TextEditingController _reasonCtrl = TextEditingController();

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    final refundCalc = widget.refundCalc;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Row(
        children: [
          Icon(Icons.cancel_outlined, color: Colors.red),
          SizedBox(width: 10),
          Expanded(child: Text('Cancel Bulk Order')),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: TouchDialogKeyboardHost(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Cancel "${o.eventName}" for ${o.customerName}?\n'
                  'All reserved ingredient quantities'
                  '${o.effectiveTableIds.isNotEmpty ? ' and booked dining tables (${o.tableDisplayLabel})' : ''}'
                  ' will be released.',
                  style: GoogleFonts.inter(fontSize: 13.5, height: 1.45),
                ),
                if (refundCalc != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: Colors.orange.withValues(alpha: 0.35)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          refundCalc.policyExplanation,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.orange[900],
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Deposit: ${AppConstants.currencySymbol}${refundCalc.advanceDeposit.toStringAsFixed(2)} · '
                          'Fee: ${AppConstants.currencySymbol}${refundCalc.cancellationFeeAmount.toStringAsFixed(2)} · '
                          'Refundable: ${AppConstants.currencySymbol}${refundCalc.refundableAmount.toStringAsFixed(2)}',
                          style: GoogleFonts.inter(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Builder(
                  builder: (kbCtx) => TextField(
                    controller: _reasonCtrl,
                    maxLines: 2,
                    maxLength: 300,
                    onTap: () => TouchKeyboardScope.openFor(
                      kbCtx,
                      _reasonCtrl,
                      label: 'Cancellation Reason',
                      maxLength: 300,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Cancellation Reason (Optional)',
                      hintText: 'e.g. Customer rescheduled event',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      suffixIcon: TouchKeyboardSuffixButton(
                        textController: _reasonCtrl,
                        label: 'Cancellation Reason',
                        maxLength: 300,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.pop(context, (confirmed: false, reason: '')),
          child: const Text('Keep'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(
            context,
            (confirmed: true, reason: _reasonCtrl.text),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: const Text('Cancel Order'),
        ),
      ],
    );
  }
}
