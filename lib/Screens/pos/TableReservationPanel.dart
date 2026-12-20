// lib/Screens/pos/TableReservationPanel.dart
// Table reservation management for POS.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../main.dart';
import '../management/table_data_utils.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/reservation_model.dart';
import '../../services/pos/reservation_service.dart';
import '../../theme/app_theme_tokens.dart';

enum _ReservationTab { today, upcoming, all }

enum _ReservationStatusFilter {
  all('All'),
  upcoming('Upcoming'),
  waiting('Waiting'),
  seated('Seated'),
  closed('Closed');

  const _ReservationStatusFilter(this.label);
  final String label;
}

class TableReservationPanel extends StatefulWidget {
  final void Function(String tableId, String tableName, int partySize)?
      onSeatReservation;
  final VoidCallback? onClose;
  final ReservationService? service;

  const TableReservationPanel({
    super.key,
    this.onSeatReservation,
    this.onClose,
    this.service,
  });

  @override
  State<TableReservationPanel> createState() => _TableReservationPanelState();
}

class _TableReservationPanelState extends State<TableReservationPanel>
    with SingleTickerProviderStateMixin {
  static final List<TextInputFormatter> _phoneFormatters = [
    FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-\s()]')),
  ];

  late final ReservationService _service =
      widget.service ?? ReservationService();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _notesCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();

  late final TabController _tabController;
  _ReservationTab _activeTab = _ReservationTab.today;
  _ReservationStatusFilter _statusFilter = _ReservationStatusFilter.all;
  String _searchQuery = '';
  DateTime _selectedDate = TimeUtils.nowQatar();
  DateTime _lastKnownDay = TimeUtils.nowQatar();
  DateTime? _selectedTimeSlot;
  int _partySize = 2;
  String? _selectedTableId;
  String? _selectedTableName;
  String? _activeBranchId;
  Stream<List<TableReservation>>? _currentStream;
  StreamSubscription<List<TableReservation>>? _availabilitySub;
  List<TableReservation> _availabilityReservations = const [];
  Object? _availabilityError;
  bool _hasReceivedAvailabilityForDate = false;
  Map<String, dynamic> _availableTables = <String, dynamic>{};
  bool _isCreating = false;
  bool _isLoadingTables = true;
  bool _isLoadingAvailability = false;
  int _tableLoadGeneration = 0;
  Timer? _liveClockTimer;
  Timer? _crmDebounce;
  int _crmRequestSeq = 0;
  CustomerReservationProfile? _customerProfile;
  Timer? _pacingDebounce;
  int _pacingRequestSeq = 0;
  KitchenCoverPacingStatus? _pacingStatus;
  TouchKeyboardController? _touchKeyboard;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this)
      ..addListener(_handleTabChange);
    _phoneCtrl.addListener(_onPhoneChanged);
    _selectedTimeSlot = _firstUsableSlot(_selectedDate);
    _liveClockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      final now = TimeUtils.nowQatar();
      if (!_sameDay(now, _lastKnownDay)) {
        _lastKnownDay = now;
        if (_activeBranchId != null) {
          _updateStream();
        }
      }
      setState(() {});
      _repairSelectedAvailability(notify: false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchKeyboard = TouchKeyboardScope.maybeOf(context);
    final pos = context.read<PosService>();
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final branchId = pos.activeBranchId ??
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);

    if (branchId == null || branchId.isEmpty) {
      if (_activeBranchId != null) {
        _availabilitySub?.cancel();
        _availabilitySub = null;
        _crmDebounce?.cancel();
        _pacingDebounce?.cancel();
        setState(() {
          _activeBranchId = null;
          _currentStream = null;
          _availabilityReservations = const [];
          _availabilityError = null;
          _hasReceivedAvailabilityForDate = false;
          _availableTables = <String, dynamic>{};
          _isLoadingTables = false;
          _isLoadingAvailability = false;
          _selectedTableId = null;
          _selectedTableName = null;
          _customerProfile = null;
          _pacingStatus = null;
        });
      }
      return;
    }

    if (branchId != _activeBranchId) {
      _activeBranchId = branchId;
      _customerProfile = null;
      _pacingStatus = null;
      _updateStream();
      _loadTables(branchId);
      _watchAvailability();
      _schedulePacingCheck();
    }
  }

  @override
  void dispose() {
    _liveClockTimer?.cancel();
    _crmDebounce?.cancel();
    _pacingDebounce?.cancel();
    _phoneCtrl.removeListener(_onPhoneChanged);
    _touchKeyboard?.detachIfMatching(_nameCtrl);
    _touchKeyboard?.detachIfMatching(_phoneCtrl);
    _touchKeyboard?.detachIfMatching(_notesCtrl);
    _touchKeyboard?.detachIfMatching(_searchCtrl);
    _tabController
      ..removeListener(_handleTabChange)
      ..dispose();
    _availabilitySub?.cancel();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onPhoneChanged() {
    final phone = _phoneCtrl.text.trim();
    final digitsOnly = phone.replaceAll(RegExp(r'[^0-9]'), '');
    _crmDebounce?.cancel();
    final branchId = _activeBranchId;
    if (branchId == null || branchId.isEmpty || digitsOnly.length < 6) {
      _crmRequestSeq++;
      if (_customerProfile != null && mounted) {
        setState(() => _customerProfile = null);
      }
      return;
    }
    final seq = ++_crmRequestSeq;
    _crmDebounce = Timer(const Duration(milliseconds: 350), () async {
      final profile = await _service.getCustomerReservationProfile(
        branchId: branchId,
        phone: phone,
      );
      if (!mounted || seq != _crmRequestSeq) return;
      setState(() => _customerProfile = profile);
    });
  }

  void _schedulePacingCheck() {
    _pacingDebounce?.cancel();
    final branchId = _activeBranchId;
    final slotDateTime = _selectedReservationDateTime();
    if (branchId == null || branchId.isEmpty || slotDateTime == null) {
      _pacingRequestSeq++;
      if (_pacingStatus != null && mounted) {
        setState(() => _pacingStatus = null);
      }
      return;
    }
    final seq = ++_pacingRequestSeq;
    _pacingDebounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final pacing = await _service.checkKitchenCoverPacing(
          branchId: branchId,
          slot: slotDateTime,
          partySize: _partySize,
        );
        if (!mounted || seq != _pacingRequestSeq) return;
        setState(() => _pacingStatus = pacing);
      } catch (_) {}
    });
  }

  void _handleTabChange() {
    if (!_tabController.indexIsChanging &&
        _activeTab == _ReservationTab.values[_tabController.index]) {
      return;
    }
    final tab = _ReservationTab.values[_tabController.index];
    if (tab == _activeTab) return;
    setState(() {
      _activeTab = tab;
      _updateStream();
    });
  }

  void _updateStream() {
    final branchId = _activeBranchId;
    if (branchId == null || branchId.isEmpty) return;
    switch (_activeTab) {
      case _ReservationTab.today:
        _currentStream = _service.streamTodayReservations(branchId);
        break;
      case _ReservationTab.upcoming:
        _currentStream = _service.streamUpcomingReservations(branchId);
        break;
      case _ReservationTab.all:
        _currentStream = _service.streamAllReservations(branchId);
        break;
    }
  }

  Future<void> _loadTables(String branchId) async {
    if (!mounted) return;
    final generation = ++_tableLoadGeneration;
    setState(() => _isLoadingTables = true);
    final tables = await _service.getAvailableTables(branchId);
    if (!mounted || generation != _tableLoadGeneration) return;
    setState(() {
      _availableTables = tables;
      _isLoadingTables = false;
      if (_selectedTableId != null && !tables.containsKey(_selectedTableId)) {
        _selectedTableId = null;
        _selectedTableName = null;
      }
    });
    _repairSelectedAvailability(notify: false);
  }

  void _watchAvailability() {
    final branchId = _activeBranchId;
    _availabilitySub?.cancel();
    _availabilitySub = null;
    _availabilityReservations = const [];
    _availabilityError = null;
    _hasReceivedAvailabilityForDate = false;

    if (branchId == null || branchId.isEmpty) {
      if (mounted) setState(() => _isLoadingAvailability = false);
      return;
    }

    if (mounted) setState(() => _isLoadingAvailability = true);
    _availabilitySub = _service
        .streamActiveReservationsForDate(branchId, _selectedDate)
        .listen((reservations) {
      if (!mounted) return;
      final isInitialForDate = !_hasReceivedAvailabilityForDate;
      _hasReceivedAvailabilityForDate = true;
      setState(() {
        _availabilityReservations = reservations;
        _availabilityError = null;
        _isLoadingAvailability = false;
      });
      _repairSelectedAvailability(
        notify: !isInitialForDate,
        allowSlotShift: isInitialForDate,
      );
    }, onError: (Object error) {
      debugPrint('TableReservationPanel: availability stream failed: $error');
      if (!mounted) return;
      setState(() {
        _availabilityError = error;
        _isLoadingAvailability = false;
      });
    });
  }

  Future<void> _createReservation() async {
    if (_isCreating) return;
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;
    final branchId = _activeBranchId;
    final tableId = _selectedTableId;
    final timeSlot = _selectedTimeSlot;
    if (branchId == null || branchId.isEmpty) {
      _showNotice('Please select a branch first.');
      return;
    }
    if (tableId == null || tableId.isEmpty) {
      _showNotice('Please select a table.');
      return;
    }
    if (timeSlot == null) {
      _showNotice('Please select a time slot.');
      return;
    }

    final reservationDateTime = TimeUtils.restaurantDateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      timeSlot.hour,
      timeSlot.minute,
    );
    final availability = _tableAvailabilityFor(tableId, reservationDateTime);
    if (!availability.available) {
      _showNotice(
        availability.reason ??
            'That table was just booked. Please choose another slot.',
      );
      _repairSelectedAvailability(notify: false);
      return;
    }
    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : userScope.userEmail;
    final customerName = _nameCtrl.text.trim();
    final tableName = _selectedTableName ?? 'Table $tableId';
    final timeLabel = ReservationTimeSlots.formatSlot(reservationDateTime);

    setState(() => _isCreating = true);
    try {
      await _service.createReservation(
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
        customerName: customerName,
        customerPhone:
            _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        partySize: _partySize,
        dateTime: reservationDateTime,
        notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        createdBy: actor,
      );
      if (!mounted) return;
      _resetForm();
      unawaited(_loadTables(branchId));
      if (!mounted) return;
      final successColor = context.appColors.success;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Reservation created for $customerName at $timeLabel.'),
          behavior: SnackBarBehavior.floating,
          backgroundColor: successColor,
        ),
      );
    } catch (e) {
      debugPrint('TableReservationPanel: create reservation failed: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(ReservationService.displayReservationError(e)),
          title: 'Notice',
        );
      }
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  void _resetForm() {
    _nameCtrl.clear();
    _phoneCtrl.clear();
    _notesCtrl.clear();
    _touchKeyboard?.hide();
    _crmDebounce?.cancel();
    _crmRequestSeq++;
    final now = TimeUtils.nowQatar();
    setState(() {
      _customerProfile = null;
      _partySize = 2;
      _selectedDate = now;
      _selectedTimeSlot = _firstUsableSlot(now);
      _selectedTableId = null;
      _selectedTableName = null;
    });
    _watchAvailability();
    _schedulePacingCheck();
  }

  void _showNotice(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message), title: 'Notice');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _activeBranchId == null
                  ? _buildNoBranchState(colors)
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final compact = constraints.maxWidth < 900;
                        if (compact) {
                          return ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              _buildReservationForm(colors, pinActions: false),
                              const SizedBox(height: 16),
                              SizedBox(
                                height: 620,
                                child: _buildReservationList(colors),
                              ),
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: constraints.maxWidth < 1050
                                  ? 320
                                  : (constraints.maxWidth < 1180 ? 350 : 410),
                              child: _buildReservationForm(
                                colors,
                                pinActions: true,
                              ),
                            ),
                            VerticalDivider(width: 1, color: colors.border),
                            Expanded(child: _buildReservationList(colors)),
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
  // _buildHeader removed

  Widget _buildNoBranchState(AppThemeColors colors) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.storefront_outlined, size: 64, color: colors.textMuted),
            const SizedBox(height: 16),
            Text(
              'No branch selected',
              style: GoogleFonts.outfit(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Please select a branch from the appbar before managing reservations.',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReservationForm(
    AppThemeColors colors, {
    bool pinActions = false,
  }) {
    final fieldsColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
              _SectionTitle(
                icon: Icons.add_circle_outline_rounded,
                title: 'New Reservation',
                subtitle: 'Default hold: 30 min before, 15 min after.',
                colors: colors,
              ),
              const SizedBox(height: 22),
              _buildFieldLabel('Customer Name *', colors),
              const SizedBox(height: 6),
              TextFormField(
                controller: _nameCtrl,
                maxLength: 120,
                onTap: () => TouchKeyboardScope.openFor(
                  context,
                  _nameCtrl,
                  label: 'Customer Name',
                  maxLength: 120,
                ),
                decoration: _inputDecoration(
                  colors,
                  hint: 'e.g. John Smith',
                  icon: Icons.person_outline_rounded,
                  suffixIcon: TouchKeyboardSuffixButton(
                    textController: _nameCtrl,
                    label: 'Customer Name',
                    maxLength: 120,
                  ),
                ),
                validator: (value) {
                  final trimmed = value?.trim() ?? '';
                  if (trimmed.isEmpty) return 'Required';
                  if (trimmed.length > 120) return 'Maximum 120 characters';
                  return null;
                },
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 16),
              _buildFieldLabel('Phone Number', colors),
              const SizedBox(height: 6),
              TextFormField(
                controller: _phoneCtrl,
                maxLength: 30,
                inputFormatters: _phoneFormatters,
                onTap: () => TouchKeyboardScope.openFor(
                  context,
                  _phoneCtrl,
                  label: 'Phone Number',
                  initialSymbols: true,
                  inputFormatters: _phoneFormatters,
                  maxLength: 30,
                ),
                decoration: _inputDecoration(
                  colors,
                  hint: 'Optional',
                  icon: Icons.phone_outlined,
                  suffixIcon: TouchKeyboardSuffixButton(
                    textController: _phoneCtrl,
                    label: 'Phone Number',
                    initialSymbols: true,
                    inputFormatters: _phoneFormatters,
                    maxLength: 30,
                  ),
                ),
                validator: (value) {
                  final trimmed = value?.trim() ?? '';
                  if (trimmed.isNotEmpty && trimmed.length < 3) {
                    return 'Minimum 3 characters';
                  }
                  if (trimmed.length > 30) return 'Maximum 30 characters';
                  return null;
                },
                keyboardType: TextInputType.phone,
              ),
              if (_customerProfile != null &&
                  _customerProfile!.totalBookings > 0) ...[
                const SizedBox(height: 8),
                _buildCustomerCrmBanner(colors, _customerProfile!),
              ],
              const SizedBox(height: 16),
              _buildFieldLabel('Party Size *', colors),
              const SizedBox(height: 6),
              _buildPartySizePicker(colors),
              const SizedBox(height: 12),
              _buildFieldLabel('Date & Time *', colors),
              const SizedBox(height: 6),
              _buildDateTimePickerRow(colors),
              const SizedBox(height: 8),
              _buildDatePicker(colors),
              const SizedBox(height: 8),
              _buildTimeSlotPicker(colors),
              const SizedBox(height: 14),
              _buildFieldLabel('Table *', colors),
              const SizedBox(height: 6),
              _buildTableSelector(colors),
              const SizedBox(height: 16),
              _buildFieldLabel('Notes', colors),
              const SizedBox(height: 6),
              TextFormField(
                controller: _notesCtrl,
                onTap: () => TouchKeyboardScope.openFor(
                  context,
                  _notesCtrl,
                  label: 'Notes',
                  maxLength: 200,
                ),
                decoration: _inputDecoration(
                  colors,
                  hint: 'Special requests, dietary needs...',
                  icon: Icons.notes_rounded,
                  suffixIcon: TouchKeyboardSuffixButton(
                    textController: _notesCtrl,
                    label: 'Notes',
                    maxLength: 200,
                  ),
                ),
                maxLines: 2,
                maxLength: 200,
              ),
              if (!pinActions) ...[
                const SizedBox(height: 22),
                _buildFormActionsRow(colors),
              ],
            ],
          );

    if (!pinActions) {
      return Container(
        color: colors.surface,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Form(
            key: _formKey,
            child: fieldsColumn,
          ),
        ),
      );
    }

    return Container(
      color: colors.surface,
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
                child: fieldsColumn,
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(22, 12, 22, 16),
              decoration: BoxDecoration(
                color: colors.surface,
                border: Border(top: BorderSide(color: colors.border)),
              ),
              child: _buildFormActionsRow(colors),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFormActionsRow(AppThemeColors colors) {
    return Row(
      children: [
        OutlinedButton.icon(
          onPressed: _isCreating ? null : _resetForm,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text(
            'Reset',
            style: GoogleFonts.outfit(
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(86, 52),
            foregroundColor: colors.textSecondary,
            side: BorderSide(color: colors.border),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SizedBox(
            height: 52,
            child: FilledButton.icon(
              onPressed: _isCreating ? null : _createReservation,
              icon: _isCreating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.event_available_rounded, size: 20),
              label: Text(
                _isCreating ? 'Creating...' : 'Create Reservation',
                style: GoogleFonts.outfit(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: AppThemeColors.readableOn(colors.primary),
                disabledBackgroundColor: colors.primary.withValues(alpha: 0.45),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildReservationList(AppThemeColors colors) {
    final stream = _currentStream;
    return Container(
      color: colors.pageBackground,
      child: Column(
        children: [
          Container(
            color: colors.surface,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 460;
                return Row(
                  children: [
                    Expanded(
                      child: TabBar(
                        controller: _tabController,
                        isScrollable: narrow,
                        tabAlignment: narrow ? TabAlignment.start : null,
                        indicatorColor: colors.primary,
                        labelColor: colors.primary,
                        unselectedLabelColor: colors.textMuted,
                        labelStyle: GoogleFonts.outfit(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                        tabs: const [
                          Tab(text: 'Today'),
                          Tab(text: 'Upcoming'),
                          Tab(text: 'All'),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh reservations & tables',
                      onPressed: () {
                        final branchId = _activeBranchId;
                        if (branchId == null) return;
                        setState(() => _updateStream());
                        _loadTables(branchId);
                        _watchAvailability();
                      },
                      icon: Icon(
                        Icons.refresh_rounded,
                        size: 20,
                        color: colors.textSecondary,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 14),
                      child: _HeaderBadge(
                        icon: Icons.schedule_rounded,
                        label: _todayDateString(),
                        color: colors.textPrimary,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border(
                top: BorderSide(color: colors.border.withValues(alpha: 0.6)),
                bottom: BorderSide(color: colors.border),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _searchCtrl,
                  onTap: () => TouchKeyboardScope.openFor(
                    context,
                    _searchCtrl,
                    label: 'Search Reservations',
                    onChanged: (v) => setState(() => _searchQuery = v),
                  ),
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search guest, phone, table, or booking ID...',
                    hintStyle:
                        TextStyle(color: colors.textMuted, fontSize: 13),
                    prefixIcon: Icon(Icons.search_rounded,
                        size: 18, color: colors.textMuted),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_searchQuery.isNotEmpty)
                          IconButton(
                            tooltip: 'Clear search',
                            icon: Icon(Icons.close_rounded,
                                size: 17, color: colors.textMuted),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          ),
                        TouchKeyboardSuffixButton(
                          textController: _searchCtrl,
                          label: 'Search Reservations',
                          onChanged: (v) => setState(() => _searchQuery = v),
                        ),
                      ],
                    ),
                    filled: true,
                    fillColor: colors.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.primary, width: 1.4),
                    ),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _ReservationStatusFilter.values.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final filter = _ReservationStatusFilter.values[index];
                      final selected = _statusFilter == filter;
                      return ChoiceChip(
                        showCheckmark: false,
                        selected: selected,
                        label: Text(filter.label),
                        selectedColor: colors.primary,
                        backgroundColor: colors.surfaceSubtle,
                        visualDensity: VisualDensity.compact,
                        labelStyle: GoogleFonts.inter(
                          fontSize: 12,
                          fontWeight:
                              selected ? FontWeight.w800 : FontWeight.w600,
                          color: selected
                              ? AppThemeColors.readableOn(colors.primary)
                              : colors.textSecondary,
                        ),
                        side: BorderSide(
                          color: selected ? colors.primary : colors.border,
                        ),
                        onSelected: (_) =>
                            setState(() => _statusFilter = filter),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: stream == null
                ? _buildEmptyState(colors, 'No branch selected',
                    'Select a branch to load reservations.')
                : StreamBuilder<List<TableReservation>>(
                    stream: stream,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting &&
                          !snapshot.hasData) {
                        return Center(
                          child: CircularProgressIndicator(
                            color: colors.primary,
                          ),
                        );
                      }
                      if (snapshot.hasError) {
                        return _buildErrorState(colors, snapshot.error);
                      }
                      final allReservations = snapshot.data ?? const [];
                      if (allReservations.isEmpty) {
                        return _buildEmptyState(
                          colors,
                          'No reservations',
                          'Create a reservation from the form.',
                        );
                      }
                      final reservations =
                          _filterReservations(allReservations);
                      if (reservations.isEmpty) {
                        return _buildFilteredEmptyState(colors);
                      }
                      return RefreshIndicator(
                        color: colors.primary,
                        onRefresh: () async {
                          final branchId = _activeBranchId;
                          if (branchId != null) {
                            await _loadTables(branchId);
                            _watchAvailability();
                          }
                        },
                        child: ListView.separated(
                          padding: const EdgeInsets.all(18),
                          itemCount: reservations.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 12),
                          itemBuilder: (context, index) => _ReservationCard(
                            reservation: reservations[index],
                            branchId: _activeBranchId!,
                            service: _service,
                            onSeatReservation: (reservation) {
                              try {
                                final pos = context.read<PosService>();
                                if (pos.selectedTableId != null &&
                                    pos.selectedTableId != reservation.tableId &&
                                    pos.cartItems.isNotEmpty) {
                                  pos.clearCartItemsOnly();
                                }
                                pos.setCustomer(
                                  reservation.customerName,
                                  phone: reservation.customerPhone,
                                  clearEmail: true,
                                );
                                pos.setSelectedReservationId(reservation.id);
                              } catch (_) {}
                              widget.onSeatReservation?.call(
                                reservation.tableId,
                                reservation.effectiveTableIds.length > 1
                                    ? reservation.effectiveTableNames.join(' + ')
                                    : reservation.tableName,
                                reservation.partySize,
                              );
                              if (widget.onSeatReservation != null &&
                                  widget.onClose == null &&
                                  Navigator.canPop(context)) {
                                Navigator.pop(context);
                              }
                            },
                            onRefreshTables: () {
                              final branchId = _activeBranchId;
                              if (branchId != null) _loadTables(branchId);
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  List<TableReservation> _filterReservations(List<TableReservation> source) {
    final query = _searchQuery.trim().toLowerCase();
    return source.where((r) {
      final statusMatches = switch (_statusFilter) {
        _ReservationStatusFilter.all => true,
        _ReservationStatusFilter.upcoming => r.isUpcoming && !r.isGuestWaiting,
        _ReservationStatusFilter.waiting => r.isGuestWaiting,
        _ReservationStatusFilter.seated => r.isSeated,
        _ReservationStatusFilter.closed => r.isTerminal,
      };
      if (!statusMatches) return false;
      if (query.isEmpty) return true;
      return r.customerName.toLowerCase().contains(query) ||
          (r.customerPhone?.toLowerCase().contains(query) ?? false) ||
          r.tableDisplayLabel.toLowerCase().contains(query) ||
          r.tableName.toLowerCase().contains(query) ||
          (r.eventName?.toLowerCase().contains(query) ?? false) ||
          (r.bookingId?.toLowerCase().contains(query) ?? false) ||
          r.id.toLowerCase().contains(query) ||
          (r.notes?.toLowerCase().contains(query) ?? false);
    }).toList();
  }

  Widget _buildFilteredEmptyState(AppThemeColors colors) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.filter_list_off_rounded,
                size: 64, color: colors.textMuted),
            const SizedBox(height: 14),
            Text(
              'No matching reservations',
              style: GoogleFonts.outfit(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Try clearing the search query or switching status filter.',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(color: colors.textSecondary),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () {
                _searchCtrl.clear();
                setState(() {
                  _searchQuery = '';
                  _statusFilter = _ReservationStatusFilter.all;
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

  Widget _buildCustomerCrmBanner(
    AppThemeColors colors,
    CustomerReservationProfile profile,
  ) {
    final bool highRisk = profile.isHighRiskNoShow;
    final bool vip = profile.isVip;
    final Color accent = highRisk
        ? colors.danger
        : vip
            ? colors.success
            : colors.info;
    final IconData icon = highRisk
        ? Icons.warning_amber_rounded
        : vip
            ? Icons.workspace_premium_rounded
            : Icons.history_rounded;
    final String text = highRisk
        ? 'High no-show risk: ${profile.noShowCount}/${profile.totalBookings} no-shows (${(profile.noShowRate * 100).round()}%)'
        : vip
            ? 'VIP guest • ${profile.completedCount} completed visits'
            : 'Returning guest • ${profile.totalBookings} past bookings (${profile.completedCount} completed)';
    return _InlineNotice(
      colors: colors,
      icon: icon,
      text: text,
      accentColor: accent,
    );
  }

  Widget _buildFieldLabel(String text, AppThemeColors colors) {
    return Text(
      text,
      style: GoogleFonts.inter(
        fontSize: 12,
        fontWeight: FontWeight.w800,
        color: colors.textSecondary,
      ),
    );
  }

  InputDecoration _inputDecoration(
    AppThemeColors colors, {
    required String hint,
    required IconData icon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: colors.textMuted, fontSize: 14),
      prefixIcon: Icon(icon, size: 18, color: colors.textMuted),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: colors.surfaceSubtle,
      counterStyle: TextStyle(color: colors.textMuted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.primary, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.danger),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    );
  }

  Widget _buildPartySizePicker(AppThemeColors colors) {
    return _FormShell(
      colors: colors,
      child: Row(
        children: [
          Icon(Icons.group_outlined, size: 18, color: colors.textMuted),
          const SizedBox(width: 10),
          Text(
            '$_partySize ${_partySize == 1 ? 'guest' : 'guests'}',
            style: GoogleFonts.outfit(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: colors.textPrimary,
            ),
          ),
          const Spacer(),
          _SmallIconButton(
            icon: Icons.remove_rounded,
            color: colors.danger,
            onTap: _partySize > 1
                ? () {
                    setState(() => _partySize = _partySize - 1);
                    _schedulePacingCheck();
                  }
                : null,
          ),
          const SizedBox(width: 8),
          _SmallIconButton(
            icon: Icons.add_rounded,
            color: colors.success,
            onTap: _partySize < 500
                ? () {
                    setState(() => _partySize = _partySize + 1);
                    _schedulePacingCheck();
                  }
                : null,
          ),
        ],
      ),
    );
  }

  Future<void> _pickReservationDate() async {
    final now = TimeUtils.nowQatar();
    final today = TimeUtils.restaurantDateTime(now.year, now.month, now.day);
    final initial = _selectedDate.isBefore(today) ? today : _selectedDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
      helpText: 'Select reservation date',
    );
    if (picked == null || !mounted) return;
    final date = TimeUtils.restaurantDateTime(
      picked.year,
      picked.month,
      picked.day,
    );
    final prevSlot = _selectedTimeSlot;
    DateTime? nextSlot;
    if (prevSlot != null) {
      final candidate = TimeUtils.restaurantDateTime(
        date.year,
        date.month,
        date.day,
        prevSlot.hour,
        prevSlot.minute,
      );
      if (candidate.isAfter(TimeUtils.nowQatar())) {
        nextSlot = candidate;
      }
    }
    setState(() {
      _selectedDate = date;
      _selectedTimeSlot = nextSlot ??
          _firstUsableSlot(
            date,
            tableId: _selectedTableId,
          );
    });
    _watchAvailability();
    _schedulePacingCheck();
  }

  Future<void> _pickReservationTime() async {
    final now = TimeUtils.nowQatar();
    final fallback = _selectedTimeSlot ??
        _firstUsableSlot(_selectedDate, tableId: _selectedTableId) ??
        now.add(const Duration(hours: 1));
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: fallback.hour, minute: fallback.minute),
      helpText: 'Select reservation time',
    );
    if (picked == null || !mounted) return;
    final candidate = TimeUtils.restaurantDateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      picked.hour,
      picked.minute,
    );
    if (!candidate.isAfter(now)) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Please pick a future time for this date.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    if (_selectedTableId != null && _selectedTableId!.isNotEmpty) {
      final availability = _tableAvailabilityFor(_selectedTableId!, candidate);
      if (!availability.available) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              availability.reason ??
                  'Selected table is not available at ${ReservationTimeSlots.formatSlot(candidate)}.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
    setState(() => _selectedTimeSlot = candidate);
    _schedulePacingCheck();
  }

  Widget _buildDateTimePickerRow(AppThemeColors colors) {
    final now = TimeUtils.nowQatar();
    final quickDates = List.generate(
      8,
      (index) => TimeUtils.restaurantDateTime(
        now.year,
        now.month,
        now.day + index,
      ),
    );
    final isSelectedInQuickList =
        quickDates.any((d) => _sameDay(d, _selectedDate));
    final slots = ReservationTimeSlots.getSlotsForDate(_selectedDate);
    final isCustomTimeSelected = _selectedTimeSlot != null &&
        !slots.any((slot) =>
            slot.hour == _selectedTimeSlot!.hour &&
            slot.minute == _selectedTimeSlot!.minute);
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('reservation-date-picker-btn'),
            onPressed: _pickReservationDate,
            icon: Icon(Icons.calendar_month_rounded,
                size: 16, color: colors.primary),
            label: Text(
              _sameDay(_selectedDate, now)
                  ? 'Today · ${_shortDate(_selectedDate)}'
                  : '${_shortDate(_selectedDate)}, ${_selectedDate.year}',
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              minimumSize: const Size(0, 38),
              backgroundColor: !isSelectedInQuickList
                  ? colors.primary.withValues(alpha: 0.1)
                  : colors.surfaceSubtle,
              side: BorderSide(
                color: !isSelectedInQuickList ? colors.primary : colors.border,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('reservation-time-picker-btn'),
            onPressed: _pickReservationTime,
            icon: Icon(Icons.access_time_rounded,
                size: 16, color: colors.primary),
            label: Text(
              _selectedTimeSlot != null
                  ? ReservationTimeSlots.formatSlot(_selectedTimeSlot!)
                  : 'Pick time',
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              minimumSize: const Size(0, 38),
              backgroundColor: isCustomTimeSelected
                  ? colors.primary.withValues(alpha: 0.1)
                  : colors.surfaceSubtle,
              side: BorderSide(
                color: isCustomTimeSelected ? colors.primary : colors.border,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDatePicker(AppThemeColors colors) {
    final now = TimeUtils.nowQatar();
    final quickDates = List.generate(
      8,
      (index) => TimeUtils.restaurantDateTime(
        now.year,
        now.month,
        now.day + index,
      ),
    );
    return SizedBox(
      height: 36,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: quickDates.length,
        itemBuilder: (context, index) {
          final date = quickDates[index];
          final selected = _sameDay(date, _selectedDate);
          final label = index == 0
              ? 'Today'
              : index == 1
                  ? 'Tomorrow'
                  : _shortDate(date);
          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              selected: selected,
              label: Text(label),
              selectedColor: colors.primary,
              backgroundColor: colors.surfaceSubtle,
              labelStyle: GoogleFonts.outfit(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected
                    ? AppThemeColors.readableOn(colors.primary)
                    : colors.textSecondary,
              ),
              side: BorderSide(
                color: selected ? colors.primary : colors.border,
              ),
              onSelected: (_) {
                final prevSlot = _selectedTimeSlot;
                DateTime? nextSlot;
                if (prevSlot != null) {
                  final candidate = TimeUtils.restaurantDateTime(
                    date.year,
                    date.month,
                    date.day,
                    prevSlot.hour,
                    prevSlot.minute,
                  );
                  if (candidate.isAfter(TimeUtils.nowQatar())) {
                    nextSlot = candidate;
                  }
                }
                setState(() {
                  _selectedDate = date;
                  _selectedTimeSlot = nextSlot ??
                      _firstUsableSlot(
                        date,
                        tableId: _selectedTableId,
                      );
                });
                _watchAvailability();
                _schedulePacingCheck();
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildTimeSlotPicker(AppThemeColors colors) {
    final slots = ReservationTimeSlots.getSlotsForDate(_selectedDate);
    final notice = _timeSlotNotice();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 36,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: slots.length,
            itemBuilder: (context, index) {
              final slot = slots[index];
              final availability = _slotAvailability(slot);
              final disabled = !availability.available;
              final selected = _selectedTimeSlot != null &&
                  _selectedTimeSlot!.hour == slot.hour &&
                  _selectedTimeSlot!.minute == slot.minute;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Tooltip(
                  message: availability.reason ?? 'Available',
                  child: ChoiceChip(
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    selected: selected && !disabled,
                    label: Text(ReservationTimeSlots.formatSlot(slot)),
                    selectedColor: colors.primary,
                    backgroundColor: colors.surfaceSubtle,
                    disabledColor: colors.surfaceSubtle.withValues(alpha: 0.55),
                    labelStyle: GoogleFonts.inter(
                      fontSize: 11.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: disabled
                          ? colors.textMuted.withValues(alpha: 0.55)
                          : selected
                              ? AppThemeColors.readableOn(colors.primary)
                              : colors.textSecondary,
                    ),
                    side: BorderSide(
                      color: selected && !disabled
                          ? colors.primary
                          : disabled
                              ? colors.border.withValues(alpha: 0.45)
                              : colors.border,
                    ),
                    onSelected: disabled
                        ? null
                        : (_) {
                            setState(() => _selectedTimeSlot = slot);
                            _schedulePacingCheck();
                          },
                  ),
                ),
              );
            },
          ),
        ),
        if (notice != null) ...[
          const SizedBox(height: 8),
          _InlineNotice(
            colors: colors,
            icon: Icons.info_outline_rounded,
            text: notice,
          ),
        ],
        if (_pacingStatus != null &&
            (_pacingStatus!.isThrottled || _pacingStatus!.bookedCovers > 0)) ...[
          const SizedBox(height: 8),
          _InlineNotice(
            colors: colors,
            icon: _pacingStatus!.isThrottled
                ? Icons.local_fire_department_rounded
                : Icons.kitchen_rounded,
            text: _pacingStatus!.message,
            accentColor:
                _pacingStatus!.isThrottled ? colors.warning : colors.info,
          ),
        ],
      ],
    );
  }

  Widget _buildTableSelector(AppThemeColors colors) {
    if (_isLoadingTables) {
      return LinearProgressIndicator(color: colors.primary);
    }
    if (_availableTables.isEmpty) {
      return _InlineNotice(
        colors: colors,
        icon: Icons.warning_amber_rounded,
        text: 'No tables configured for this branch.',
      );
    }

    final tableList = _availableTables.entries.toList()
      ..sort((a, b) =>
          _tableName(a.key, a.value).compareTo(_tableName(b.key, b.value)));
    final tableItems = SafeDropdown.uniqueItems(
      tableList.map((entry) {
        final table = _tableMap(entry.value);
        final name = _tableName(entry.key, table);
        final seats = TableDataUtils.parseSeats(
          table['seats'] ?? table['capacity'] ?? table['seatCount'],
        );
        final status =
            (table['status'] ?? 'available').toString().toLowerCase();
        final capacityBlocked =
            seats != null && seats > 0 && _partySize > seats;
        final selectedDateTime = _selectedReservationDateTime();
        final checkLiveTableStatus = selectedDateTime == null ||
            ReservationService.shouldHoldTableWindow(
              selectedDateTime,
              durationMinutes: ReservationService.defaultDurationMinutes,
            );
        final unavailable = checkLiveTableStatus &&
            (status == 'occupied' || status == 'dirty');
        final conflict = selectedDateTime == null
            ? null
            : _reservationConflictFor(entry.key, selectedDateTime);
        final enabled = !capacityBlocked && !unavailable && conflict == null;
        return DropdownMenuItem<String>(
          value: entry.key,
          enabled: enabled,
          child: Opacity(
            opacity: enabled ? 1 : 0.52,
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: _statusColor(colors, status),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.outfit(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (seats != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    '$seats seats',
                    style: TextStyle(
                      color: capacityBlocked ? colors.danger : colors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
                if (status != 'available') ...[
                  const SizedBox(width: 8),
                  _TinyPill(
                    label: status == 'dirty' ? 'Cleaning' : status,
                    color: _statusColor(colors, status),
                  ),
                ],
                if (conflict != null) ...[
                  const SizedBox(width: 8),
                  _TinyPill(
                    label: 'Booked ${conflict.timeDisplay}',
                    color: colors.warning,
                  ),
                ],
              ],
            ),
          ),
        );
      }),
    );

    final selectedTable = _selectedTableId == null
        ? null
        : _tableMap(_availableTables[_selectedTableId]);
    final selectedStatus =
        (selectedTable?['status'] ?? 'available').toString().toLowerCase();
    final selectedSeats = TableDataUtils.parseSeats(
      selectedTable?['seats'] ??
          selectedTable?['capacity'] ??
          selectedTable?['seatCount'],
    );
    final hasCapacityWarning = selectedSeats != null &&
        selectedSeats > 0 &&
        _partySize > selectedSeats;
    final selectedDateTime = _selectedReservationDateTime();
    final selectedConflict =
        _selectedTableId == null || selectedDateTime == null
            ? null
            : _reservationConflictFor(_selectedTableId!, selectedDateTime);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<String>(
          value: SafeDropdown.value(_selectedTableId, tableItems),
          decoration: _inputDecoration(
            colors,
            hint: 'Select a table',
            icon: Icons.table_bar_rounded,
          ),
          dropdownColor: colors.surfaceRaised,
          isExpanded: true,
          borderRadius: BorderRadius.circular(12),
          items: tableItems,
          onChanged: (id) {
            setState(() {
              _selectedTableId = id;
              _selectedTableName =
                  id == null ? null : _tableName(id, _availableTables[id]);
              final selectedDt = _selectedReservationDateTime();
              if (id != null &&
                  _selectedTimeSlot != null &&
                  selectedDt != null &&
                  (_reservationConflictFor(id, selectedDt) != null ||
                      _isTableLiveBlockedAt(id, selectedDt))) {
                _selectedTimeSlot =
                    _firstUsableSlot(_selectedDate, tableId: id);
              }
            });
            _schedulePacingCheck();
          },
        ),
        if (selectedTable != null &&
            (hasCapacityWarning ||
                selectedStatus == 'reserved' ||
                selectedConflict != null)) ...[
          const SizedBox(height: 8),
          _InlineNotice(
            colors: colors,
            icon: hasCapacityWarning
                ? Icons.group_off_rounded
                : Icons.event_busy_rounded,
            text: hasCapacityWarning
                ? 'Party size exceeds selected table capacity.'
                : selectedConflict != null
                    ? 'This table is already booked from ${selectedConflict.setupBufferMinutes > 0 ? '${selectedConflict.setupStartDisplay} (${selectedConflict.timeDisplay} event)' : selectedConflict.timeDisplay}. Choose another slot.'
                    : 'This table is currently held for a reservation.',
          ),
        ],
      ],
    );
  }

  Widget _buildEmptyState(
    AppThemeColors colors,
    String title,
    String subtitle,
  ) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.event_busy_rounded, size: 72, color: colors.textMuted),
            const SizedBox(height: 16),
            Text(
              title,
              style: GoogleFonts.outfit(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState(AppThemeColors colors, Object? error) {
    debugPrint('TableReservationPanel: reservation stream failed: $error');
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _InlineNotice(
              colors: colors,
              icon: Icons.error_outline_rounded,
              text:
                  'Could not load reservations. ${PosService.displayTableActionError(error)}',
              accentColor: colors.danger,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () {
                final branchId = _activeBranchId;
                if (branchId == null) return;
                setState(() => _updateStream());
                _loadTables(branchId);
                _watchAvailability();
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }

  bool _isTableLiveBlockedAt(String tableId, DateTime slot) {
    final table = _tableMap(_availableTables[tableId]);
    if (table.isEmpty) return false;
    final status = (table['status'] ?? 'available').toString().toLowerCase();
    if (status != 'occupied' && status != 'dirty') return false;
    return ReservationService.shouldHoldTableWindow(
      slot,
      durationMinutes: ReservationService.defaultDurationMinutes,
    );
  }

  DateTime? _firstUsableSlot(DateTime date, {String? tableId}) {
    final now = TimeUtils.nowQatar();
    for (final slot in ReservationTimeSlots.getSlotsForDate(date)) {
      final concreteSlot = TimeUtils.restaurantDateTime(
        date.year,
        date.month,
        date.day,
        slot.hour,
        slot.minute,
      );
      if (!concreteSlot.isAfter(now)) continue;
      if (tableId != null &&
          (_reservationConflictFor(tableId, concreteSlot) != null ||
              _isTableLiveBlockedAt(tableId, concreteSlot))) {
        continue;
      }
      if (!concreteSlot.isBefore(now.add(const Duration(minutes: 20)))) {
        return slot;
      }
    }
    for (final slot in ReservationTimeSlots.getSlotsForDate(date)) {
      final concreteSlot = TimeUtils.restaurantDateTime(
        date.year,
        date.month,
        date.day,
        slot.hour,
        slot.minute,
      );
      if (!concreteSlot.isAfter(now)) continue;
      if (tableId != null &&
          (_reservationConflictFor(tableId, concreteSlot) != null ||
              _isTableLiveBlockedAt(tableId, concreteSlot))) {
        continue;
      }
      return slot;
    }
    return null;
  }

  DateTime? _selectedReservationDateTime() {
    final slot = _selectedTimeSlot;
    if (slot == null) return null;
    return TimeUtils.restaurantDateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      slot.hour,
      slot.minute,
    );
  }

  ReservationSlotAvailability _slotAvailability(DateTime slot) {
    final concreteSlot = TimeUtils.restaurantDateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      slot.hour,
      slot.minute,
    );
    if (!concreteSlot.isAfter(TimeUtils.nowQatar())) {
      return ReservationSlotAvailability(
        slot: concreteSlot,
        available: false,
        reason: 'This time has already passed.',
      );
    }
    final tableId = _selectedTableId;
    if (tableId == null || tableId.isEmpty) {
      return ReservationSlotAvailability(slot: concreteSlot, available: true);
    }
    if (_isTableLiveBlockedAt(tableId, concreteSlot)) {
      final table = _tableMap(_availableTables[tableId]);
      final status = (table['status'] ?? 'available').toString().toLowerCase();
      return ReservationSlotAvailability(
        slot: concreteSlot,
        available: false,
        reason: status == 'dirty'
            ? '${_selectedTableName ?? 'Selected table'} needs cleaning before it can be reserved now.'
            : '${_selectedTableName ?? 'Selected table'} is currently occupied.',
      );
    }
    final conflict = _reservationConflictFor(tableId, concreteSlot);
    if (conflict != null) {
      final startText = conflict.setupBufferMinutes > 0
          ? '${conflict.setupStartDisplay} (${conflict.timeDisplay} event)'
          : conflict.timeDisplay;
      return ReservationSlotAvailability(
        slot: concreteSlot,
        available: false,
        conflict: conflict,
        reason:
            '${conflict.tableDisplayLabel} is already booked from $startText to ${ReservationTimeSlots.formatSlot(conflict.endTime)}.',
      );
    }
    return ReservationSlotAvailability(slot: concreteSlot, available: true);
  }

  ReservationTableAvailability _tableAvailabilityFor(
    String tableId,
    DateTime dateTime,
  ) {
    final table = _tableMap(_availableTables[tableId]);
    final tableName = _tableName(tableId, table);
    if (table.isEmpty) {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        reason: 'Selected table no longer exists.',
      );
    }

    final seats = TableDataUtils.parseSeats(
      table['seats'] ?? table['capacity'] ?? table['seatCount'],
    );
    if (seats != null && seats > 0 && _partySize > seats) {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        reason: 'Party size exceeds selected table capacity.',
      );
    }

    final status = (table['status'] ?? 'available').toString().toLowerCase();
    final checkLiveTableStatus = ReservationService.shouldHoldTableWindow(
      dateTime,
      durationMinutes: ReservationService.defaultDurationMinutes,
    );
    if (checkLiveTableStatus && status == 'occupied') {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        reason: 'This table is currently occupied.',
      );
    }
    if (checkLiveTableStatus && status == 'dirty') {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        reason: 'This table needs cleaning before it can be reserved.',
      );
    }

    final conflict = _reservationConflictFor(tableId, dateTime);
    if (conflict != null) {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        conflict: conflict,
        reason:
            'That table was just booked for ${conflict.timeDisplay}. Please choose another slot.',
      );
    }
    return ReservationTableAvailability(
      tableId: tableId,
      tableName: tableName,
      available: true,
    );
  }

  TableReservation? _reservationConflictFor(
    String tableId,
    DateTime dateTime,
  ) {
    return ReservationService.firstConflictForWindow(
      reservations: _availabilityReservations,
      tableId: tableId,
      dateTime: dateTime,
      durationMinutes: ReservationService.defaultDurationMinutes,
    );
  }

  String? _timeSlotNotice() {
    if (_isLoadingAvailability) return 'Checking reservation availability...';
    if (_availabilityError != null) {
      return 'Could not refresh live availability. Create will still verify before saving.';
    }
    final selectedDt = _selectedReservationDateTime();
    final hasFutureCustomTime =
        selectedDt != null && selectedDt.isAfter(TimeUtils.nowQatar());
    if (_sameDay(_selectedDate, TimeUtils.nowQatar()) &&
        _firstUsableSlot(_selectedDate) == null &&
        !hasFutureCustomTime) {
      return 'All slots for today have passed. Choose Tomorrow or a later date.';
    }
    if (_selectedTableId == null) {
      return 'Select a table to see booked time slots.';
    }
    return null;
  }

  void _repairSelectedAvailability({
    required bool notify,
    bool allowSlotShift = false,
  }) {
    if (!mounted) return;
    final tableId = _selectedTableId;
    final dateTime = _selectedReservationDateTime();
    if (tableId == null || dateTime == null) return;
    final availability = _tableAvailabilityFor(tableId, dateTime);
    if (availability.available) return;
    if (allowSlotShift) {
      final fallbackSlot = _firstUsableSlot(_selectedDate, tableId: tableId);
      if (fallbackSlot != null) {
        setState(() => _selectedTimeSlot = fallbackSlot);
        _schedulePacingCheck();
        return;
      }
    }
    setState(() {
      _selectedTableId = null;
      _selectedTableName = null;
    });
    if (notify) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            availability.reason ??
                'That table was just booked. Please choose another slot.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  String _todayDateString() {
    final now = TimeUtils.nowQatar();
    return '${_shortDate(now)}, ${now.year}';
  }

  String _shortDate(DateTime date) {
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
      'Dec'
    ];
    return '${months[date.month]} ${date.day}';
  }

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  Map<String, dynamic> _tableMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return raw.map((k, v) => MapEntry(k.toString(), v));
    return const <String, dynamic>{};
  }

  String _tableName(String tableId, dynamic raw) {
    final table = _tableMap(raw);
    return table['name']?.toString().trim().isNotEmpty == true
        ? table['name'].toString().trim()
        : 'Table $tableId';
  }

  Color _statusColor(AppThemeColors colors, String status) {
    switch (status) {
      case 'occupied':
        return colors.danger;
      case 'reserved':
        return colors.warning;
      case 'dirty':
        return const Color(0xFF8B5E34);
      default:
        return colors.success;
    }
  }
}

class _ReservationCard extends StatefulWidget {
  final TableReservation reservation;
  final String branchId;
  final ReservationService service;
  final void Function(TableReservation reservation) onSeatReservation;
  final VoidCallback onRefreshTables;

  const _ReservationCard({
    required this.reservation,
    required this.branchId,
    required this.service,
    required this.onSeatReservation,
    required this.onRefreshTables,
  });

  @override
  State<_ReservationCard> createState() => _ReservationCardState();
}

class _ReservationCardState extends State<_ReservationCard> {
  String? _busyAction;
  bool _isActionDialogOpen = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final reservation = widget.reservation;
    final state = _arrivalState(reservation);
    final stateColor = _arrivalColor(colors, state);
    final canNoShow = widget.service.canMarkNoShow(reservation);
    final bookingId = reservation.bookingId?.trim().isNotEmpty == true
        ? reservation.bookingId!.trim()
        : reservation.id;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: stateColor.withValues(alpha: 0.35)),
        boxShadow: colors.panelShadow(blur: 14, y: 5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_busyAction != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                minHeight: 3,
                color: stateColor,
                backgroundColor: stateColor.withValues(alpha: 0.15),
              ),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              _TimeBadge(
                label: reservation.timeDisplay,
                color: stateColor,
              ),
              const SizedBox(width: 8),
              if (reservation.dateDisplay != 'Today')
                _TinyPill(label: reservation.dateDisplay, color: colors.info),
              const Spacer(),
              if (reservation.isOverstay()) ...[
                _TinyPill(
                  label: 'OVERSTAY +${reservation.overstayMinutes()}m',
                  color: colors.danger,
                ),
                const SizedBox(width: 6),
              ],
              _TinyPill(label: state.label, color: stateColor),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            reservation.customerName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: colors.textPrimary,
            ),
          ),
          if (reservation.eventName?.trim().isNotEmpty == true) ...[
            const SizedBox(height: 2),
            Text(
              'Event: ${reservation.eventName!.trim()}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              Tooltip(
                message: 'Booking ID: $bookingId',
                child: _InfoChip(
                  icon: Icons.confirmation_number_outlined,
                  label: 'Booking #$bookingId',
                ),
              ),
              _InfoChip(
                icon: Icons.people_outline_rounded,
                label: '${reservation.partySize} guests',
              ),
              _InfoChip(
                icon: reservation.isMultiTable
                    ? Icons.join_inner_rounded
                    : Icons.table_bar_rounded,
                label: reservation.tableDisplayLabel,
              ),
              if (reservation.customerPhone != null &&
                  reservation.customerPhone!.trim().isNotEmpty)
                _InfoChip(
                  icon: Icons.phone_outlined,
                  label: reservation.customerPhone!,
                ),
            ],
          ),
          if (reservation.notes != null &&
              reservation.notes!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              reservation.notes!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                color: colors.textSecondary,
                fontSize: 12,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          if (reservation.isGuestWaiting) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.hourglass_top_rounded,
                    size: 16,
                    color: Color(0xFFD97706),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Guest arrived & waiting for ${reservation.tableDisplayLabel} to clear'
                      '${reservation.guestArrivedAt != null ? " • ${_waitingDurationString(reservation.guestArrivedAt!)}" : ""}',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFFB45309),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (reservation.completedOverride) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: colors.success.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.success.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.verified_outlined,
                    size: 14,
                    color: colors.success,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      reservation.completionReason ??
                          'Completed via override (guest dined & departed)',
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: colors.success,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (reservation.isUpcoming) ...[
            const SizedBox(height: 14),
            Divider(color: colors.border),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ActionButton(
                  label:
                      reservation.isGuestWaiting ? 'Seat (Check)' : 'Seat Now',
                  icon: Icons.event_seat_rounded,
                  color: colors.success,
                  busy: _busyAction == 'seat',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('seat'),
                ),
                _ActionButton(
                  label: 'Change Seat',
                  icon: Icons.swap_horiz_rounded,
                  color: colors.primary,
                  busy: _busyAction == 'reassign_seat',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('reassign_seat'),
                ),
                _ActionButton(
                  label: 'Guest Dined',
                  icon: Icons.done_all_rounded,
                  color: colors.info,
                  disabledReason:
                      'Complete reservation if guest arrived, dined, and left without Seat Now',
                  busy: _busyAction == 'complete_override',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('complete_override'),
                ),
                if (reservation.isGuestWaiting)
                  _ActionButton(
                    label: 'Cancel Wait',
                    icon: Icons.timer_off_outlined,
                    color: colors.textSecondary,
                    busy: _busyAction == 'cancel_waiting',
                    disabled: _busyAction != null || _isActionDialogOpen,
                    onTap: () => _runAction('cancel_waiting'),
                  ),
                _ActionButton(
                  label: 'No Show',
                  icon: Icons.person_off_rounded,
                  color: colors.warning,
                  busy: _busyAction == 'no_show',
                  disabled:
                      _busyAction != null || _isActionDialogOpen || !canNoShow,
                  disabledReason: canNoShow
                      ? null
                      : 'No Show is available 15 minutes after the reservation time.',
                  onTap: () => _runAction('no_show'),
                ),
                _ActionButton(
                  label: 'Cancel',
                  icon: Icons.cancel_outlined,
                  color: colors.danger,
                  busy: _busyAction == 'cancel',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('cancel'),
                ),
              ],
            ),
          ] else if (reservation.isSeated) ...[
            const SizedBox(height: 14),
            Divider(color: colors.border),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ActionButton(
                  label: 'Open POS',
                  icon: Icons.point_of_sale_rounded,
                  color: colors.primary,
                  busy: false,
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => widget.onSeatReservation(reservation),
                ),
                _ActionButton(
                  label: 'Move Table',
                  icon: Icons.drive_file_move_outlined,
                  color: colors.info,
                  busy: _busyAction == 'relocate',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('relocate'),
                ),
                _ActionButton(
                  label: 'Complete',
                  icon: Icons.check_circle_outline_rounded,
                  color: colors.success,
                  busy: _busyAction == 'complete',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('complete'),
                ),
                _ActionButton(
                  label: 'Cancel Seating',
                  icon: Icons.cancel_outlined,
                  color: colors.danger,
                  busy: _busyAction == 'cancel_seating',
                  disabled: _busyAction != null || _isActionDialogOpen,
                  onTap: () => _runAction('cancel_seating'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _waitingDurationString(DateTime arrivedAt) {
    final diff = TimeUtils.nowQatar().difference(arrivedAt);
    if (diff.inMinutes < 1) return 'Just arrived';
    if (diff.inHours < 1) return 'Waiting ${diff.inMinutes}m';
    return 'Waiting ${diff.inHours}h ${diff.inMinutes % 60}m';
  }

  Future<void> _runAction(String action) async {
    if (_busyAction != null || _isActionDialogOpen) return;
    final reservation = widget.reservation;
    if (action == 'no_show' && !widget.service.canMarkNoShow(reservation)) {
      showAppErrorDialog(
        context,
        Exception(
            'No Show is available 15 minutes after the reservation time.'),
        title: 'Notice',
      );
      return;
    }
    final userScope = context.read<UserScopeService>();
    final actor = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : userScope.userEmail;

    if (action == 'reassign_seat') {
      await _showReassignAndSeatDialog(reservation, actor);
      return;
    }

    if (action == 'relocate') {
      await _showRelocateSeatedDialog(reservation, actor);
      return;
    }

    if (action == 'seat') {
      setState(() => _busyAction = 'seat');
      try {
        final availability =
            await widget.service.checkTableAvailabilityForSeating(
          branchId: widget.branchId,
          tableId: reservation.tableId,
          tableIds: reservation.effectiveTableIds,
          reservationId: reservation.id,
        );

        if (!availability.isAvailable) {
          if (mounted) {
            setState(() => _busyAction = null);
            await _showSeatConflictDialog(
              reservation: reservation,
              actor: actor,
              availability: availability,
            );
          }
          return;
        }

        if (!mounted) return;
        setState(() {
          _busyAction = null;
          _isActionDialogOpen = true;
        });
        final result = await _confirmAndExecuteAction(
          action: 'seat',
          reservation: reservation,
          onExecute: () async {
            final res = await widget.service.seatReservation(
              branchId: widget.branchId,
              reservationId: reservation.id,
              tableId: reservation.tableId,
              handledBy: actor,
            );
            if (res.status != ReservationStatus.seated) {
              throw StateError(res.message);
            }
            return res;
          },
        );
        if (result != null && mounted) {
          widget.onRefreshTables();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message),
              behavior: SnackBarBehavior.floating,
              backgroundColor: context.appColors.success,
            ),
          );
          widget.onSeatReservation(reservation);
        }
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('occupied') ||
            errStr.contains('dirty') ||
            errStr.contains('held') ||
            errStr.contains('reserved')) {
          if (mounted) {
            setState(() {
              _busyAction = null;
              _isActionDialogOpen = false;
            });
            await _showSeatConflictDialog(
              reservation: reservation,
              actor: actor,
            );
          }
          return;
        }
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(ReservationService.displayReservationError(e)),
            title: 'Notice',
          );
        }
      } finally {
        if (mounted) {
          setState(() {
            _busyAction = null;
            _isActionDialogOpen = false;
          });
        }
      }
      return;
    }

    setState(() => _isActionDialogOpen = true);
    try {
      final result = await _confirmAndExecuteAction(
        action: action,
        reservation: reservation,
        onExecute: () async {
          if (action == 'complete') {
            return await widget.service.completeReservation(
              branchId: widget.branchId,
              reservationId: reservation.id,
              tableId: reservation.tableId,
              handledBy: actor,
            );
          } else if (action == 'complete_override') {
            return await widget.service.completeReservationOverride(
              branchId: widget.branchId,
              reservationId: reservation.id,
              tableId: reservation.tableId,
              handledBy: actor,
              reason: 'Guest arrived, dined, and left (staff missed Seat Now)',
            );
          } else if (action == 'cancel_waiting') {
            return await widget.service.cancelGuestWaiting(
              branchId: widget.branchId,
              reservationId: reservation.id,
              handledBy: actor,
            );
          } else if (action == 'no_show') {
            return await widget.service.markNoShow(
              branchId: widget.branchId,
              reservationId: reservation.id,
              tableId: reservation.tableId,
              handledBy: actor,
            );
          } else if (action == 'cancel_seating') {
            return await widget.service.cancelSeatedReservation(
              branchId: widget.branchId,
              reservationId: reservation.id,
              tableId: reservation.tableId,
              handledBy: actor,
            );
          } else {
            return await widget.service.cancelReservation(
              branchId: widget.branchId,
              reservationId: reservation.id,
              tableId: reservation.tableId,
              handledBy: actor,
            );
          }
        },
      );

      if (result != null) {
        widget.onRefreshTables();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message),
              behavior: SnackBarBehavior.floating,
              backgroundColor: context.appColors.success,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('TableReservationPanel: reservation action failed: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(ReservationService.displayReservationError(e)),
          title: 'Notice',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyAction = null;
          _isActionDialogOpen = false;
        });
      }
    }
  }

  Future<void> _showSeatConflictDialog({
    required TableReservation reservation,
    required String actor,
    TableSeatingAvailability? availability,
  }) async {
    final colors = context.appColors;
    final isDirty = availability?.isDirty == true;
    final reasonText = availability?.reason ??
        (isDirty
            ? 'Table needs cleaning before seating.'
            : 'Table is currently occupied by active diners.');

    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: colors.surfaceRaised,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          actionsPadding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: (isDirty ? const Color(0xFF8B5E34) : colors.warning)
                      .withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isDirty
                      ? Icons.cleaning_services_rounded
                      : Icons.table_bar_rounded,
                  color: isDirty ? const Color(0xFF8B5E34) : colors.warning,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${TableReservation.formatTableHeading(reservation.tableDisplayLabel)} is ${isDirty ? "Awaiting Cleaning" : "Occupied"}',
                      style: GoogleFonts.outfit(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      '${reservation.customerName} (${reservation.partySize} guests) has arrived',
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: colors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded,
                          size: 18, color: colors.textMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          reasonText,
                          style: GoogleFonts.inter(
                            fontSize: 13,
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Choose how you want to handle this arrival:',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),

                // Option 1: Change Seat for Reservation
                InkWell(
                  onTap: () => Navigator.pop(dialogCtx, 'change_seat'),
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: colors.primary.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.15),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.swap_horiz_rounded,
                              color: colors.primary, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Change Seat for Reservation',
                                style: GoogleFonts.inter(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: colors.primary,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Reassign ${reservation.customerName} to another free table that fits ${reservation.partySize} guests and seat immediately.',
                                style: GoogleFonts.inter(
                                  fontSize: 12,
                                  color: colors.textSecondary,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded,
                            color: colors.primary, size: 20),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 10),

                // Option 2: Wait for Seat to be Vacant
                InkWell(
                  onTap: () => Navigator.pop(dialogCtx, 'wait'),
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colors.warning.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: colors.warning.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: colors.warning.withValues(alpha: 0.15),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.hourglass_top_rounded,
                              color: Color(0xFFD97706), size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Wait for Seat to be Vacant',
                                style: GoogleFonts.inter(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: colors.warning,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Mark guest as arrived and waiting in lobby. Table reservation hold is kept on ${reservation.tableDisplayLabel}, and staff can tap "Seat Now" as soon as it clears.',
                                style: GoogleFonts.inter(
                                  fontSize: 12,
                                  color: colors.textSecondary,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded,
                            color: colors.warning, size: 20),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, null),
              child:
                  Text('Close', style: TextStyle(color: colors.textSecondary)),
            ),
          ],
        );
      },
    );

    if (choice == 'change_seat' && mounted) {
      await _showReassignAndSeatDialog(reservation, actor);
    } else if (choice == 'wait' && mounted) {
      setState(() => _busyAction = 'wait');
      try {
        final result = await widget.service.markGuestWaiting(
          branchId: widget.branchId,
          reservationId: reservation.id,
          tableId: reservation.tableId,
          handledBy: actor,
        );
        widget.onRefreshTables();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message),
              backgroundColor: Colors.orange[800],
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(ReservationService.displayReservationError(e)),
            title: 'Notice',
          );
        }
      } finally {
        if (mounted) setState(() => _busyAction = null);
      }
    }
  }

  Future<Map<String, dynamic>?> _pickCandidateTableDialog({
    required TableReservation reservation,
    required String title,
    required String subtitle,
    required String confirmLabel,
    required bool showWaitAction,
    required bool blockImpendingConflicts,
  }) async {
    final tables = await widget.service.getAvailableTables(widget.branchId);
    List<TableReservation> activeToday = const [];
    try {
      activeToday = await widget.service
          .streamActiveReservationsForDate(
            widget.branchId,
            TimeUtils.nowQatar(),
          )
          .first
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (!mounted) return null;

    final now = TimeUtils.nowQatar();
    final checkDuration = blockImpendingConflicts
        ? 60
        : ReservationService.defaultDurationMinutes;
    final currentAssignedIds = reservation.effectiveTableIds.toSet();
    final allAvailableTables = <Map<String, dynamic>>[];

    tables.forEach((key, val) {
      if (val is Map) {
        final tableId = key.toString();
        if (currentAssignedIds.contains(tableId)) return;
        final mapVal = Map<String, dynamic>.from(val);
        final status = (mapVal['status'] ?? 'available').toString().toLowerCase();
        final seats = TableDataUtils.parseSeats(
              mapVal['seats'] ?? mapVal['capacity'] ?? mapVal['seatCount'],
            ) ??
            999;
        if (status == 'available' || status == '') {
          final upcomingConflict = ReservationService.firstConflictForWindow(
            reservations: activeToday.where((r) => r.id != reservation.id),
            tableId: tableId,
            dateTime: now,
            durationMinutes: checkDuration,
          );
          allAvailableTables.add({
            'id': tableId,
            'name': mapVal['name']?.toString() ?? 'Table $tableId',
            'seats': seats,
            'upcomingConflict': upcomingConflict,
          });
        }
      }
    });
    allAvailableTables
        .sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

    if (!mounted) return null;

    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) {
        bool showAllCapacities = false;
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final filteredTables = allAvailableTables.where((tbl) {
              if (showAllCapacities) return true;
              return (tbl['seats'] as int) >= reservation.partySize;
            }).toList();

            return AlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Icon(Icons.swap_horiz_rounded, color: Colors.orange[800]),
                  const SizedBox(width: 10),
                  Expanded(child: Text(title)),
                ],
              ),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        subtitle,
                        style: GoogleFonts.inter(fontSize: 14, height: 1.4),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text(
                            'Filter by capacity:',
                            style: TextStyle(
                                fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          ChoiceChip(
                            showCheckmark: false,
                            label: Text(showAllCapacities
                                ? 'Showing All Free Tables'
                                : 'Fit ${reservation.partySize}+ Guests'),
                            selected: showAllCapacities,
                            onSelected: (val) {
                              setDialogState(() => showAllCapacities = val);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (filteredTables.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Center(
                            child: Column(
                              children: [
                                Text(
                                  'No free tables found for ${reservation.partySize}+ guests.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.red[700],
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                TextButton(
                                  onPressed: () {
                                    setDialogState(
                                        () => showAllCapacities = true);
                                  },
                                  child:
                                      const Text('Show all available tables'),
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        for (int index = 0;
                            index < filteredTables.length;
                            index++) ...[
                          if (index > 0) const Divider(height: 1),
                          Builder(
                            builder: (context) {
                              final tbl = filteredTables[index];
                              final seats = tbl['seats'] as int;
                              final fits = seats >= reservation.partySize;
                              final conflict =
                                  tbl['upcomingConflict'] as TableReservation?;
                              final conflictBlocked =
                                  blockImpendingConflicts && conflict != null;
                              final String seatCaption = seats >= 999
                                  ? 'Capacity not set'
                                  : 'Capacity: $seats seats';
                              final String subtitleText = conflict == null
                                  ? seatCaption
                                  : '$seatCaption • Booked at ${conflict.timeDisplay}';
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: CircleAvatar(
                                  backgroundColor: conflictBlocked
                                      ? Colors.red.withValues(alpha: 0.12)
                                      : fits
                                          ? Colors.green.withValues(alpha: 0.12)
                                          : Colors.orange
                                              .withValues(alpha: 0.12),
                                  child: Icon(
                                    Icons.table_bar,
                                    color: conflictBlocked
                                        ? Colors.red[700]
                                        : fits
                                            ? Colors.green[800]
                                            : Colors.orange[800],
                                    size: 20,
                                  ),
                                ),
                                title: Text(
                                  tbl['name'] as String,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                ),
                                subtitle: Text(
                                  subtitleText,
                                  style: TextStyle(
                                    color: conflict != null
                                        ? Colors.orange[800]
                                        : null,
                                  ),
                                ),
                                trailing: ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: conflict != null
                                        ? Colors.orange[800]
                                        : fits
                                            ? Colors.green
                                            : Colors.orange[800],
                                    foregroundColor: Colors.white,
                                  ),
                                  onPressed: conflictBlocked
                                      ? null
                                      : () => Navigator.pop(ctx, tbl),
                                  child: Text(
                                    conflictBlocked ? 'Reserved' : confirmLabel,
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                    ],
                  ),
                ),
              ),
              actions: [
                if (showWaitAction)
                  TextButton.icon(
                    icon: const Icon(Icons.hourglass_top_rounded, size: 16),
                    label: Text(
                        'Wait for ${reservation.tableDisplayLabel}'),
                    onPressed: () => Navigator.pop(ctx, {'_action': 'wait'}),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, null),
                  child: const Text('Cancel'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _showRelocateSeatedDialog(
    TableReservation reservation,
    String actor,
  ) async {
    if (_busyAction != null) return;
    final tableHeading = reservation.tableDisplayLabel.isNotEmpty
        ? TableReservation.formatTableHeading(reservation.tableDisplayLabel)
        : 'Current table';
    final selectedTable = await _pickCandidateTableDialog(
      reservation: reservation,
      title: 'Move Seated Party',
      subtitle:
          'Move ${reservation.customerName} (${reservation.partySize} guests) from $tableHeading to an available table. Previous table will be marked for cleaning.',
      confirmLabel: 'Move Here',
      showWaitAction: false,
      blockImpendingConflicts: true,
    );
    if (selectedTable == null || !mounted) return;

    setState(() => _busyAction = 'relocate');
    try {
      final result = await widget.service.relocateSeatedReservation(
        branchId: widget.branchId,
        reservationId: reservation.id,
        fromTableId: reservation.tableId,
        toTableId: selectedTable['id'] as String,
        handledBy: actor,
      );
      widget.onRefreshTables();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.message),
            behavior: SnackBarBehavior.floating,
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(ReservationService.displayReservationError(e)),
          title: 'Notice',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyAction = null;
          _isActionDialogOpen = false;
        });
      }
    }
  }

  Future<void> _showReassignAndSeatDialog(
    TableReservation reservation,
    String actor,
  ) async {
    if (_busyAction != null) return;
    final tableText = reservation.tableDisplayLabel.isNotEmpty
        ? TableReservation.formatTableHeading(reservation.tableDisplayLabel)
        : 'Assigned table';
    final selectedTable = await _pickCandidateTableDialog(
      reservation: reservation,
      title: 'Change Seat & Seat Now',
      subtitle:
          'Select an available table for ${reservation.customerName} (${reservation.partySize} guests) instead of $tableText:',
      confirmLabel: 'Seat Here',
      showWaitAction: true,
      blockImpendingConflicts: false,
    );

    if (selectedTable != null && mounted) {
      if (selectedTable['_action'] == 'wait') {
        setState(() => _busyAction = 'wait');
        try {
          final result = await widget.service.markGuestWaiting(
            branchId: widget.branchId,
            reservationId: reservation.id,
            tableId: reservation.tableId,
            handledBy: actor,
          );
          widget.onRefreshTables();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(result.message),
                backgroundColor: Colors.orange[800],
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            showAppErrorDialog(
              context,
              Exception(ReservationService.displayReservationError(e)),
              title: 'Notice',
            );
          }
        } finally {
          if (mounted) setState(() => _busyAction = null);
        }
        return;
      }

      setState(() => _busyAction = 'seat');
      try {
        final overrideId = selectedTable['id'] as String;
        final overrideName = selectedTable['name'] as String;
        final result = await widget.service.seatReservation(
          branchId: widget.branchId,
          reservationId: reservation.id,
          tableId: reservation.tableId,
          overrideTableId: overrideId,
          overrideTableName: overrideName,
          handledBy: actor,
        );
        if (result.status != ReservationStatus.seated) {
          if (mounted) {
            showAppErrorDialog(
              context,
              Exception(result.message),
              title: 'Cannot Seat Reservation',
            );
          }
          return;
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.message),
            backgroundColor: Colors.green,
          ),
        );
        widget.onRefreshTables();
        widget.onSeatReservation(
          reservation.copyWith(
            tableId: overrideId,
            tableName: overrideName,
            tableIds: [overrideId],
            tableNames: [overrideName],
            status: ReservationStatus.seated,
          ),
        );
      } catch (e) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(ReservationService.displayReservationError(e)),
            title: 'Notice',
          );
        }
      } finally {
        if (mounted) setState(() => _busyAction = null);
      }
    }
  }

  Future<ReservationActionResult?> _confirmAndExecuteAction({
    required String action,
    required TableReservation reservation,
    required Future<ReservationActionResult> Function() onExecute,
  }) {
    final colors = context.appColors;
    final bool isBulkLinkedDestructive =
        reservation.bookingType == 'bulk_order' &&
            (action == 'cancel' ||
                action == 'no_show' ||
                action == 'cancel_seating');
    final bulkWarning = isBulkLinkedDestructive
        ? '\n\nNote: This reservation is linked to Bulk / Event Order (${reservation.bookingId ?? reservation.id}). This releases the table reservation; review Bulk Orders if deposits or kitchen prep also need updating.'
        : '';

    final config = switch (action) {
      'seat' => (
          title: 'Seat ${reservation.customerName}?',
          message:
              'This will mark the reservation as seated and open ${reservation.tableDisplayLabel} for order taking.',
          label: 'Seat Now',
          busyLabel: 'Seating...',
          color: colors.success,
        ),
      'complete' => (
          title: 'Complete Reservation?',
          message:
              'This will mark the reservation for ${reservation.customerName} as completed and clear table reservation metadata.',
          label: 'Complete',
          busyLabel: 'Completing...',
          color: colors.success,
        ),
      'complete_override' => (
          title: 'Guest Dined & Left? (Override)',
          message:
              'Confirm that ${reservation.customerName} arrived, dined, and completed their visit without staff tapping "Seat Now".\n\nThis will mark the reservation as COMPLETED, record an override audit note, and clear any table reservation holds without affecting live table orders.',
          label: 'Confirm Complete (Override)',
          busyLabel: 'Completing...',
          color: colors.info,
        ),
      'no_show' => (
          title: 'Mark as No Show?',
          message:
              'This will mark ${reservation.customerName} as a no-show without freeing an occupied table.$bulkWarning',
          label: 'Mark No Show',
          busyLabel: 'Updating...',
          color: colors.warning,
        ),
      'cancel_seating' => (
          title: 'Cancel Seating?',
          message:
              'This will cancel the reservation and free the table. Do not proceed if the guests have already placed an order.$bulkWarning',
          label: 'Cancel Seating',
          busyLabel: 'Cancelling...',
          color: colors.danger,
        ),
      _ => (
          title: 'Cancel Reservation?',
          message:
              'This will cancel the reservation for ${reservation.customerName}. If the table is already occupied, it will not be freed.$bulkWarning',
          label: 'Cancel Reservation',
          busyLabel: 'Cancelling...',
          color: colors.danger,
        ),
    };

    bool isExecuting = false;

    return showDialog<ReservationActionResult?>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: colors.surfaceRaised,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            config.title,
            style: GoogleFonts.outfit(
              fontWeight: FontWeight.w800,
              color: colors.textPrimary,
            ),
          ),
          content: SingleChildScrollView(
            child: Text(
              config.message,
              style: GoogleFonts.inter(color: colors.textSecondary, height: 1.35),
            ),
          ),
          actions: [
            TextButton(
              onPressed: isExecuting ? null : () => Navigator.pop(dialogContext, null),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: isExecuting
                      ? colors.textSecondary.withValues(alpha: 0.4)
                      : colors.textSecondary,
                ),
              ),
            ),
            FilledButton(
              onPressed: isExecuting
                  ? null
                  : () async {
                      setDialogState(() => isExecuting = true);
                      try {
                        final result = await onExecute();
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext, result);
                        }
                      } catch (e) {
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext, null);
                        }
                        rethrow;
                      }
                    },
              style: FilledButton.styleFrom(
                backgroundColor: config.color,
                foregroundColor: AppThemeColors.readableOn(config.color),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              ),
              child: isExecuting
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              AppThemeColors.readableOn(config.color),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          config.busyLabel,
                          style: GoogleFonts.inter(fontWeight: FontWeight.w700),
                        ),
                      ],
                    )
                  : Text(
                      config.label,
                      style: GoogleFonts.inter(fontWeight: FontWeight.w700),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  _ArrivalState _arrivalState(TableReservation reservation) {
    if (reservation.isCompleted) return _ArrivalState.completed;
    if (reservation.isSeated) return _ArrivalState.seated;
    if (reservation.isCancelled) return _ArrivalState.cancelled;
    if (reservation.isNoShow) return _ArrivalState.noShow;
    if (reservation.isGuestWaiting) return _ArrivalState.guestWaiting;
    final startTime = reservation.eventStartTime ?? reservation.dateTime;
    final minutes =
        startTime.difference(TimeUtils.nowQatar()).inMinutes;
    if (minutes < -15) return _ArrivalState.late;
    if (minutes <= 0) return _ArrivalState.dueNow;
    if (minutes <= 30) return _ArrivalState.arrivingSoon;
    return _ArrivalState.upcoming;
  }

  Color _arrivalColor(AppThemeColors colors, _ArrivalState state) {
    switch (state) {
      case _ArrivalState.completed:
        return colors.success;
      case _ArrivalState.guestWaiting:
        return const Color(0xFFF59E0B);
      case _ArrivalState.arrivingSoon:
      case _ArrivalState.dueNow:
        return colors.warning;
      case _ArrivalState.late:
      case _ArrivalState.noShow:
        return colors.danger;
      case _ArrivalState.seated:
        return colors.primary;
      case _ArrivalState.cancelled:
        return colors.textMuted;
      case _ArrivalState.upcoming:
        return colors.info;
    }
  }
}

