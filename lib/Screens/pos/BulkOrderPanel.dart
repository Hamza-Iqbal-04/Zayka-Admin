// lib/Screens/pos/BulkOrderPanel.dart
// Full-screen panel for Bulk / Event Order management in the POS.
// Handles: create, confirm (with ingredient reservation), cancel, fulfill.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Models/IngredientModel.dart';
import '../../services/pos/bulk_order_model.dart';
import '../../services/pos/bulk_order_service.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/pos_models.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import '../../Widgets/PrintingService.dart';
import 'pos_payment_dialog.dart';

class BulkOrderPanel extends StatefulWidget {
  final VoidCallback? onSwitchToPos;

  const BulkOrderPanel({
    super.key,
    this.onSwitchToPos,
  });

  @override
  State<BulkOrderPanel> createState() => _BulkOrderPanelState();
}

class _BulkOrderPanelState extends State<BulkOrderPanel>
    with SingleTickerProviderStateMixin {
  final _service = BulkOrderService();
  late TabController _tabController;

  // Form state
  final _formKey = GlobalKey<FormState>();
  final _eventNameCtrl = TextEditingController();
  final _customerCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _depositCtrl = TextEditingController(text: '0');
  int _partySize = 10;
  DateTime _eventDate = TimeUtils.nowQatar().add(const Duration(days: 3));
  TimeOfDay _eventTime = const TimeOfDay(hour: 19, minute: 0);
  String? _selectedTableId;
  String? _selectedTableName;
  Map<String, dynamic> _availableTables = {};
  bool _isLoadingTables = true;
  bool _isSubmitting = false;
  String? _draftOrderId;

  BulkOrder? _editingOrder;

  // Line items being built
  final List<BulkOrderLineItem> _lineItems = [];
  List<BulkIngredientReservation> _previewReservations = [];
  Map<String, IngredientModel> _previewIngredientModels = {};
  bool _isLoadingPreview = false;
  int _previewGeneration = 0;

  // Menu item search
  final _menuSearchCtrl = TextEditingController();
  String _menuSearchQuery = '';
  Stream<QuerySnapshot>? _menuStream;
  String? _lastMenuBranchId;

  String? _activeBranchId;
  Stream<List<BulkOrder>>? _currentStream;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (_isSubmitting) {
        // Prevent tab navigation away while submission is running
        if (_tabController.index != 2) {
          _tabController.index = 2;
        }
        return;
      }
      if (!_tabController.indexIsChanging) {
        // Only update if index changed to avoid loop
        if (mounted) setState(() => _updateStream());
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter = Provider.of<BranchFilterService>(context);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final pos = Provider.of<PosService>(context, listen: false);
    final branchId = pos.activeBranchId ??
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    if (branchId == null || branchId.isEmpty) {
      if (_activeBranchId != null) {
        setState(() {
          _activeBranchId = null;
          _currentStream = null;
          _menuStream = null;
          _availableTables = {};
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
      _service.autoSanitizeBranchReservations(branchId);
    }
  }

  void _updateStream() {
    if (_activeBranchId == null) return;
    if (_tabController.index == 0) {
      _currentStream = _service.streamConfirmedUpcoming(_activeBranchId!);
    } else {
      _currentStream = _service.streamBulkOrders(_activeBranchId!);
    }
  }

  Future<void> _loadTables(String branchId) async {
    setState(() => _isLoadingTables = true);
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(branchId)
          .get();
      final data = snap.data() ?? {};
      final tables = (data['Tables'] as Map?)?.cast<String, dynamic>() ??
          (data['tables'] as Map?)?.cast<String, dynamic>() ??
          <String, dynamic>{};
      if (mounted) {
        setState(() {
          _availableTables = tables;
          _isLoadingTables = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingTables = false);
    }
  }

  void _refreshMenuStream(String branchId) {
    if (_lastMenuBranchId == branchId) return;
    _lastMenuBranchId = branchId;
    _menuStream = FirebaseFirestore.instance
        .collection(AppConstants.collectionMenuItems)
        .where('branchIds', arrayContains: branchId)
        .snapshots();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _eventNameCtrl.dispose();
    _customerCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    _depositCtrl.dispose();
    _menuSearchCtrl.dispose();
    super.dispose();
  }

  // ── Ingredient Preview ────────────────────────────────────────────────────

  Future<void> _refreshIngredientPreview() async {
    if (_isSubmitting) return;
    final int gen = ++_previewGeneration;

    if (_lineItems.isEmpty || _activeBranchId == null) {
      if (mounted && gen == _previewGeneration && !_isSubmitting) {
        setState(() {
          _previewReservations = [];
          _previewIngredientModels = {};
          _isLoadingPreview = false;
        });
      }
      return;
    }
    setState(() => _isLoadingPreview = true);
    try {
      final itemsSnapshot = List<BulkOrderLineItem>.from(_lineItems);
      final res = await _service.previewIngredientReservations(
        branchId: _activeBranchId!,
        lineItems: itemsSnapshot,
        eventDate: TimeUtils.restaurantDateTime(
          _eventDate.year,
          _eventDate.month,
          _eventDate.day,
          _eventTime.hour,
          _eventTime.minute,
        ),
      );

      if (!mounted || gen != _previewGeneration || _isSubmitting) return;

      final models = <String, IngredientModel>{};
      final ingredientIds = res.map((r) => r.ingredientId).toSet().toList();
      if (ingredientIds.isNotEmpty) {
        final futures = ingredientIds.map((id) => FirebaseFirestore.instance
            .collection(AppConstants.collectionIngredients)
            .doc(id)
            .get());
        final snaps = await Future.wait(futures);
        for (final snap in snaps) {
          if (snap.exists) {
            models[snap.id] = IngredientModel.fromFirestore(snap);
          }
        }
      }

      if (mounted && gen == _previewGeneration && !_isSubmitting) {
        setState(() {
          _previewReservations = res;
          _previewIngredientModels = models;
        });
      }
    } catch (e) {
      debugPrint('BulkOrderPanel: preview error: $e');
    } finally {
      if (mounted && gen == _previewGeneration && !_isSubmitting) {
        setState(() => _isLoadingPreview = false);
      }
    }
  }

  // ── Create Draft + Confirm ────────────────────────────────────────────────

  Future<void> _submitOrder() async {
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

    // Freeze snapshot of line items so any concurrent UI changes cannot corrupt the payload
    final snapshotLineItems = List<BulkOrderLineItem>.unmodifiable(
      _lineItems.map((item) => BulkOrderLineItem(
            menuItemId: item.menuItemId,
            menuItemName: item.menuItemName,
            categoryName: item.categoryName,
            recipeId: item.recipeId,
            quantity: item.quantity,
            unitPrice: item.unitPrice,
          )),
    );

    final userScope = context.read<UserScopeService>();
    final eventDateTime = TimeUtils.restaurantDateTime(
      _eventDate.year,
      _eventDate.month,
      _eventDate.day,
      _eventTime.hour,
      _eventTime.minute,
    );
    final deposit = double.tryParse(_depositCtrl.text.trim()) ?? 0.0;
    final totalAmount = snapshotLineItems.fold<double>(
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

    setState(() => _isSubmitting = true);
    try {
      if (_editingOrder != null) {
        final orderId = _editingOrder!.id;
        final wasConfirmed = _editingOrder!.status == BulkOrderStatus.confirmed;

        if (wasConfirmed) {
          final newReservations = await _service.updateBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            eventName: _eventNameCtrl.text.trim(),
            customerName: _customerCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            partySize: _partySize,
            eventDate: eventDateTime,
            tableId: _selectedTableId,
            tableName: _selectedTableName,
            notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
            lineItems: snapshotLineItems,
            advanceDeposit: deposit,
            oldReservations: _editingOrder!.ingredientReservations,
            isConfirmed: true,
          );

          if (!mounted) return;
          _showSnack(
            'Bulk order updated! ${newReservations.length} ingredient${newReservations.length == 1 ? '' : 's'} reserved.',
          );
        } else {
          // Editing an unconfirmed draft or previously failed confirmation order
          await _service.updateBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            eventName: _eventNameCtrl.text.trim(),
            customerName: _customerCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            partySize: _partySize,
            eventDate: eventDateTime,
            tableId: _selectedTableId,
            tableName: _selectedTableName,
            notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
            lineItems: snapshotLineItems,
            advanceDeposit: deposit,
            oldReservations: const [],
            isConfirmed: false,
          );

          late final List<BulkIngredientReservation> reservations;
          try {
            reservations = await _service.confirmBulkOrder(
              branchId: _activeBranchId!,
              orderId: orderId,
              lineItems: snapshotLineItems,
              eventDate: eventDateTime,
            );
          } catch (e) {
            await _service.markConfirmationFailed(
              branchId: _activeBranchId!,
              orderId: orderId,
              error: e,
            );
            rethrow;
          }

          final immediate = reservations.where((r) => !r.isDeferred).length;
          final deferred = reservations.where((r) => r.isDeferred).length;
          if (!mounted) return;
          _showSnack(
            'Bulk order confirmed! $immediate ingredient${immediate == 1 ? '' : 's'} reserved'
            '${deferred > 0 ? ', $deferred perishable deferred to procurement' : ''}.',
          );
        }
      } else {
        // Create new or re-use existing draft from a previously failed confirmation attempt
        String orderId;
        if (_draftOrderId != null) {
          orderId = _draftOrderId!;
          await _service.updateBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            eventName: _eventNameCtrl.text.trim(),
            customerName: _customerCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            partySize: _partySize,
            eventDate: eventDateTime,
            tableId: _selectedTableId,
            tableName: _selectedTableName,
            notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
            lineItems: snapshotLineItems,
            advanceDeposit: deposit,
            oldReservations: const [],
            isConfirmed: false,
          );
        } else {
          orderId = await _service.createBulkOrder(
            branchId: _activeBranchId!,
            eventName: _eventNameCtrl.text.trim(),
            customerName: _customerCtrl.text.trim(),
            customerPhone: _phoneCtrl.text.trim(),
            partySize: _partySize,
            eventDate: eventDateTime,
            tableId: _selectedTableId,
            tableName: _selectedTableName,
            notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
            lineItems: snapshotLineItems,
            advanceDeposit: deposit,
            createdBy: userScope.userIdentifier.isNotEmpty
                ? userScope.userIdentifier
                : userScope.userEmail,
          );
          _draftOrderId = orderId;
        }

        // 2. Confirm (locks non-perishable ingredients, defers perishable)
        late final List<BulkIngredientReservation> reservations;
        try {
          reservations = await _service.confirmBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            lineItems: snapshotLineItems,
            eventDate: eventDateTime,
          );
        } catch (e) {
          await _service.markConfirmationFailed(
            branchId: _activeBranchId!,
            orderId: orderId,
            error: e,
          );
          rethrow;
        }

        final immediate = reservations.where((r) => !r.isDeferred).length;
        final deferred = reservations.where((r) => r.isDeferred).length;
        if (!mounted) return;
        _showSnack(
          'Bulk order confirmed! $immediate ingredient${immediate == 1 ? '' : 's'} reserved'
          '${deferred > 0 ? ', $deferred perishable deferred to procurement' : ''}.',
        );
      }

      _resetForm();
      // Switch to upcoming tab
      _tabController.animateTo(0);
    } catch (e) {
      if (mounted) _showSnack('Failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _resetForm() {
    _previewGeneration++;
    _eventNameCtrl.clear();
    _customerCtrl.clear();
    _phoneCtrl.clear();
    _notesCtrl.clear();
    _depositCtrl.text = '0';
    _menuSearchCtrl.clear();
    setState(() {
      _partySize = 10;
      _eventDate = TimeUtils.nowQatar().add(const Duration(days: 3));
      _eventTime = const TimeOfDay(hour: 19, minute: 0);
      _selectedTableId = null;
      _selectedTableName = null;
      _lineItems.clear();
      _previewReservations = [];
      _previewIngredientModels = {};
      _isLoadingPreview = false;
      _menuSearchQuery = '';
      _editingOrder = null;
      _draftOrderId = null;
    });
  }

  void _editOrder(BulkOrder order) {
    setState(() {
      _editingOrder = order;
      _draftOrderId = null;
      _eventNameCtrl.text = order.eventName;
      _customerCtrl.text = order.customerName;
      _phoneCtrl.text = order.customerPhone ?? '';
      _notesCtrl.text = order.notes ?? '';
      _depositCtrl.text = order.advanceDeposit.toStringAsFixed(2);
      _partySize = order.partySize;
      _eventDate = order.eventDate;
      _eventTime = TimeOfDay.fromDateTime(order.eventDate);
      _selectedTableId = order.tableId;
      _selectedTableName = order.tableName;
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
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Row(children: [
        Icon(
          Icons.check_circle_rounded,
          color: Colors.white,
          size: 18,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(msg, style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ]),
      backgroundColor: Colors.green[700],
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      duration: const Duration(seconds: 4),
    ));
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

  // ── Header ────────────────────────────────────────────────────────────────

  // _buildHeader removed

  void _showReservationAuditDialog() {
    if (_activeBranchId == null) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => _ReservationAuditModal(
        branchId: _activeBranchId!,
        service: _service,
        onSnack: _showSnack,
      ),
    );
  }

  Widget _buildReservationSummaryBadge() {
    return StreamBuilder<Map<String, double>>(
      stream: _service.streamIngredientReservationMap(_activeBranchId!),
      builder: (context, snap) {
        final map = snap.data ?? {};
        final count = map.values.where((v) => v > 0.0001).length;
        return InkWell(
          onTap: _showReservationAuditDialog,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: count > 0
                  ? Colors.orange.withValues(alpha: 0.2)
                  : Colors.blue.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: count > 0
                    ? Colors.orange.withValues(alpha: 0.4)
                    : Colors.blue.withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  count > 0 ? Icons.lock_clock_rounded : Icons.sync_rounded,
                  color: count > 0 ? Colors.orange : const Color(0xFF8AB4F8),
                  size: 16,
                ),
                const SizedBox(width: 6),
                Text(
                  count > 0
                      ? '$count ingredient${count == 1 ? '' : 's'} reserved'
                      : 'Audit / Sync Stock Locks',
                  style: GoogleFonts.outfit(
                    color: count > 0 ? Colors.orange : const Color(0xFF8AB4F8),
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.build_circle_outlined,
                  color: count > 0 ? Colors.orange : const Color(0xFF8AB4F8),
                  size: 14,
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
    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 4,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: AbsorbPointer(
        absorbing: _isSubmitting,
        child: Row(
          children: [
            Expanded(
              child: TabBar(
                controller: _tabController,
                indicatorWeight: 3,
                unselectedLabelColor: Colors.grey[500],
                labelStyle:
                    GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 13),
                unselectedLabelStyle:
                    GoogleFonts.outfit(fontWeight: FontWeight.w500, fontSize: 13),
                tabs: const [
                  Tab(icon: Icon(Icons.upcoming_rounded, size: 18), text: 'Upcoming'),
                  Tab(icon: Icon(Icons.history_rounded, size: 18), text: 'All Orders'),
                  Tab(
                      icon: Icon(Icons.add_circle_outline_rounded, size: 18),
                      text: 'New Booking'),
                ],
              ),
            ),
            if (_activeBranchId != null)
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: _buildReservationSummaryBadge(),
              ),
          ],
        ),
      ),
    );
  }

  // ── Tab Content ───────────────────────────────────────────────────────────

  Widget _buildTabContent(bool isDark) {
    if (_activeBranchId == null) return _buildNoBranchState();
    return TabBarView(
      controller: _tabController,
      children: [
        _buildOrderList(isDark, upcomingOnly: true),
        _buildOrderList(isDark, upcomingOnly: false),
        _buildNewOrderForm(isDark),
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
    return StreamBuilder<List<BulkOrder>>(
      stream: _currentStream,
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
                ],
              ),
            ),
          );
        }
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(
              child: CircularProgressIndicator(color: Color(0xFF8AB4F8)));
        }
        final orders = snap.data ?? [];
        if (orders.isEmpty) {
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
                  style:
                      GoogleFonts.inter(fontSize: 13, color: Colors.grey[500]),
                  textAlign: TextAlign.center,
                ),
              ],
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
            onEdit: _editOrder,
            onCancelled: () =>
                _showSnack('Bulk order cancelled & stock released.'),
            onError: (e) => _showSnack(e, isError: true),
          ),
        );
      },
    );
  }

  // ── New Order Form ─────────────────────────────────────────────────────────

  Widget _buildNewOrderForm(bool isDark) {
    return Stack(
      children: [
        AbsorbPointer(
          absorbing: _isSubmitting,
          child: Opacity(
            opacity: _isSubmitting ? 0.55 : 1.0,
            child: Row(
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
            ),
          ),
        ),
        if (_isSubmitting)
          Positioned.fill(
            child: Container(
              color: (isDark ? Colors.black : Colors.white).withValues(alpha: 0.45),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 26),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF2B2C30) : Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.25),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                    border: Border.all(
                      color: const Color(0xFF8AB4F8).withValues(alpha: 0.4),
                      width: 1.5,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 44,
                        height: 44,
                        child: CircularProgressIndicator(
                          strokeWidth: 3.5,
                          color: Color(0xFF8AB4F8),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        _editingOrder != null
                            ? (_editingOrder!.isConfirmed
                                ? 'Updating Event Booking...'
                                : 'Confirming Event & Reserving Stock...')
                            : 'Confirming Event Booking...',
                        style: GoogleFonts.outfit(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).textTheme.bodyLarge?.color,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Checking BOM recipes & locking ingredient stock',
                        style: GoogleFonts.inter(
                          fontSize: 13,
                          color: Colors.grey[500],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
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
              enabled: !_isSubmitting,
              decoration: _inputDeco(
                  hint: 'e.g. Birthday Party - Ahmed',
                  icon: Icons.celebration_rounded),
              validator: (v) => (v?.trim().isEmpty ?? true) ? 'Required' : null,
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
                        enabled: !_isSubmitting,
                        decoration: _inputDeco(
                            hint: 'Full name',
                            icon: Icons.person_outline_rounded),
                        validator: (v) =>
                            (v?.trim().isEmpty ?? true) ? 'Required' : null,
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
                        enabled: !_isSubmitting,
                        decoration: _inputDeco(
                            hint: 'Required', icon: Icons.phone_outlined),
                        keyboardType: TextInputType.phone,
                        validator: (v) =>
                            (v?.trim().isEmpty ?? true) ? 'Required' : null,
                      ),
                    ],
                  ),
                ),
              ],
            ),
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
                        onTap: _isSubmitting ? null : _pickDate,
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
                              Icon(Icons.calendar_today_rounded,
                                  size: 16, color: const Color(0xFF8AB4F8)),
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
                      _fieldLabel('EVENT TIME *'),
                      const SizedBox(height: 6),
                      InkWell(
                        onTap: _isSubmitting ? null : _pickTime,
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
                              Icon(Icons.schedule_rounded,
                                  size: 16, color: const Color(0xFF8AB4F8)),
                              const SizedBox(width: 8),
                              Text(
                                _eventTime.format(context),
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
                        enabled: !_isSubmitting,
                        decoration: _inputDeco(
                            hint: '0.00', icon: Icons.payments_outlined),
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

            _fieldLabel('TABLE (OPTIONAL)'),
            const SizedBox(height: 6),
            _buildTableDropdown(isDark),
            const SizedBox(height: 14),

            _fieldLabel('NOTES'),
            const SizedBox(height: 6),
            TextFormField(
              controller: _notesCtrl,
              enabled: !_isSubmitting,
              decoration: _inputDeco(
                  hint: 'Special requests, dietary needs, setup notes...',
                  icon: Icons.notes_rounded),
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

            if (_editingOrder != null) ...[
              OutlinedButton.icon(
                onPressed: _isSubmitting ? null : _resetForm,
                icon: const Icon(Icons.close_rounded, size: 18),
                label: Text(
                  'Cancel Edit',
                  style: GoogleFonts.outfit(
                      fontSize: 14, fontWeight: FontWeight.w600),
                ),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 10),
            ],

            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _isSubmitting ? null : _submitOrder,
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
                          ? (_editingOrder!.isConfirmed
                              ? 'Updating...'
                              : 'Confirming...')
                          : 'Creating...')
                      : (_editingOrder != null
                          ? (_editingOrder!.isConfirmed
                              ? 'Update Event Booking'
                              : 'Confirm Event Booking')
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
                subtitle: item.categoryName.isNotEmpty
                    ? Text(item.categoryName,
                        style: GoogleFonts.inter(
                            fontSize: 11, color: Colors.grey[500]))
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
                      icon: const Icon(Icons.remove_circle_outline_rounded,
                          color: Colors.red, size: 18),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: _isSubmitting
                          ? null
                          : () {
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
                              ' · Short: ${short.toStringAsFixed(3)} ${r.unit}';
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
            enabled: !_isSubmitting,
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
                      onPressed: _isSubmitting
                          ? null
                          : () {
                              _menuSearchCtrl.clear();
                              setState(() => _menuSearchQuery = '');
                            },
                    )
                  : null,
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
          child: StreamBuilder<QuerySnapshot>(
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
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(
                    child: CircularProgressIndicator(color: Color(0xFF8AB4F8)));
              }
              final docs = snap.data?.docs ?? [];
              final filtered = docs.where((d) {
                final raw = d.data();
                final data = raw is Map<String, dynamic>
                    ? raw
                    : raw is Map
                        ? Map<String, dynamic>.from(raw)
                        : <String, dynamic>{};
                final activeRaw = data['isActive'] ?? data['isAvailable'];
                final isActive = activeRaw is bool
                    ? activeRaw
                    : activeRaw == null ||
                        activeRaw.toString().trim().toLowerCase() != 'false';
                if (!isActive) return false;
                final name = (data['name'] ?? '').toString().toLowerCase();
                final cat = (data['category'] ?? '').toString().toLowerCase();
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
                  final raw = d.data();
                  final data = raw is Map<String, dynamic>
                      ? raw
                      : raw is Map
                          ? Map<String, dynamic>.from(raw)
                          : <String, dynamic>{};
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
                    enabled: !_isSubmitting,
                    onAdd: (qty) {
                      if (_isSubmitting) return;
                      setState(() {
                        if (existingIdx >= 0) {
                          _lineItems[existingIdx] = BulkOrderLineItem(
                            menuItemId: d.id,
                            menuItemName: name,
                            categoryName: cat,
                            recipeId: recipeId.isEmpty ? null : recipeId,
                            quantity: qty,
                            unitPrice: price,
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
                      if (_isSubmitting) return;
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
          Text(
            '$_partySize guests',
            style:
                GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const Spacer(),
          _SmallBtn(
            icon: Icons.remove_rounded,
            onTap: (!_isSubmitting && _partySize > 1) ? () => setState(() => _partySize--) : null,
            color: Colors.red,
          ),
          const SizedBox(width: 6),
          _SmallBtn(
            icon: Icons.add_rounded,
            onTap: (!_isSubmitting && _partySize < 500) ? () => setState(() => _partySize++) : null,
            color: Colors.green,
          ),
        ],
      ),
    );
  }

  Widget _buildTableDropdown(bool isDark) {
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
    final entries = _availableTables.entries.toList()
      ..sort((a, b) => (a.value['name'] ?? a.key)
          .toString()
          .compareTo((b.value['name'] ?? b.key).toString()));
    final tableItems = SafeDropdown.uniqueItems(
      <DropdownMenuItem<String>>[
        const DropdownMenuItem<String>(
            value: null, child: Text('No specific table')),
        ...entries.map((e) {
          final name = e.value['name']?.toString() ?? 'Table ${e.key}';
          final seats = e.value['seats']?.toString();
          return DropdownMenuItem<String>(
            value: e.key,
            child: Text('$name${seats != null ? ' ($seats seats)' : ''}'),
          );
        }),
      ],
    );

    return DropdownButtonFormField<String>(
      // ignore: deprecated_member_use
      value: SafeDropdown.value(_selectedTableId, tableItems),
      decoration: _inputDeco(
          hint: 'Select a table (optional)', icon: Icons.table_bar_rounded),
      items: tableItems,
      onChanged: _isSubmitting
          ? null
          : (id) {
              setState(() {
                _selectedTableId = id;
                _selectedTableName = id != null
                    ? (_availableTables[id]?['name']?.toString() ?? 'Table $id')
                    : null;
              });
            },
      isExpanded: true,
      borderRadius: BorderRadius.circular(12),
      dropdownColor: isDark
          ? const Color(0xFF1E1E2E)
          : Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303134)
              : Colors.white,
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

  InputDecoration _inputDeco({required String hint, required IconData icon}) =>
      InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey[400], fontSize: 13),
        prefixIcon: Icon(icon, size: 16, color: Colors.grey[500]),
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
    if (_isSubmitting) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: _eventDate,
      firstDate: TimeUtils.nowQatar(),
      lastDate: TimeUtils.nowQatar().add(const Duration(days: 365 * 2)),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context)
              .colorScheme
              .copyWith(primary: const Color(0xFF8AB4F8)),
        ),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _eventDate = picked);
  }

  Future<void> _pickTime() async {
    if (_isSubmitting) return;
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
    if (picked != null) setState(() => _eventTime = picked);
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
  final void Function(BulkOrder) onEdit;
  final VoidCallback onCancelled;
  final void Function(String) onError;

  const _BulkOrderCard({
    required this.order,
    required this.service,
    required this.branchId,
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
                        Row(
                          children: [
                            Icon(Icons.person_outline_rounded,
                                size: 13, color: Colors.grey[500]),
                            const SizedBox(width: 4),
                            Text(o.customerName,
                                style: GoogleFonts.inter(
                                    fontSize: 12, color: Colors.grey[600])),
                            const SizedBox(width: 12),
                            Icon(Icons.calendar_today_rounded,
                                size: 13, color: Colors.grey[500]),
                            const SizedBox(width: 4),
                            Text(o.eventDateDisplay,
                                style: GoogleFonts.inter(
                                    fontSize: 12, color: Colors.grey[600])),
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
                  ...o.lineItems.map((li) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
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
                              child: Text('${li.quantity}',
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
                      )),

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

                  if (o.advanceDeposit > 0) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        const Icon(Icons.payments_outlined,
                            size: 14, color: Colors.green),
                        const SizedBox(width: 6),
                        Text(
                          'Advance Deposit: ${AppConstants.currencySymbol}${o.advanceDeposit.toStringAsFixed(2)}',
                          style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Colors.green[700]),
                        ),
                        const Spacer(),
                        Text(
                          'Balance Due: ${AppConstants.currencySymbol}${o.remainingBalance.toStringAsFixed(2)}',
                          style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Colors.red[700]),
                        ),
                      ],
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
                            onPressed: () {
                              PrintingService.printBulkOrderReceipt(
                                  context, o, null);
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
                            onPressed: () {
                              PrintingService.printBulkOrderKOT(context, o);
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
                    Row(
                      children: [
                        if (o.isCancelled || o.isFulfilled)
                          const SizedBox.shrink()
                        else
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isBusy ? null : _cancelOrder,
                              icon: const Icon(Icons.cancel_outlined, size: 16),
                              label: Text('Cancel',
                                  style: GoogleFonts.outfit(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.red,
                                side: const BorderSide(color: Colors.red),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                              ),
                            ),
                          ),
                        if (!o.isCancelled && !o.isFulfilled)
                          const SizedBox(width: 12),
                        if (!o.isCancelled && !o.isFulfilled)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed:
                                  _isBusy ? null : () => widget.onEdit(o),
                              icon: const Icon(Icons.edit_rounded, size: 16),
                              label: Text('Edit',
                                  style: GoogleFonts.outfit(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600)),
                              style: OutlinedButton.styleFrom(
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                              ),
                            ),
                          ),
                        if (!o.isCancelled) const SizedBox(width: 12),
                        if (o.isConfirmed)
                          Expanded(
                            flex: 2,
                            child: ElevatedButton.icon(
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
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                              ),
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
                color: Colors.red[850],
              ),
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

  Future<void> _cancelOrder() async {
    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : userScope.userEmail;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(
          children: [
            Icon(Icons.cancel_outlined, color: Colors.red),
            SizedBox(width: 10),
            Text('Cancel Bulk Order'),
          ],
        ),
        content: Text(
          'Cancel "${widget.order.eventName}" for ${widget.order.customerName}?\n\n'
          'All reserved ingredient quantities will be released back to available stock.',
          style: GoogleFonts.inter(fontSize: 14, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10))),
            child: const Text('Cancel Order'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isBusy = true);
    try {
      await widget.service.cancelBulkOrder(
        branchId: widget.branchId,
        orderId: widget.order.id,
        ingredientReservations: widget.order.ingredientReservations,
        cancelledBy: actor,
        reason: 'Cancelled by staff from Bulk Order Panel',
      );
      widget.onCancelled();
    } catch (e) {
      widget.onError('Failed to cancel: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _fulfillOrder() async {
    final balanceDue = widget.order.remainingBalance;
    PosPayment? payment;

    if (balanceDue > 0) {
      payment = await showDialog<PosPayment>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PosPaymentDialog(
          totalAmount: balanceDue,
          branchIds: [widget.branchId],
          returnPaymentOnly: true,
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
      if (payment != null && fulfilledOrderId.isNotEmpty) {
        WalletPosPaymentSettlement().capturePaymentEventually(
          payment: payment,
          branchId: widget.branchId,
          orderId: fulfilledOrderId,
          source: 'bulk_order',
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text(
              'Bulk order fulfilled! Ingredient reservations released.'),
          backgroundColor: Colors.blue[700],
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ));
      }
    } catch (e) {
      widget.onError('Failed to fulfill: $e');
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
  final bool enabled;
  final void Function(int qty) onAdd;
  final VoidCallback onRemove;

  const _MenuPickerTile({
    required this.id,
    required this.name,
    required this.price,
    required this.category,
    required this.recipeId,
    required this.existingQty,
    required this.isDark,
    this.enabled = true,
    required this.onAdd,
    required this.onRemove,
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
    if (widget.existingQty > 0) {
      if (old.existingQty != widget.existingQty) {
        setState(() {
          _qty = widget.existingQty;
        });
      }
    } else if (old.existingQty > 0 && widget.existingQty == 0) {
      // Item was removed or form was reset: reset counter to 1
      setState(() {
        _qty = 1;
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
                onTap: (widget.enabled && _qty > 1)
                    ? () => setState(() => _qty--)
                    : null,
                color: Colors.red,
                size: 32,
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 28,
                child: Text(
                  '$_qty',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                      fontSize: 14, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 6),
              _SmallBtn(
                icon: Icons.add_rounded,
                onTap: (widget.enabled && _qty < 999)
                    ? () => setState(() => _qty++)
                    : null,
                color: Colors.green,
                size: 32,
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: widget.enabled
                    ? () {
                        widget.onAdd(_qty);
                      }
                    : null,
                icon: Icon(
                  Icons.check_circle_rounded,
                  color: widget.enabled
                      ? const Color(0xFF8AB4F8)
                      : Colors.grey[400],
                  size: 22,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Update quantity',
              ),
              const SizedBox(width: 4),
              IconButton(
                onPressed: widget.enabled ? widget.onRemove : null,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: widget.enabled ? Colors.red : Colors.grey[400],
                  size: 20,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Remove',
              ),
            ] else ...[
              _SmallBtn(
                icon: Icons.add_rounded,
                onTap: widget.enabled ? () => widget.onAdd(_qty) : null,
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

// ── Reservation Audit & Stock Lock Recovery Modal ──────────────────────────────

class _ReservationAuditModal extends StatefulWidget {
  final String branchId;
  final BulkOrderService service;
  final void Function(String, {bool isError}) onSnack;

  const _ReservationAuditModal({
    required this.branchId,
    required this.service,
    required this.onSnack,
  });

  @override
  State<_ReservationAuditModal> createState() => _ReservationAuditModalState();
}

class _ReservationAuditModalState extends State<_ReservationAuditModal> {
  bool _isLoading = true;
  bool _isActionBusy = false;
  Map<String, dynamic>? _auditData;
  String? _error;

  @override
  void initState() {
    super.initState();
    _runAudit();
  }

  Future<void> _runAudit() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final res = await widget.service.auditBranchReservations(widget.branchId);
      if (mounted) {
        setState(() {
          _auditData = res;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _recalculateAndSync() async {
    setState(() => _isActionBusy = true);
    try {
      final res =
          await widget.service.recalculateBranchReservations(widget.branchId);
      final scanned = res['scannedOrders'];
      final ingCount = res['reservedIngredientsCount'];
      widget.onSnack(
        'Stock locks recalculated! Scanned $scanned confirmed order(s), updated $ingCount reserved ingredient lock(s).',
      );
      await _runAudit();
    } catch (e) {
      widget.onSnack('Failed to sync stock locks: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  Future<void> _forceUnlockOrder(
    String orderId,
    String eventName, {
    double advanceDeposit = 0.0,
  }) async {
    final hasDeposit = advanceDeposit > 0.0001;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.lock_open_rounded, color: Colors.red),
            const SizedBox(width: 8),
            Text('Force Unlock Order?',
                style: GoogleFonts.outfit(fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Force unlock bulk order "$eventName"?\n\n'
              'This will cancel the order, permanently release all ingredient stock reserved by it, and return any pre-made dish portions back to active POS sales.',
              style: GoogleFonts.inter(fontSize: 13, height: 1.4),
            ),
            if (hasDeposit) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.warning_amber_rounded,
                        color: Colors.red, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'CUSTOMER ADVANCE PAID: QAR ${advanceDeposit.toStringAsFixed(2)}\n'
                        'Cancelling this order will require customer refund or accounting settlement!',
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.red[900],
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Force Unlock & Release'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : userScope.userEmail;

    setState(() => _isActionBusy = true);
    try {
      await widget.service.forceUnlockBulkOrder(
        branchId: widget.branchId,
        bulkOrderId: orderId,
        unlockedBy: actor,
        reason: 'Admin force unlocked from Stock Lock Audit panel',
      );
      widget.onSnack('Bulk order "$eventName" force unlocked and stock released.');
      await _runAudit();
    } catch (e) {
      widget.onSnack('Failed to force unlock order: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  Future<void> _releasePastDue() async {
    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : userScope.userEmail;

    setState(() => _isActionBusy = true);
    try {
      final count = await widget.service.releaseAllStalePastDueReservations(
        branchId: widget.branchId,
        actor: actor,
      );
      if (count > 0) {
        widget.onSnack('Released stock locks for $count past-due bulk order(s).');
      } else {
        widget.onSnack('No past-due bulk order locks found to release.');
      }
      await _runAudit();
    } catch (e) {
      widget.onSnack('Failed to release past-due locks: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  Future<void> _forceResetAllToZero() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.cleaning_services_rounded, color: Colors.red),
            const SizedBox(width: 8),
            Text('Force Reset ALL Locks to 0?',
                style: GoogleFonts.outfit(fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'This will force reset ALL ingredient document reserved stocks AND branch bulk order locks for this branch to 0.0.\n\n'
          '⚠️ Active confirmed bulk orders will be marked as cancelled to prevent phantom re-locking, and any pre-made dish portions will be restored to POS sales stock.\n\n'
          'Pending Central Kitchen stock transfers will be safely preserved.\n\n'
          'Use this if ingredients remain locked due to legacy corrupted data.',
          style: GoogleFonts.inter(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Force Reset to 0'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() => _isActionBusy = true);
    try {
      final count =
          await widget.service.forceClearAllSystemReservations(widget.branchId);
      widget.onSnack(
        'Force reset complete! Cleared reserved stock numbers on $count ingredient document(s).',
      );
      await _runAudit();
    } catch (e) {
      widget.onSnack('Failed to force reset locks: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final userScope = context.read<UserScopeService>();
    final bool canManageLocks = userScope.isSuperAdmin ||
        userScope.isDevAdmin ||
        userScope.role == 'branch_admin' ||
        userScope.can(Permissions.canManageInventory);

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: isDark ? const Color(0xFF242526) : Colors.white,
      child: Container(
        width: 680,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.build_circle_rounded,
                      color: Colors.orange, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ingredient Lock Audit & Recovery',
                        style: GoogleFonts.outfit(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Inspect, recalculate, and release locked bulk order stock.',
                        style: GoogleFonts.inter(
                            fontSize: 12, color: Colors.grey[500]),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isActionBusy ? null : _runAudit,
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: 'Refresh Audit',
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                  tooltip: 'Close',
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 16),

            // Content
            Expanded(
              child: _isLoading
                  ? const Center(
                      child: CircularProgressIndicator(color: Color(0xFF8AB4F8)))
                  : _error != null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline_rounded,
                                  color: Colors.red, size: 48),
                              const SizedBox(height: 12),
                              Text('Audit Failed: $_error',
                                  style: GoogleFonts.inter(
                                      color: Colors.red, fontSize: 13)),
                              const SizedBox(height: 16),
                              ElevatedButton(
                                onPressed: _runAudit,
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        )
                      : _buildAuditContent(isDark, canManageLocks),
            ),

            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 16),

            if (!canManageLocks)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Icon(Icons.lock_rounded, size: 14, color: Colors.grey[500]),
                    const SizedBox(width: 6),
                    Text(
                      'Read-only mode. Inventory Manager or Branch Admin permission required to modify locks.',
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        color: Colors.grey[500],
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                ),
              ),

            // Actions Footer
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed:
                      (_isActionBusy || !canManageLocks) ? null : _releasePastDue,
                  icon: const Icon(Icons.auto_delete_outlined, size: 16),
                  label: Text('Release Past-Due Locks',
                      style: GoogleFonts.outfit(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.orange[800],
                    side: BorderSide(color: Colors.orange.withValues(alpha: 0.5)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: (_isActionBusy || !canManageLocks)
                      ? null
                      : _forceResetAllToZero,
                  icon: const Icon(Icons.cleaning_services_rounded, size: 16),
                  label: Text('Force Reset All to 0',
                      style: GoogleFonts.outfit(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red[700],
                    side: BorderSide(color: Colors.red.withValues(alpha: 0.5)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                  ),
                ),
                const Spacer(),
                ElevatedButton.icon(
                  onPressed: (_isActionBusy || !canManageLocks)
                      ? null
                      : _recalculateAndSync,
                  icon: const Icon(Icons.published_with_changes_rounded,
                      size: 16),
                  label: Text('Recalculate & Sync Locks',
                      style: GoogleFonts.outfit(
                          fontSize: 13, fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8AB4F8),
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAuditContent(bool isDark, bool canManageLocks) {
    final audit = _auditData ?? {};
    final bool hasDiscrepancy = audit['hasDiscrepancy'] == true;
    final Map mismatches = (audit['mismatches'] as Map?) ?? {};
    final List orders = (audit['confirmedOrders'] as List?) ?? [];
    final Map stored = (audit['storedInBranch'] as Map?) ?? {};
    final Map calculated = (audit['calculatedGroundTruth'] as Map?) ?? {};

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Discrepancy Banner
          if (hasDiscrepancy)
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded,
                      color: Colors.red, size: 24),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Phantom Stock Locks / Discrepancies Detected!',
                          style: GoogleFonts.outfit(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${mismatches.length} ingredient lock(s) do not match active confirmed orders. Click "Recalculate & Sync Locks" below to clean up.',
                          style: GoogleFonts.inter(
                              fontSize: 12, color: Colors.red[900]),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // Overview metrics
          Row(
            children: [
              _MetricCard(
                label: 'Active Confirmed Orders',
                value: '${orders.length}',
                icon: Icons.confirmation_number_rounded,
                color: Colors.green,
              ),
              const SizedBox(width: 12),
              _MetricCard(
                label: 'Locked Ingredients',
                value: '${stored.length}',
                icon: Icons.inventory_2_rounded,
                color: Colors.orange,
              ),
              const SizedBox(width: 12),
              _MetricCard(
                label: 'Discrepancies',
                value: '${mismatches.length}',
                icon: Icons.difference_rounded,
                color: mismatches.isEmpty ? Colors.grey : Colors.red,
              ),
            ],
          ),

          const SizedBox(height: 20),

          // Active Confirmed Orders section
          Text('CONFIRMED BULK ORDERS HOLDING RESERVATIONS',
              style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey[500],
                  letterSpacing: 0.5)),
          const SizedBox(height: 10),

          if (orders.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded,
                      color: Colors.grey[500], size: 18),
                  const SizedBox(width: 10),
                  Text('No active confirmed bulk orders for this branch.',
                      style: GoogleFonts.inter(
                          fontSize: 13, color: Colors.grey[600])),
                ],
              ),
            )
          else
            ...orders.map((o) {
              final id = o['id']?.toString() ?? '';
              final name = o['eventName']?.toString() ?? 'Event';
              final customer = o['customerName']?.toString() ?? '';
              final dateDisplay = o['eventDateDisplay']?.toString() ?? '';
              final List reservations = (o['reservations'] as List?) ?? [];
              final bool needsReview = o['needsManagerReview'] == true;
              final double advanceDeposit =
                  (o['advanceDeposit'] as num?)?.toDouble() ?? 0.0;

              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.04)
                      : Colors.grey.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: needsReview
                        ? Colors.orange.withValues(alpha: 0.4)
                        : Colors.grey.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(name,
                                  style: GoogleFonts.outfit(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14)),
                              const SizedBox(width: 8),
                              Text('• $customer',
                                  style: GoogleFonts.inter(
                                      fontSize: 12, color: Colors.grey[500])),
                              if (needsReview) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text('PAST DUE',
                                      style: GoogleFonts.inter(
                                          fontSize: 9,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.orange[800])),
                                ),
                              ],
                              if (advanceDeposit > 0.0001) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.blue.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                      'ADVANCE: QAR ${advanceDeposit.toStringAsFixed(2)}',
                                      style: GoogleFonts.inter(
                                          fontSize: 9,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.blue[800])),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(dateDisplay,
                              style: GoogleFonts.inter(
                                  fontSize: 11, color: Colors.grey[500])),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: reservations
                                .map((r) => Chip(
                                      label: Text(
                                        '${r['ingredientName']} ${r['qty']} ${r['unit']}',
                                        style: GoogleFonts.inter(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.orange[900]),
                                      ),
                                      backgroundColor:
                                          Colors.orange.withValues(alpha: 0.1),
                                      side: BorderSide(
                                          color: Colors.orange
                                              .withValues(alpha: 0.3)),
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                    ))
                                .toList(),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: (_isActionBusy || !canManageLocks)
                          ? null
                          : () => _forceUnlockOrder(id, name,
                              advanceDeposit: advanceDeposit),
                      icon: const Icon(Icons.lock_open_rounded, size: 14),
                      label: Text('Force Unlock',
                          style: GoogleFonts.outfit(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Colors.red),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                      ),
                    ),
                  ],
                ),
              );
            }),

          const SizedBox(height: 20),

          // Locked Stock Comparison section
          Text('STORED BRANCH LOCKS VS GROUND TRUTH',
              style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey[500],
                  letterSpacing: 0.5)),
          const SizedBox(height: 10),

          if (stored.isEmpty && calculated.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('No ingredient stock is currently locked.',
                  style: GoogleFonts.inter(
                      fontSize: 13, color: Colors.grey[600])),
            )
          else
            ...{...stored.keys, ...calculated.keys}.map((ingId) {
              final sVal = (stored[ingId] as double?) ?? 0.0;
              final cVal = (calculated[ingId] as double?) ?? 0.0;
              final isMatch = (sVal - cVal).abs() <= 0.0001;

              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: isMatch
                      ? (isDark
                          ? Colors.white.withValues(alpha: 0.02)
                          : Colors.grey.withValues(alpha: 0.03))
                      : Colors.red.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isMatch
                        ? Colors.grey.withValues(alpha: 0.15)
                        : Colors.red.withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      isMatch
                          ? Icons.check_circle_outline_rounded
                          : Icons.error_outline_rounded,
                      size: 16,
                      color: isMatch ? Colors.green : Colors.red,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(ingId,
                          style: GoogleFonts.inter(
                              fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                    Text('Stored: ${sVal.toStringAsFixed(2)}',
                        style: GoogleFonts.inter(
                            fontSize: 12,
                            color: isMatch ? Colors.grey[600] : Colors.red)),
                    const SizedBox(width: 14),
                    Text('Ground Truth: ${cVal.toStringAsFixed(2)}',
                        style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.green[700])),
                  ],
                ),
              );
            }),

          // Ingredient Document Level Reserved Stocks section
          if ((audit['ingDocReservations'] as Map?)?.isNotEmpty == true) ...[
            const SizedBox(height: 20),
            Text('INGREDIENT DOCUMENT LEVEL RESERVED STOCKS (TRANSFERS / HOLDS)',
                style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.orange[800],
                    letterSpacing: 0.5)),
            const SizedBox(height: 10),
            ...((audit['ingDocReservations'] as Map).values).map((item) {
              final name = item['name']?.toString() ?? '';
              final val = (item['reservedStock'] as double?) ?? 0.0;
              final unit = item['unit']?.toString() ?? '';
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.inventory_2_outlined,
                        size: 16, color: Colors.orange),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(name,
                          style: GoogleFonts.inter(
                              fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                    Text('Doc Reserved: ${val.toStringAsFixed(2)} $unit',
                        style: GoogleFonts.inter(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.orange[900])),
                  ],
                ),
              );
            }),
          ],
          // Recent Audit History Logs
          const SizedBox(height: 20),
          Text('RECENT RECOVERY & RECONCILIATION LOGS',
              style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey[500],
                  letterSpacing: 0.5)),
          const SizedBox(height: 10),
          StreamBuilder<List<Map<String, dynamic>>>(
            stream: widget.service.streamReservationAuditLogs(widget.branchId),
            builder: (context, snap) {
              final logs = snap.data ?? [];
              if (logs.isEmpty) {
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('No recent recovery audit logs.',
                      style: GoogleFonts.inter(
                          fontSize: 12, color: Colors.grey[500])),
                );
              }
              return Column(
                children: logs.take(5).map((log) {
                  final action = (log['action'] ?? '').toString();
                  final actor = (log['actor'] ?? 'System').toString();
                  final details = (log['details'] as Map?) ?? {};
                  final ts = (log['timestamp'] as Timestamp?)?.toDate();
                  final dateStr = ts != null
                      ? '${ts.hour}:${ts.minute.toString().padLeft(2, '0')} · ${ts.day}/${ts.month}/${ts.year}'
                      : 'Just now';

                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.02)
                          : Colors.grey.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.history_toggle_off_rounded,
                            size: 14, color: Colors.blue),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$action by $actor ${details.isNotEmpty ? "($details)" : ""}',
                            style: GoogleFonts.inter(fontSize: 11),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(dateStr,
                            style: GoogleFonts.inter(
                                fontSize: 10, color: Colors.grey[500])),
                      ],
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;

  const _MetricCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value,
                    style: GoogleFonts.outfit(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: color)),
                Text(label,
                    style: GoogleFonts.inter(
                        fontSize: 11, color: Colors.grey[600])),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
