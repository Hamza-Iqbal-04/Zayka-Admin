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
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Models/IngredientModel.dart';
import '../../services/pos/bulk_order_model.dart';
import '../../services/pos/bulk_order_service.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/pos_models.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import '../../Widgets/PrintingService.dart';
import '../../theme/app_theme_tokens.dart';
import 'pos_payment_dialog.dart';

class _BulkOrderTabItem {
  final String label;
  final IconData icon;
  const _BulkOrderTabItem(this.label, this.icon);
}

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

  BulkOrder? _editingOrder;

  // Line items being built
  final List<BulkOrderLineItem> _lineItems = [];
  List<BulkIngredientReservation> _previewReservations = [];
  Map<String, IngredientModel> _previewIngredientModels = {};
  bool _isLoadingPreview = false;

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
      if (mounted) {
        setState(() {
          if (!_tabController.indexIsChanging) {
            _updateStream();
          }
        });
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
      final rawTables = data['Tables'] ?? data['tables'];
      final tables = rawTables is Map<String, dynamic>
          ? Map<String, dynamic>.from(rawTables)
          : (rawTables is Map
              ? rawTables.map((k, v) => MapEntry(k.toString(), v))
              : <String, dynamic>{});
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

  Future<void> _submitOrder() async {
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
    final eventDateTime = TimeUtils.restaurantDateTime(
      _eventDate.year,
      _eventDate.month,
      _eventDate.day,
      _eventTime.hour,
      _eventTime.minute,
    );
    final deposit = double.tryParse(_depositCtrl.text.trim()) ?? 0.0;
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

    setState(() => _isSubmitting = true);
    try {
      if (_editingOrder != null) {
        final newReservations = await _service.updateBulkOrder(
          branchId: _activeBranchId!,
          orderId: _editingOrder!.id,
          eventName: _eventNameCtrl.text.trim(),
          customerName: _customerCtrl.text.trim(),
          customerPhone: _phoneCtrl.text.trim(),
          partySize: _partySize,
          eventDate: eventDateTime,
          tableId: _selectedTableId,
          tableName: _selectedTableName,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          lineItems: List.from(_lineItems),
          advanceDeposit: deposit,
          oldReservations: _editingOrder!.ingredientReservations,
          isConfirmed: _editingOrder!.status == BulkOrderStatus.confirmed,
        );

        if (!mounted) return;
        _showSnack(
          'Bulk order updated! ${newReservations.length} ingredient${newReservations.length == 1 ? '' : 's'} reserved.',
        );
      } else {
        // 1. Create draft
        final orderId = await _service.createBulkOrder(
          branchId: _activeBranchId!,
          eventName: _eventNameCtrl.text.trim(),
          customerName: _customerCtrl.text.trim(),
          customerPhone: _phoneCtrl.text.trim(),
          partySize: _partySize,
          eventDate: eventDateTime,
          tableId: _selectedTableId,
          tableName: _selectedTableName,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          lineItems: List.from(_lineItems),
          advanceDeposit: deposit,
          createdBy: userScope.userIdentifier.isNotEmpty
              ? userScope.userIdentifier
              : userScope.userEmail,
        );

        // 2. Confirm (locks non-perishable ingredients, defers perishable)
        late final List<BulkIngredientReservation> reservations;
        try {
          reservations = await _service.confirmBulkOrder(
            branchId: _activeBranchId!,
            orderId: orderId,
            lineItems: List.from(_lineItems),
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
      _menuSearchQuery = '';
      _editingOrder = null;
    });
  }

  void _editOrder(BulkOrder order) {
    setState(() {
      _editingOrder = order;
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

  Widget _buildReservationSummaryBadge() {
    return StreamBuilder<Map<String, double>>(
      stream: _service.streamIngredientReservationMap(_activeBranchId!),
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
      child: Row(
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: glassBorder.withValues(alpha: 0.6)),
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
                              color: selected ? primary : Colors.transparent,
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
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.max,
                                    children: [
                                      Icon(
                                        tabs[i].icon,
                                        size: 16,
                                        color: selected
                                            ? Colors.white
                                            : colors.textSecondary,
                                      ),
                                      const SizedBox(width: 8),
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
                                            fontSize: 13,
                                            letterSpacing: 0.5,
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
          if (_activeBranchId != null) _buildReservationSummaryBadge(),
        ],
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
                  _isSubmitting ? 'Creating...' : 'Confirm Event Booking',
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
                    onAdd: (qty) {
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
      value: SafeDropdown.value(_selectedTableId, tableItems),
      decoration: _inputDeco(
          hint: 'Select a table (optional)', icon: Icons.table_bar_rounded),
      items: tableItems,
      onChanged: (id) {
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
                                child: Text('',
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
                                '',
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
                                        ? 'All  prepared dishes stored in branch stock (Central Kitchen)'
                                        : ' of  prepared dishes stored in branch stock',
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

  Future<void> _cancelOrder() async {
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
    if (confirmed != true) return;

    setState(() => _isBusy = true);
    try {
      await widget.service.cancelBulkOrder(
        branchId: widget.branchId,
        orderId: widget.order.id,
        ingredientReservations: widget.order.ingredientReservations,
      );
      widget.onCancelled();
    } catch (e) {
      widget.onError('Failed to cancel: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _fulfillOrder() async {
    final hoursUntil =
        widget.order.eventDate.difference(TimeUtils.nowQatar()).inHours;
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
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This order is scheduled for ${widget.order.eventDateDisplay} ($days days away).',
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              const SizedBox(height: 10),
              const Text(
                'Fulfilling now will create the kitchen ticket and place it in the KDS "📅 Scheduled" tab.\n\n'
                'It will NOT clutter the live kitchen cook queue or sound immediate alarms until the prep lead time (2 hours prior to event).',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: Colors.black87,
                ),
              ),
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
    if (old.existingQty != widget.existingQty && widget.existingQty > 0) {
      setState(() {
        _qty = widget.existingQty;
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