enum _ArrivalState {
  guestWaiting('GUEST WAITING'),
  upcoming('UPCOMING'),
  arrivingSoon('ARRIVING SOON'),
  dueNow('DUE NOW'),
  late('LATE'),
  seated('SEATED'),
  completed('COMPLETED'),
  cancelled('CANCELLED'),
  noShow('NO SHOW');

  const _ArrivalState(this.label);
  final String label;
}

class _HeaderBadge extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _HeaderBadge({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 15),
          const SizedBox(width: 7),
          Text(
            label,
            style: GoogleFonts.outfit(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final AppThemeColors colors;

  const _SectionTitle({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: colors.primary, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: GoogleFonts.outfit(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                ),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  color: colors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _FormShell extends StatelessWidget {
  final AppThemeColors colors;
  final Widget child;

  const _FormShell({required this.colors, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: child,
    );
  }
}

class _SmallIconButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  const _SmallIconButton({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withValues(alpha: 0.28)),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
      ),
    );
  }
}

class _InlineNotice extends StatelessWidget {
  final AppThemeColors colors;
  final IconData icon;
  final String text;
  final Color? accentColor;

  const _InlineNotice({
    required this.colors,
    required this.icon,
    required this.text,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final accent = accentColor ?? colors.warning;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: accent, size: 18),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              style: GoogleFonts.inter(
                color: colors.textPrimary,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TinyPill extends StatelessWidget {
  final String label;
  final Color color;

  const _TinyPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label.toUpperCase(),
        style: GoogleFonts.inter(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _TimeBadge extends StatelessWidget {
  final String label;
  final Color color;

  const _TimeBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.access_time_rounded, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: GoogleFonts.outfit(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _InfoChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: colors.textMuted),
        const SizedBox(width: 4),
        Text(
          label,
          style: GoogleFonts.inter(
            color: colors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool busy;
  final bool disabled;
  final String? disabledReason;
  final VoidCallback onTap;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.busy,
    required this.disabled,
    this.disabledReason,
    required this.onTap,
  });

  String get _effectiveLabel {
    if (!busy) return label;
    return switch (label) {
      'Complete' => 'Completing...',
      'Seat Now' => 'Seating...',
      'Seat (Check)' => 'Seating...',
      'Change Seat' => 'Moving...',
      'Move Table' => 'Moving...',
      'Open POS' => 'Opening...',
      'Guest Dined' => 'Completing...',
      'Cancel' => 'Cancelling...',
      'Cancel Seating' => 'Cancelling...',
      'Cancel Wait' => 'Cancelling...',
      'No Show' => 'Updating...',
      _ => '$label...',
    };
  }

  @override
  Widget build(BuildContext context) {
    final button = InkWell(
      onTap: disabled ? null : onTap,
      borderRadius: BorderRadius.circular(10),
      child: Opacity(
        opacity: disabled && !busy ? 0.5 : 1,
        child: Container(
          constraints: const BoxConstraints(minWidth: 92),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: busy ? 0.2 : 0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: color.withValues(alpha: busy ? 0.6 : 0.28),
              width: busy ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                )
              else
                Icon(icon, color: color, size: 16),
              const SizedBox(width: 8),
              Text(
                _effectiveLabel,
                style: GoogleFonts.inter(
                  color: color,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (disabled && disabledReason != null && disabledReason!.isNotEmpty) {
      return Tooltip(message: disabledReason!, child: button);
    }
    return button;
  }
}
