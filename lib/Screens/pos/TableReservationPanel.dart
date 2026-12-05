// lib/Screens/pos/TableReservationPanel.dart
// Table reservation management for POS.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../main.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/reservation_model.dart';
import '../../services/pos/reservation_service.dart';
import '../../theme/app_theme_tokens.dart';

enum _ReservationTab { today, upcoming, all }

class TableReservationPanel extends StatefulWidget {
  final void Function(String tableId, String tableName, int partySize)?
      onSeatReservation;
  final VoidCallback? onClose;

  const TableReservationPanel({
    super.key,
    this.onSeatReservation,
    this.onClose,
  });

  @override
  State<TableReservationPanel> createState() => _TableReservationPanelState();
}

class _TableReservationPanelState extends State<TableReservationPanel>
    with SingleTickerProviderStateMixin {
  final ReservationService _service = ReservationService();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _notesCtrl = TextEditingController();

  late final TabController _tabController;
  _ReservationTab _activeTab = _ReservationTab.today;
  DateTime _selectedDate = TimeUtils.nowQatar();
  DateTime? _selectedTimeSlot;
  int _partySize = 2;
  String? _selectedTableId;
  String? _selectedTableName;
  String? _activeBranchId;
  Stream<List<TableReservation>>? _currentStream;
  StreamSubscription<List<TableReservation>>? _availabilitySub;
  List<TableReservation> _availabilityReservations = const [];
  Object? _availabilityError;
  Map<String, dynamic> _availableTables = <String, dynamic>{};
  bool _isCreating = false;
  bool _isLoadingTables = true;
  bool _isLoadingAvailability = false;
  int _tableLoadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this)
      ..addListener(_handleTabChange);
    _selectedTimeSlot = _firstUsableSlot(_selectedDate);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pos = context.read<PosService>();
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final branchId = pos.activeBranchId ??
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);

    if (branchId == null || branchId.isEmpty) {
      if (_activeBranchId != null) {
        _availabilitySub?.cancel();
        _availabilitySub = null;
        setState(() {
          _activeBranchId = null;
          _currentStream = null;
          _availabilityReservations = const [];
          _availabilityError = null;
          _availableTables = <String, dynamic>{};
          _isLoadingTables = false;
          _isLoadingAvailability = false;
          _selectedTableId = null;
          _selectedTableName = null;
        });
      }
      return;
    }

    if (branchId != _activeBranchId) {
      _activeBranchId = branchId;
      _updateStream();
      _loadTables(branchId);
      _watchAvailability();
    }
  }

  @override
  void dispose() {
    _tabController
      ..removeListener(_handleTabChange)
      ..dispose();
    _availabilitySub?.cancel();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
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

    if (branchId == null || branchId.isEmpty) {
      if (mounted) setState(() => _isLoadingAvailability = false);
      return;
    }

    if (mounted) setState(() => _isLoadingAvailability = true);
    _availabilitySub = _service
        .streamActiveReservationsForDate(branchId, _selectedDate)
        .listen((reservations) {
      if (!mounted) return;
      setState(() {
        _availabilityReservations = reservations;
        _availabilityError = null;
        _isLoadingAvailability = false;
      });
      _repairSelectedAvailability(notify: true);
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
    final now = TimeUtils.nowQatar();
    setState(() {
      _partySize = 2;
      _selectedDate = now;
      _selectedTimeSlot = _firstUsableSlot(now);
      _selectedTableId = null;
      _selectedTableName = null;
    });
    _watchAvailability();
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
                              _buildReservationForm(colors),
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
                              child: _buildReservationForm(colors),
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

  Widget _buildReservationForm(AppThemeColors colors) {
    return Container(
      color: colors.surface,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Form(
          key: _formKey,
          child: Column(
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
                decoration: _inputDecoration(
                  colors,
                  hint: 'e.g. John Smith',
                  icon: Icons.person_outline_rounded,
                ),
                validator: (value) =>
                    value == null || value.trim().isEmpty ? 'Required' : null,
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 16),
              _buildFieldLabel('Phone Number', colors),
              const SizedBox(height: 6),
              TextFormField(
                controller: _phoneCtrl,
                decoration: _inputDecoration(
                  colors,
                  hint: 'Optional',
                  icon: Icons.phone_outlined,
                ),
                keyboardType: TextInputType.phone,
              ),
              const SizedBox(height: 16),
              _buildFieldLabel('Party Size *', colors),
              const SizedBox(height: 6),
              _buildPartySizePicker(colors),
              const SizedBox(height: 16),
              _buildFieldLabel('Date *', colors),
              const SizedBox(height: 6),
              _buildDatePicker(colors),
              const SizedBox(height: 16),
              _buildFieldLabel('Time Slot *', colors),
              const SizedBox(height: 6),
              _buildTimeSlotPicker(colors),
              const SizedBox(height: 16),
              _buildFieldLabel('Table *', colors),
              const SizedBox(height: 6),
              _buildTableSelector(colors),
              const SizedBox(height: 16),
              _buildFieldLabel('Notes', colors),
              const SizedBox(height: 6),
              TextFormField(
                controller: _notesCtrl,
                decoration: _inputDecoration(
                  colors,
                  hint: 'Special requests, dietary needs...',
                  icon: Icons.notes_rounded,
                ),
                maxLines: 2,
                maxLength: 200,
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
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
                    disabledBackgroundColor:
                        colors.primary.withValues(alpha: 0.45),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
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
            child: Row(
              children: [
                Expanded(
                  child: TabBar(
                    controller: _tabController,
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
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: _HeaderBadge(
                    icon: Icons.schedule_rounded,
                    label: _todayDateString(),
                    color: colors.textPrimary,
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
                      final reservations = snapshot.data ?? const [];
                      if (reservations.isEmpty) {
                        return _buildEmptyState(
                          colors,
                          'No reservations',
                          'Create a reservation from the form.',
                        );
                      }
                      return RefreshIndicator(
                        color: colors.primary,
                        onRefresh: () async {
                          final branchId = _activeBranchId;
                          if (branchId != null) await _loadTables(branchId);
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
                              widget.onSeatReservation?.call(
                                reservation.tableId,
                                reservation.tableName,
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
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: colors.textMuted, fontSize: 14),
      prefixIcon: Icon(icon, size: 18, color: colors.textMuted),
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
                ? () => setState(() => _partySize = _partySize - 1)
                : null,
          ),
          const SizedBox(width: 8),
          _SmallIconButton(
            icon: Icons.add_rounded,
            color: colors.success,
            onTap: _partySize < 500
                ? () => setState(() => _partySize = _partySize + 1)
                : null,
          ),
        ],
      ),
    );
  }

  Widget _buildDatePicker(AppThemeColors colors) {
    final now = TimeUtils.nowQatar();
    return SizedBox(
      height: 44,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: 8,
        itemBuilder: (context, index) {
          final date = TimeUtils.restaurantDateTime(
            now.year,
            now.month,
            now.day + index,
          );
          final selected = _sameDay(date, _selectedDate);
          final label = index == 0
              ? 'Today'
              : index == 1
                  ? 'Tomorrow'
                  : _shortDate(date);
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              showCheckmark: false,
              selected: selected,
              label: Text(label),
              selectedColor: colors.primary,
              backgroundColor: colors.surfaceSubtle,
              labelStyle: GoogleFonts.outfit(
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected
                    ? AppThemeColors.readableOn(colors.primary)
                    : colors.textSecondary,
              ),
              side: BorderSide(
                color: selected ? colors.primary : colors.border,
              ),
              onSelected: (_) {
                setState(() {
                  _selectedDate = date;
                  _selectedTimeSlot = _firstUsableSlot(
                    date,
                    tableId: _selectedTableId,
                  );
                });
                _watchAvailability();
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
          height: 44,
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
                padding: const EdgeInsets.only(right: 8),
                child: Tooltip(
                  message: availability.reason ?? 'Available',
                  child: ChoiceChip(
                    showCheckmark: false,
                    selected: selected && !disabled,
                    label: Text(ReservationTimeSlots.formatSlot(slot)),
                    selectedColor: colors.primary,
                    backgroundColor: colors.surfaceSubtle,
                    disabledColor: colors.surfaceSubtle.withValues(alpha: 0.55),
                    labelStyle: GoogleFonts.inter(
                      fontSize: 12,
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
                        : (_) => setState(() => _selectedTimeSlot = slot),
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
        final seats = int.tryParse(table['seats']?.toString() ?? '');
        final status =
            (table['status'] ?? 'available').toString().toLowerCase();
        final capacityBlocked =
            seats != null && seats > 0 && _partySize > seats;
        final unavailable = status == 'occupied' || status == 'dirty';
        final selectedDateTime = _selectedReservationDateTime();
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
    final selectedSeats =
        int.tryParse(selectedTable?['seats']?.toString() ?? '');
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
              if (id != null &&
                  _selectedTimeSlot != null &&
                  _selectedReservationDateTime() != null &&
                  _reservationConflictFor(
                        id,
                        _selectedReservationDateTime()!,
                      ) !=
                      null) {
                _selectedTimeSlot =
                    _firstUsableSlot(_selectedDate, tableId: id);
              }
            });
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
                : selectedConflict != null
                    ? Icons.event_busy_rounded
                    : Icons.event_busy_rounded,
            text: hasCapacityWarning
                ? 'Party size exceeds selected table capacity.'
                : selectedConflict != null
                    ? 'This table is already booked at ${selectedConflict.timeDisplay}. Choose another slot.'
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
      child: _InlineNotice(
        colors: colors,
        icon: Icons.error_outline_rounded,
        text:
            'Could not load reservations. ${PosService.displayTableActionError(error)}',
      ),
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
          _reservationConflictFor(tableId, concreteSlot) != null) {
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
          _reservationConflictFor(tableId, concreteSlot) != null) {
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
    final conflict = _reservationConflictFor(tableId, concreteSlot);
    if (conflict != null) {
      return ReservationSlotAvailability(
        slot: concreteSlot,
        available: false,
        conflict: conflict,
        reason:
            '${conflict.tableName} is already booked from ${conflict.timeDisplay} to ${ReservationTimeSlots.formatSlot(conflict.endTime)}.',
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

    final seats = int.tryParse(table['seats']?.toString() ?? '');
    if (seats != null && seats > 0 && _partySize > seats) {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        reason: 'Party size exceeds selected table capacity.',
      );
    }

    final status = (table['status'] ?? 'available').toString().toLowerCase();
    if (status == 'occupied') {
      return ReservationTableAvailability(
        tableId: tableId,
        tableName: tableName,
        available: false,
        reason: 'This table is currently occupied.',
      );
    }
    if (status == 'dirty') {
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
    if (_selectedTableId == null) {
      return 'Select a table to see booked time slots.';
    }
    return null;
  }

  void _repairSelectedAvailability({required bool notify}) {
    if (!mounted) return;
    final tableId = _selectedTableId;
    final dateTime = _selectedReservationDateTime();
    if (tableId == null || dateTime == null) return;
    final availability = _tableAvailabilityFor(tableId, dateTime);
    if (availability.available) return;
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

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final reservation = widget.reservation;
    final state = _arrivalState(reservation);
    final stateColor = _arrivalColor(colors, state);
    final canNoShow = widget.service.canMarkNoShow(reservation);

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
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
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
                      'Guest arrived & waiting for ${reservation.tableName} to clear'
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
                  disabled: _busyAction != null,
                  onTap: () => _runAction('seat'),
                ),
                if (reservation.isGuestWaiting)
                  _ActionButton(
                    label: 'Change Seat',
                    icon: Icons.swap_horiz_rounded,
                    color: colors.primary,
                    busy: _busyAction == 'reassign_seat',
                    disabled: _busyAction != null,
                    onTap: () => _runAction('reassign_seat'),
                  ),
                _ActionButton(
                  label: 'Guest Dined',
                  icon: Icons.done_all_rounded,
                  color: colors.info,
                  disabledReason:
                      'Complete reservation if guest arrived, dined, and left without Seat Now',
                  busy: _busyAction == 'complete_override',
                  disabled: _busyAction != null,
                  onTap: () => _runAction('complete_override'),
                ),
                if (reservation.isGuestWaiting)
                  _ActionButton(
                    label: 'Cancel Wait',
                    icon: Icons.timer_off_outlined,
                    color: colors.textSecondary,
                    busy: _busyAction == 'cancel_waiting',
                    disabled: _busyAction != null,
                    onTap: () => _runAction('cancel_waiting'),
                  ),
                _ActionButton(
                  label: 'No Show',
                  icon: Icons.person_off_rounded,
                  color: colors.warning,
                  busy: _busyAction == 'no_show',
                  disabled: _busyAction != null || !canNoShow,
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
                  disabled: _busyAction != null,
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
                  label: 'Complete',
                  icon: Icons.check_circle_outline_rounded,
                  color: colors.success,
                  busy: _busyAction == 'complete',
                  disabled: _busyAction != null,
                  onTap: () => _runAction('complete'),
                ),
                _ActionButton(
                  label: 'Cancel Seating',
                  icon: Icons.cancel_outlined,
                  color: colors.danger,
                  busy: _busyAction == 'cancel_seating',
                  disabled: _busyAction != null,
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
      await _showReassignAndSeatDialog(context, reservation, actor);
      return;
    }

    if (action == 'seat') {
      setState(() => _busyAction = 'seat');
      try {
        final availability =
            await widget.service.checkTableAvailabilityForSeating(
          branchId: widget.branchId,
          tableId: reservation.tableId,
          reservationId: reservation.id,
        );

        if (!availability.isAvailable) {
          if (mounted) {
            setState(() => _busyAction = null);
            await _showSeatConflictDialog(
              context: context,
              reservation: reservation,
              actor: actor,
              availability: availability,
            );
          }
          return;
        }

        if (!mounted) return;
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
            if (mounted) widget.onSeatReservation(reservation);
            widget.onRefreshTables();
            return res;
          },
        );
        if (result != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message),
              behavior: SnackBarBehavior.floating,
              backgroundColor: context.appColors.success,
            ),
          );
        }
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('occupied') || errStr.contains('dirty')) {
          if (mounted) {
            setState(() => _busyAction = null);
            await _showSeatConflictDialog(
              context: context,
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
        if (mounted) setState(() => _busyAction = null);
      }
      return;
    }

    setState(() => _busyAction = action);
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
      if (mounted) setState(() => _busyAction = null);
    }
  }

  Future<void> _showSeatConflictDialog({
    required BuildContext context,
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
                      '${reservation.tableName} is ${isDirty ? "Awaiting Cleaning" : "Occupied"}',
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
          content: SizedBox(
            width: 480,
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
                                'Mark guest as arrived and waiting in lobby. Table reservation hold is kept on ${reservation.tableName}, and staff can tap "Seat Now" as soon as it clears.',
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
      await _showReassignAndSeatDialog(context, reservation, actor);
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

  Future<void> _showReassignAndSeatDialog(
    BuildContext context,
    TableReservation reservation,
    String actor,
  ) async {
    final tables = await widget.service.getAvailableTables(widget.branchId);
    if (!mounted) return;

    final allAvailableTables = <Map<String, dynamic>>[];
    tables.forEach((key, val) {
      if (val is Map) {
        final status = (val['status'] ?? 'available').toString().toLowerCase();
        final seats = int.tryParse(val['seats']?.toString() ?? '') ?? 999;
        if (status == 'available' || status == '') {
          allAvailableTables.add({
            'id': key.toString(),
            'name': val['name']?.toString() ?? 'Table $key',
            'seats': seats,
          });
        }
      }
    });
    allAvailableTables.sort((a, b) =>
        (a['name'] as String).compareTo(b['name'] as String));

    if (!context.mounted) return;

    final selectedTable = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) {
        bool showAllCapacities = false;
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final filteredTables = allAvailableTables.where((tbl) {
              if (showAllCapacities) return true;
              return (tbl['seats'] as int) >= reservation.partySize;
            }).toList();

            final tableText = reservation.tableName.isNotEmpty
                ? 'Table ${reservation.tableName}'
                : 'Assigned table';

            return AlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              title: Row(
                children: [
                  Icon(Icons.swap_horiz_rounded, color: Colors.orange[800]),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('Table Occupied — Reassign'),
                  ),
                ],
              ),
              content: SizedBox(
                width: 460,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$tableText is currently occupied or unavailable for seating.\nSelect a free table for ${reservation.customerName} (${reservation.partySize} guests):',
                      style: GoogleFonts.inter(fontSize: 14, height: 1.4),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text(
                          'Filter by capacity:',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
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
                                child: const Text('Show all available tables'),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 280),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: filteredTables.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final tbl = filteredTables[index];
                            final seats = tbl['seats'] as int;
                            final fits = seats >= reservation.partySize;
                            return ListTile(
                              leading: CircleAvatar(
                                backgroundColor: fits
                                    ? Colors.green.withValues(alpha: 0.12)
                                    : Colors.orange.withValues(alpha: 0.12),
                                child: Icon(
                                  Icons.table_bar,
                                  color: fits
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
                              subtitle: Text('Capacity: $seats seats'),
                              trailing: ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor:
                                      fits ? Colors.green : Colors.orange[800],
                                  foregroundColor: Colors.white,
                                ),
                                onPressed: () => Navigator.pop(ctx, tbl),
                                child: const Text('Seat Here'),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton.icon(
                  icon: const Icon(Icons.hourglass_top_rounded, size: 16),
                  label: Text('Wait for ${reservation.tableName}'),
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
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.message),
            backgroundColor: Colors.green,
          ),
        );
        widget.onRefreshTables();
        widget.onSeatReservation(
          TableReservation(
            id: reservation.id,
            branchIds: reservation.branchIds,
            tableId: overrideId,
            tableName: overrideName,
            customerName: reservation.customerName,
            customerPhone: reservation.customerPhone,
            partySize: reservation.partySize,
            dateTime: reservation.dateTime,
            durationMinutes: reservation.durationMinutes,
            notes: reservation.notes,
            status: ReservationStatus.seated,
            createdBy: reservation.createdBy,
            createdAt: reservation.createdAt,
          ),
        );
      } catch (e) {
        if (context.mounted) {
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
    final config = switch (action) {
      'seat' => (
          title: 'Seat ${reservation.customerName}?',
          message:
              'This will mark the reservation as seated and open ${reservation.tableName} for order taking.',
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
              'This will mark ${reservation.customerName} as a no-show without freeing an occupied table.',
          label: 'Mark No Show',
          busyLabel: 'Updating...',
          color: colors.warning,
        ),
      'cancel_seating' => (
          title: 'Cancel Seating?',
          message:
              'This will cancel the reservation and free the table. Do not proceed if the guests have already placed an order.',
          label: 'Cancel Seating',
          busyLabel: 'Cancelling...',
          color: colors.danger,
        ),
      _ => (
          title: 'Cancel Reservation?',
          message:
              'This will cancel the reservation for ${reservation.customerName}. If the table is already occupied, it will not be freed.',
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
          content: Text(
            config.message,
            style: GoogleFonts.inter(color: colors.textSecondary, height: 1.35),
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
    final minutes =
        reservation.dateTime.difference(TimeUtils.nowQatar()).inMinutes;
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

  const _InlineNotice({
    required this.colors,
    required this.icon,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.warning.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: colors.warning, size: 18),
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
