// lib/Screens/pos/TableReservationPanel.dart
// Industry-grade Table Reservation Management Panel for POS

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/reservation_model.dart';
import '../../services/pos/reservation_service.dart';

enum _ReservationTab { today, upcoming, all }

class TableReservationPanel extends StatefulWidget {
  /// Called after seating a reservation so POS can navigate to Floor Plan → POS
  final void Function(String tableId, String tableName, int partySize)?
      onSeatReservation;

  const TableReservationPanel({super.key, this.onSeatReservation});

  @override
  State<TableReservationPanel> createState() => _TableReservationPanelState();
}

class _TableReservationPanelState extends State<TableReservationPanel>
    with SingleTickerProviderStateMixin {
  final _service = ReservationService();
  late TabController _tabController;
  _ReservationTab _activeTab = _ReservationTab.today;

  // Form state
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  int _partySize = 2;
  DateTime _selectedDate = TimeUtils.nowQatar();
  DateTime? _selectedTimeSlot;
  String? _selectedTableId;
  String? _selectedTableName;
  Map<String, dynamic> _availableTables = {};
  bool _isCreating = false;
  bool _isLoadingTables = true;

  String? _activeBranchId;
  Stream<List<TableReservation>>? _currentStream;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      final newTab = _ReservationTab.values[_tabController.index];
      if (_activeTab != newTab) {
        setState(() {
          _activeTab = newTab;
          _updateStream();
        });
      }
    });
    // Set default time slot to next full hour
    final now = TimeUtils.nowQatar();
    _selectedTimeSlot = DateTime(now.year, now.month, now.day,
        now.hour + 1 > 23 ? 11 : now.hour + 1, 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final pos = Provider.of<PosService>(context, listen: false);
    final branchId = pos.activeBranchId ??
        branchFilter
            .getFilterBranchIds(userScope.branchIds)
            .firstOrNull;
    if (branchId != null && branchId != _activeBranchId) {
      _activeBranchId = branchId;
      _updateStream();
      _loadTables(branchId);
    }
  }

  void _updateStream() {
    if (_activeBranchId == null) return;
    switch (_activeTab) {
      case _ReservationTab.today:
        _currentStream = _service.streamTodayReservations(_activeBranchId!);
        break;
      case _ReservationTab.upcoming:
        _currentStream = _service.streamUpcomingReservations(_activeBranchId!);
        break;
      case _ReservationTab.all:
        _currentStream = _service.streamAllReservations(_activeBranchId!);
        break;
    }
  }

  Future<void> _loadTables(String branchId) async {
    if (!mounted) return;
    setState(() => _isLoadingTables = true);
    try {
      final tables = await _service.getAvailableTables(branchId);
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

  @override
  void dispose() {
    _tabController.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _createReservation() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedTableId == null) {
      _showError('Please select a table.');
      return;
    }
    if (_selectedTimeSlot == null) {
      _showError('Please select a time slot.');
      return;
    }
    if (_activeBranchId == null) {
      _showError('No branch selected.');
      return;
    }

    final userScope = context.read<UserScopeService>();
    final reservationDateTime = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTimeSlot!.hour,
      _selectedTimeSlot!.minute,
    );

    setState(() => _isCreating = true);
    try {
      await _service.createReservation(
        branchId: _activeBranchId!,
        tableId: _selectedTableId!,
        tableName: _selectedTableName!,
        customerName: _nameCtrl.text.trim(),
        customerPhone:
            _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        partySize: _partySize,
        dateTime: reservationDateTime,
        notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        createdBy: userScope.userIdentifier.isNotEmpty
            ? userScope.userIdentifier
            : userScope.userEmail,
      );
      if (!mounted) return;
      _resetForm();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Row(children: [
          const Icon(Icons.check_circle_rounded, color: Colors.white),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Reservation created for ${_nameCtrl.text.isEmpty ? 'Guest' : ''} at ${ReservationTimeSlots.formatSlot(_selectedTimeSlot!)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ]),
        backgroundColor: Colors.green[700],
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 3),
      ));
    } catch (e) {
      if (mounted) _showError('Failed to create reservation: $e');
    } finally {
      if (mounted) setState(() => _isCreating = false);
    }
  }

  void _resetForm() {
    _nameCtrl.clear();
    _phoneCtrl.clear();
    _notesCtrl.clear();
    setState(() {
      _partySize = 2;
      _selectedTableId = null;
      _selectedTableName = null;
      _selectedDate = TimeUtils.nowQatar();
    });
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: Colors.red[700],
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  // ── Build ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          _buildHeader(isDark),
          Expanded(
            child: _activeBranchId == null
                ? _buildNoBranchState()
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ── Left: Reservation Form ──
                      SizedBox(
                        width: 380,
                        child: _buildReservationForm(isDark),
                      ),
                      const VerticalDivider(width: 1),
                      // ── Right: Reservations List ──
                      Expanded(child: _buildReservationList(isDark)),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? [const Color(0xFF1A0533), const Color(0xFF2D1B69)]
              : [const Color(0xFF8AB4F8), const Color(0xFF7C3AED)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF8AB4F8).withOpacity(0.3),
            blurRadius: 12,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.pop(context),
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.arrow_back_ios_new_rounded,
                  color: Colors.white, size: 18),
            ),
          ),
          const SizedBox(width: 16),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.15),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.event_available_rounded,
                color: Colors.white, size: 24),
          ),
          const SizedBox(width: 14),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Table Reservations',
                style: GoogleFonts.outfit(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              Text(
                'Manually book tables for customers',
                style: GoogleFonts.inter(
                  fontSize: 13,
                  color: Colors.white.withOpacity(0.75),
                ),
              ),
            ],
          ),
          const Spacer(),
          // Date badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.15),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white.withOpacity(0.2)),
            ),
            child: Row(
              children: [
                const Icon(Icons.calendar_today_rounded,
                    color: Colors.white, size: 14),
                const SizedBox(width: 8),
                Text(
                  _todayDateString(),
                  style: GoogleFonts.outfit(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _todayDateString() {
    final now = TimeUtils.nowQatar();
    const months = [
      '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${months[now.month]} ${now.day}, ${now.year}';
  }

  Widget _buildNoBranchState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.storefront_outlined, size: 64, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text(
            'No branch selected',
            style: GoogleFonts.outfit(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: Colors.grey[600]),
          ),
          const SizedBox(height: 8),
          Text(
            'Please select a branch from the top filter to manage reservations.',
            style: GoogleFonts.inter(fontSize: 14, color: Colors.grey[500]),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // ── Form ──────────────────────────────────────────────────────────────

  Widget _buildReservationForm(bool isDark) {
    return Container(
      color: isDark
          ? Colors.white.withOpacity(0.02)
          : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF8AB4F8).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.add_circle_outline_rounded,
                        color: Color(0xFF8AB4F8), size: 20),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'New Reservation',
                    style: GoogleFonts.outfit(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // Customer name
              _buildFieldLabel('Customer Name *'),
              const SizedBox(height: 6),
              TextFormField(
                controller: _nameCtrl,
                decoration: _inputDecoration(
                  hint: 'e.g. John Smith',
                  icon: Icons.person_outline_rounded,
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Required' : null,
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 16),

              // Phone
              _buildFieldLabel('Phone Number'),
              const SizedBox(height: 6),
              TextFormField(
                controller: _phoneCtrl,
                decoration: _inputDecoration(
                  hint: 'Optional',
                  icon: Icons.phone_outlined,
                ),
                keyboardType: TextInputType.phone,
              ),
              const SizedBox(height: 16),

              // Party size
              _buildFieldLabel('Party Size *'),
              const SizedBox(height: 6),
              _buildPartySizePicker(),
              const SizedBox(height: 16),

              // Date
              _buildFieldLabel('Date *'),
              const SizedBox(height: 6),
              _buildDatePicker(isDark),
              const SizedBox(height: 16),

              // Time
              _buildFieldLabel('Time Slot *'),
              const SizedBox(height: 6),
              _buildTimeSlotPicker(isDark),
              const SizedBox(height: 16),

              // Table selector
              _buildFieldLabel('Table *'),
              const SizedBox(height: 6),
              _buildTableSelector(isDark),
              const SizedBox(height: 16),

              // Notes
              _buildFieldLabel('Notes'),
              const SizedBox(height: 6),
              TextFormField(
                controller: _notesCtrl,
                decoration: _inputDecoration(
                  hint: 'Special requests, dietary needs...',
                  icon: Icons.notes_rounded,
                ),
                maxLines: 2,
                maxLength: 200,
              ),
              const SizedBox(height: 24),

              // Create button
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: _isCreating ? null : _createReservation,
                  icon: _isCreating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.event_available_rounded, size: 20),
                  label: Text(
                    _isCreating ? 'Creating...' : 'Create Reservation',
                    style: GoogleFonts.outfit(
                        fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8AB4F8),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: const Color(0xFF8AB4F8).withOpacity(0.5),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    elevation: 2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFieldLabel(String text) {
    return Text(
      text,
      style: GoogleFonts.inter(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Colors.grey[600],
        letterSpacing: 0.5,
      ),
    );
  }

  InputDecoration _inputDecoration({
    required String hint,
    required IconData icon,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
      prefixIcon: Icon(icon, size: 18, color: Colors.grey[500]),
      filled: true,
      fillColor: isDark ? Colors.white.withOpacity(0.05) : Colors.grey[50],
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: isDark ? Colors.white.withOpacity(0.08) : Colors.grey[200]!),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: isDark ? Colors.white.withOpacity(0.08) : Colors.grey[200]!),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF8AB4F8), width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Colors.red),
      ),
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    );
  }

  Widget _buildPartySizePicker() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          Icon(Icons.group_outlined, size: 18, color: Colors.grey[500]),
          const SizedBox(width: 10),
          Text(
            '$_partySize ${_partySize == 1 ? 'guest' : 'guests'}',
            style: GoogleFonts.outfit(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).textTheme.bodyLarge?.color,
            ),
          ),
          const Spacer(),
          _SmallButton(
            icon: Icons.remove_rounded,
            onTap: _partySize > 1
                ? () => setState(() => _partySize--)
                : null,
            color: Colors.red,
          ),
          const SizedBox(width: 8),
          _SmallButton(
            icon: Icons.add_rounded,
            onTap: _partySize < 50
                ? () => setState(() => _partySize++)
                : null,
            color: Colors.green,
          ),
        ],
      ),
    );
  }

  Widget _buildDatePicker(bool isDark) {
    final now = TimeUtils.nowQatar();
    return SizedBox(
      height: 44,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: 8,
        itemBuilder: (_, i) {
          final date = now.add(Duration(days: i));
          final isSelected = date.year == _selectedDate.year &&
              date.month == _selectedDate.month &&
              date.day == _selectedDate.day;
          final label = i == 0
              ? 'Today'
              : i == 1
                  ? 'Tomorrow'
                  : _shortDate(date);

          return GestureDetector(
            onTap: () => setState(() => _selectedDate = date),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: const EdgeInsets.only(right: 10),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF8AB4F8)
                    : isDark
                        ? Colors.white.withOpacity(0.05)
                        : Colors.grey[100],
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isSelected
                      ? const Color(0xFF8AB4F8)
                      : Theme.of(context).dividerColor,
                ),
              ),
              child: Text(
                label,
                style: GoogleFonts.outfit(
                  fontSize: 13,
                  fontWeight:
                      isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected
                      ? Colors.white
                      : Theme.of(context).textTheme.bodyMedium?.color,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _shortDate(DateTime d) {
    const months = [
      '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${months[d.month]} ${d.day}';
  }

  Widget _buildTimeSlotPicker(bool isDark) {
    final slots = ReservationTimeSlots.getSlotsForDate(_selectedDate);
    return SizedBox(
      height: 44,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: slots.length,
        itemBuilder: (_, i) {
          final slot = slots[i];
          final isSelected = _selectedTimeSlot != null &&
              _selectedTimeSlot!.hour == slot.hour &&
              _selectedTimeSlot!.minute == slot.minute;

          return GestureDetector(
            onTap: () => setState(() => _selectedTimeSlot = slot),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF8AB4F8)
                    : isDark
                        ? Colors.white.withOpacity(0.05)
                        : Colors.grey[100],
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isSelected
                      ? const Color(0xFF8AB4F8)
                      : Theme.of(context).dividerColor,
                ),
              ),
              child: Text(
                ReservationTimeSlots.formatSlot(slot),
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight:
                      isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected
                      ? Colors.white
                      : Theme.of(context).textTheme.bodyMedium?.color,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTableSelector(bool isDark) {
    if (_isLoadingTables) {
      return const LinearProgressIndicator(color: Color(0xFF8AB4F8));
    }
    if (_availableTables.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.orange.withOpacity(0.3)),
        ),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange[700]),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'No tables configured for this branch.',
                style: TextStyle(color: Colors.orange),
              ),
            ),
          ],
        ),
      );
    }

    final tableList = _availableTables.entries.toList()
      ..sort((a, b) => (a.value['name'] ?? a.key)
          .toString()
          .compareTo((b.value['name'] ?? b.key).toString()));

    return DropdownButtonFormField<String>(
      value: _selectedTableId,
      decoration: _inputDecoration(
        hint: 'Select a table',
        icon: Icons.table_bar_rounded,
      ),
      items: tableList.map((entry) {
        final name = entry.value['name']?.toString() ?? 'Table ${entry.key}';
        final seats = entry.value['seats']?.toString();
        final status =
            (entry.value['status'] ?? 'available').toString().toLowerCase();
        final color = _statusColor(status);

        return DropdownMenuItem<String>(
          value: entry.key,
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Text(name,
                  style: GoogleFonts.outfit(fontWeight: FontWeight.w600)),
              if (seats != null) ...[
                const SizedBox(width: 6),
                Text('($seats seats)',
                    style: TextStyle(fontSize: 12, color: Colors.grey[500])),
              ],
              const SizedBox(width: 6),
              if (status == 'reserved')
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text('Reserved',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: Colors.orange[800])),
                ),
            ],
          ),
        );
      }).toList(),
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
      dropdownColor:
          isDark ? const Color(0xFF1E1E2E) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
    );
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'occupied':
        return Colors.red;
      case 'reserved':
        return Colors.orange;
      case 'dirty':
        return Colors.brown;
      default:
        return Colors.green;
    }
  }

  // ── Reservation List ─────────────────────────────────────────────────────

  Widget _buildReservationList(bool isDark) {
    if (_activeBranchId == null) return const SizedBox.shrink();

    return Column(
      children: [
        // Tab bar
        Container(
          color: isDark
              ? Colors.white.withOpacity(0.02)
              : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
          child: TabBar(
            controller: _tabController,
            labelColor: const Color(0xFF8AB4F8),
            unselectedLabelColor: Colors.grey[600],
            indicatorColor: const Color(0xFF8AB4F8),
            indicatorWeight: 2.5,
            labelStyle:
                GoogleFonts.outfit(fontSize: 13, fontWeight: FontWeight.bold),
            unselectedLabelStyle:
                GoogleFonts.outfit(fontSize: 13, fontWeight: FontWeight.w500),
            tabs: const [
              Tab(text: 'Today'),
              Tab(text: 'Upcoming'),
              Tab(text: 'All'),
            ],
          ),
        ),
        // List
        Expanded(
          child: StreamBuilder<List<TableReservation>>(
            stream: _currentStream,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(
                    child: CircularProgressIndicator(color: Color(0xFF8AB4F8)));
              }
              if (snap.hasError) {
                return Center(child: Text('Error: ${snap.error}'));
              }
              final reservations = snap.data ?? [];
              if (reservations.isEmpty) {
                return _buildEmptyReservationsState();
              }
              return ListView.separated(
                padding: const EdgeInsets.all(20),
                itemCount: reservations.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (_, i) => _ReservationCard(
                  reservation: reservations[i],
                  branchId: _activeBranchId!,
                  service: _service,
                  onSeatReservation: (r) {
                    widget.onSeatReservation?.call(
                        r.tableId, r.tableName, r.partySize);
                    Navigator.pop(context);
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyReservationsState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.event_busy_rounded, size: 72, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text(
            'No reservations',
            style: GoogleFonts.outfit(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: Colors.grey[500],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Create a reservation using the form on the left.',
            style: GoogleFonts.inter(fontSize: 14, color: Colors.grey[400]),
          ),
        ],
      ),
    );
  }
}

// ── Reservation Card ─────────────────────────────────────────────────────────

class _ReservationCard extends StatelessWidget {
  final TableReservation reservation;
  final String branchId;
  final ReservationService service;
  final void Function(TableReservation) onSeatReservation;

  const _ReservationCard({
    required this.reservation,
    required this.branchId,
    required this.service,
    required this.onSeatReservation,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final status = reservation.status;
    final statusColor = _statusColor(status);
    final bgColor = isDark
        ? Colors.white.withOpacity(0.03)
        : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: statusColor.withOpacity(status.isActive ? 0.4 : 0.15),
          width: status.isActive ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: statusColor.withOpacity(status.isActive ? 0.06 : 0.02),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top row: time + status badge
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        statusColor.withOpacity(0.15),
                        statusColor.withOpacity(0.05),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border:
                        Border.all(color: statusColor.withOpacity(0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.access_time_rounded,
                          size: 13, color: statusColor),
                      const SizedBox(width: 5),
                      Text(
                        reservation.timeDisplay,
                        style: GoogleFonts.outfit(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: statusColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // Date if not today
                if (reservation.dateDisplay != 'Today')
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.grey.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      reservation.dateDisplay,
                      style: GoogleFonts.inter(
                          fontSize: 11,
                          color: Colors.grey[600],
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                const Spacer(),
                // Status badge
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    status.displayLabel,
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: statusColor,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Customer info + table
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        reservation.customerName,
                        style: GoogleFonts.outfit(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color:
                              Theme.of(context).textTheme.bodyLarge?.color,
                        ),
                      ),
                      if (reservation.customerPhone != null) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(Icons.phone_outlined,
                                size: 12, color: Colors.grey[500]),
                            const SizedBox(width: 4),
                            Text(
                              reservation.customerPhone!,
                              style: GoogleFonts.inter(
                                  fontSize: 13, color: Colors.grey[500]),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.people_outline_rounded,
                              size: 14, color: Colors.grey[500]),
                          const SizedBox(width: 4),
                          Text(
                            '${reservation.partySize} guests',
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              color: Colors.grey[600],
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Icon(Icons.table_bar_rounded,
                              size: 14, color: Colors.grey[500]),
                          const SizedBox(width: 4),
                          Text(
                            reservation.tableName,
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              color: Colors.grey[600],
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      if (reservation.notes != null &&
                          reservation.notes!.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Icon(Icons.notes_rounded,
                                size: 13, color: Colors.orange[400]),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                reservation.notes!,
                                style: GoogleFonts.inter(
                                  fontSize: 12,
                                  color: Colors.orange[700],
                                  fontStyle: FontStyle.italic,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            // Action buttons (only for upcoming)
            if (status == ReservationStatus.upcoming) ...[
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 12),
              Row(
                children: [
                  // Seat Now
                  Expanded(
                    flex: 2,
                    child: _ActionButton(
                      label: 'Seat Now',
                      icon: Icons.event_seat_rounded,
                      color: Colors.green,
                      onTap: () => _handleSeat(context),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // No Show
                  Expanded(
                    child: _ActionButton(
                      label: 'No Show',
                      icon: Icons.person_off_rounded,
                      color: Colors.orange,
                      onTap: () => _handleNoShow(context),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Cancel
                  Expanded(
                    child: _ActionButton(
                      label: 'Cancel',
                      icon: Icons.cancel_outlined,
                      color: Colors.red,
                      onTap: () => _handleCancel(context),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Color _statusColor(ReservationStatus status) {
    switch (status) {
      case ReservationStatus.upcoming:
        return Colors.blue;
      case ReservationStatus.seated:
        return Colors.green;
      case ReservationStatus.cancelled:
        return Colors.grey;
      case ReservationStatus.noShow:
        return Colors.red;
    }
  }

  Future<void> _handleSeat(BuildContext context) async {
    final confirmed = await _confirmDialog(
      context,
      title: 'Seat ${reservation.customerName}?',
      message:
          'This will mark the reservation as seated and open ${reservation.tableName} for order taking.',
      confirmLabel: 'Seat Now',
      confirmColor: Colors.green,
    );
    if (confirmed != true || !context.mounted) return;

    try {
      await service.seatReservation(
        branchId: branchId,
        reservationId: reservation.id,
        tableId: reservation.tableId,
      );
      if (context.mounted) {
        onSeatReservation(reservation);
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Error: $e'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  Future<void> _handleNoShow(BuildContext context) async {
    final confirmed = await _confirmDialog(
      context,
      title: 'Mark as No Show?',
      message:
          'This will mark ${reservation.customerName} as a no-show and free ${reservation.tableName}.',
      confirmLabel: 'Mark No Show',
      confirmColor: Colors.orange,
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await service.markNoShow(
        branchId: branchId,
        reservationId: reservation.id,
        tableId: reservation.tableId,
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    }
  }

  Future<void> _handleCancel(BuildContext context) async {
    final confirmed = await _confirmDialog(
      context,
      title: 'Cancel Reservation?',
      message:
          'This will cancel the reservation for ${reservation.customerName} and free ${reservation.tableName}.',
      confirmLabel: 'Cancel Reservation',
      confirmColor: Colors.red,
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await service.cancelReservation(
        branchId: branchId,
        reservationId: reservation.id,
        tableId: reservation.tableId,
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red));
      }
    }
  }

  Future<bool?> _confirmDialog(
    BuildContext context, {
    required String title,
    required String message,
    required String confirmLabel,
    required Color confirmColor,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title,
            style: GoogleFonts.outfit(fontWeight: FontWeight.bold)),
        content: Text(message, style: GoogleFonts.inter()),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Colors.grey[600])),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: confirmColor,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }
}

// ── Small helper widgets ───────────────────────────────────────────────────────

class _SmallButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final Color color;

  const _SmallButton(
      {required this.icon, required this.onTap, required this.color});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedOpacity(
        opacity: onTap != null ? 1.0 : 0.35,
        duration: const Duration(milliseconds: 150),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withOpacity(0.3)),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(height: 3),
            Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
