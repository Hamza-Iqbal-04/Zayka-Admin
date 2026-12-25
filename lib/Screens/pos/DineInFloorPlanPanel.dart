import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../constants.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/pos/pos_service.dart';
import '../../services/pos/pos_order_query_service.dart';
import '../../services/pos/reservation_model.dart';
import '../../services/pos/reservation_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/qr/qr_token_service.dart';
import '../../Widgets/PrintingService.dart';
import '../management/TableDialogHelper.dart';
import '../management/table_data_utils.dart';

import 'GenerateQrDialog.dart';
import 'TableOrdersDialog.dart';
import 'QrBillRequestDialog.dart';
import 'force_clear_pin_dialog.dart';
import 'components/reserved_table_action_dialog.dart';

// EC-FLOOR-1 FIX: Removed file-level singleton _sharedReservationService.
// ReservationService instances are scoped to state and passed down.

class DineInFloorPlanPanel extends StatefulWidget {
  final VoidCallback onSwitchToPos;

  const DineInFloorPlanPanel({
    super.key,
    required this.onSwitchToPos,
  });

  @override
  State<DineInFloorPlanPanel> createState() => _DineInFloorPlanPanelState();
}

class _DineInFloorPlanPanelState extends State<DineInFloorPlanPanel>
    with WidgetsBindingObserver {
  static final Map<String, String> _floorPreferences = {};
  final ReservationService _reservationService = ReservationService();
  String? _lastReservationHoldSyncBranchId;
  bool _reservationHoldSyncQueued = false;
  Timer? _reservationHoldTimer;
  Timer? _streamHealthTimer;
  Timer? _refreshingFloorTimer;
  bool _isRefreshingFloorStreams = false;
  Map<String, dynamic> _lastKnownTables = {};

  String get _selectedFloor {
    final branchId = _currentBranchId;
    return _floorPreferences[branchId] ?? 'All';
  }

  set _selectedFloor(String value) {
    final branchId = _currentBranchId;
    if (branchId.isNotEmpty) {
      _floorPreferences[branchId] = value;
    }
  }

  List<String> _extractAvailableZones(Map<String, dynamic> tables) {
    final zones = <String>{};
    for (final entry in tables.entries) {
      final data = _asStringMap(entry.value);
      final z = TableDataUtils.zone(data);
      if (z.isNotEmpty && z.toLowerCase() != 'all') {
        zones.add(z);
      }
    }
    // EC-FLOOR-3 FIX: Return configured zones without blindly injecting 'Main'
    return zones.toList()..sort();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reservationHoldTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (!mounted) return;
      final branchId = _currentBranchId;
      if (branchId.isEmpty) return;
      _lastReservationHoldSyncBranchId = null;
      _queueReservationHoldSync(branchId);
    });
    _streamHealthTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      if (!mounted) return;
      _resetFloorStreams(showRefreshing: true);
    });
  }

  // Cached QR streams to avoid recreating on every build (M4 fix).
  Stream<QuerySnapshot<Map<String, dynamic>>>? _pendingRequestsStream;
  String _pendingRequestsBranchId = '';

  // F2 FIX: Cached tables stream to avoid recreating on every build.
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _cachedTablesStream;
  String _tablesStreamBranchId = '';

  // F3 FIX: Cached active orders stream to avoid recreating on every build.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
      _cachedOrdersStream;
  String _ordersStreamBranchKey = '';
  final ScrollController _floorGridScrollController = ScrollController();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reservationHoldTimer?.cancel();
    _streamHealthTimer?.cancel();
    _refreshingFloorTimer?.cancel();
    _floorGridScrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resetFloorStreams(showRefreshing: true);
    }
  }

  void _resetFloorStreams({bool showRefreshing = false}) {
    _pendingRequestsStream = null;
    _pendingRequestsBranchId = '';
    _cachedTablesStream = null;
    _tablesStreamBranchId = '';
    _cachedOrdersStream = null;
    _ordersStreamBranchKey = '';
    if (!mounted || !showRefreshing) return;
    setState(() => _isRefreshingFloorStreams = true);
    _refreshingFloorTimer?.cancel();
    // S3 FIX: Reduced from 1200ms to 400ms for responsive floor stream refreshes
    _refreshingFloorTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => _isRefreshingFloorStreams = false);
    });
  }

  String get _currentBranchId {
    try {
      final pos = Provider.of<PosService>(context, listen: false);
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      // EC-FLOOR-4 FIX: Normalize activeBranchId resolution with trim and guard empty strings
      final posBranch = pos.activeBranchId?.trim();
      if (posBranch != null && posBranch.isNotEmpty) {
        return posBranch;
      }
      final filterBranch =
          branchFilter.effectiveSelectedBranchId(userScope.branchIds)?.trim();
      return (filterBranch != null && filterBranch.isNotEmpty) ? filterBranch : '';
    } catch (_) {
      return '';
    }
  }

  bool _isEditMode = false;

  /// Returns a cached pending-requests stream, recreating only when branch changes.
  Stream<QuerySnapshot<Map<String, dynamic>>> _getPendingRequestsStream(
      String branchId) {
    if (branchId != _pendingRequestsBranchId ||
        _pendingRequestsStream == null) {
      _pendingRequestsBranchId = branchId;
      _pendingRequestsStream =
          QrTokenService().pendingServiceRequestsStream(branchId);
    }
    return _pendingRequestsStream!;
  }

  Map<String, dynamic> _asStringMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final pos = context.watch<PosService>();
    final branchFilter = context.watch<BranchFilterService>();
    final featureService = context.watch<AppFeatureService>();

    final showReservations = FeatureAccessMatrix.isPosSubFeatureAllowed(
      featureService,
      'table_reservations',
      isDevAdmin: false,
    );
    final showQrOrdering = FeatureAccessMatrix.isPosSubFeatureAllowed(
      featureService,
      'qr_ordering',
      isDevAdmin: userScope.isDevAdmin,
    );

    final isSuperAdmin = userScope.isSuperAdmin;
    final canManageTables = isSuperAdmin ||
        userScope.isDevAdmin ||
        userScope.role == 'branch_admin' ||
        userScope.role == 'manager' ||
        userScope.permissions[Permissions.canManageSettings] == true ||
        userScope.permissions['manage_tables'] == true ||
        userScope.permissions['pos_settings'] == true ||
        userScope.permissions['all'] == true;
    final canManageQr = canManageTables ||
        userScope.permissions[Permissions.canManagePOS] == true;

    // EC-FLOOR-5 FIX: Automatically exit edit mode if management permissions are revoked mid-session
    if (_isEditMode && !canManageTables) {
      _isEditMode = false;
    }
    final activeEditMode = canManageTables && _isEditMode;

    // EC-FLOOR-4 FIX: Prioritize explicitly selected POS branch for the floor plan
    final posBranch = pos.activeBranchId?.trim();
    final currentBranchId = (posBranch != null && posBranch.isNotEmpty)
        ? posBranch
        : (branchFilter.effectiveSelectedBranchId(userScope.branchIds)?.trim() ?? '');

    final effectiveBranchIds =
        currentBranchId.isNotEmpty ? [currentBranchId] : <String>[];

    final colors = context.appColors;
    final Color cardBg = colors.surface;
    if (currentBranchId.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24.0),
        child: _buildEmptyState(
          'No branch selected',
          'Select one branch from the appbar before using the floor plan.',
        ),
      );
    }
    _queueReservationHoldSync(currentBranchId);

    return Container(
      color: cardBg,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
              // ── Header ──
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Icon(Icons.table_bar,
                                color: colors.primary, size: 28),
                          ),
                          const SizedBox(width: 16),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Floor Plan',
                                    style: TextStyle(
                                        fontSize: 24,
                                        fontWeight: FontWeight.bold,
                                        color: colors.textPrimary)),
                                Text(
                                  activeEditMode
                                      ? 'Edit mode: Tap tables to modify or add new ones'
                                      : 'Select a table to manage orders',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 14,
                                      color: activeEditMode
                                          ? Colors.orange[800]
                                          : colors.textMuted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // ── Service Requests Button ──
                          StreamBuilder<QuerySnapshot>(
                            stream: _getPendingRequestsStream(currentBranchId),
                            builder: (context, snapshot) {
                              final pendingCount =
                                  snapshot.data?.docs.length ?? 0;
                              final requestColor =
                                  pendingCount > 0 ? Colors.red : Colors.blue;
                              return Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Tooltip(
                                    message: 'Service requests',
                                    child: SizedBox.square(
                                      dimension: 44,
                                      child: ElevatedButton(
                                        onPressed: () =>
                                            _showServiceRequestsDialog(context),
                                        style: ElevatedButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          backgroundColor:
                                              requestColor.withValues(alpha: 0.1),
                                          foregroundColor: requestColor,
                                          elevation: 0,
                                          side: BorderSide(
                                              color: requestColor, width: 1),
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12)),
                                        ),
                                        child: const Icon(
                                            Icons.front_hand_rounded,
                                            size: 20),
                                      ),
                                    ),
                                  ),
                                  if (pendingCount > 0)
                                    Positioned(
                                      right: -5,
                                      top: -5,
                                      child: Container(
                                        padding: const EdgeInsets.all(4),
                                        decoration: const BoxDecoration(
                                            color: Colors.red,
                                            shape: BoxShape.circle),
                                        constraints: const BoxConstraints(
                                            minWidth: 18, minHeight: 18),
                                        child: Text(
                                          '$pendingCount',
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold),
                                          textAlign: TextAlign.center,
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                          // Table Management Controls
                          if (canManageTables) ...[
                            if (activeEditMode)
                              ElevatedButton.icon(
                                onPressed: () => _showAddTableDialog(
                                  context,
                                  currentBranchId,
                                  allTables: _lastKnownTables,
                                ),
                                icon: const Icon(Icons.add),
                                label: const Text('Add Table'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: colors.primary,
                                  foregroundColor: colors.onPrimary,
                                ),
                              ),
                            Tooltip(
                              message: activeEditMode
                                  ? 'Done editing floor plan'
                                  : 'Edit floor plan',
                              child: SizedBox.square(
                                dimension: 44,
                                child: ElevatedButton(
                                  onPressed: () {
                                    setState(() {
                                      _isEditMode = !_isEditMode;
                                    });
                                  },
                                  style: ElevatedButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    backgroundColor: activeEditMode
                                        ? Colors.green
                                        : colors.surfaceSubtle,
                                    foregroundColor: activeEditMode
                                        ? Colors.white
                                        : colors.primary,
                                    elevation: 0,
                                    side: BorderSide(
                                      color: activeEditMode
                                          ? Colors.green
                                          : colors.primary
                                              .withValues(alpha: 0.22),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  child: Icon(
                                    activeEditMode
                                        ? Icons.check_rounded
                                        : Icons.edit_rounded,
                                    size: 20,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Legend
                  Wrap(
                    spacing: 16,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _buildLegendDot(Colors.green, 'Available'),
                      _buildLegendDot(Colors.red, 'Occupied'),
                      if (showReservations)
                        _buildLegendDot(Colors.orange, 'Reserved'),
                      _buildLegendDot(Colors.amber, 'Stuck'),
                      _buildLegendDot(Colors.brown, 'Needs Cleaning'),
                      _buildLegendDot(Colors.cyan, 'QR Active'),
                      _buildLegendDot(Colors.purple, 'Bill Requested'),
                      _buildLegendDot(Colors.deepOrange, 'Waiter Called'),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 24),
              if (_isRefreshingFloorStreams) ...[
                Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Refreshing floor...',
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              // ── Floor Plan Grid ──
              Expanded(
                child: StreamBuilder<
                    List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                  stream:
                      _getActiveTableOrdersStream(context, effectiveBranchIds),
                  builder: (context, ordersSnapshot) {
                    final ordersStreamHealthy = !ordersSnapshot.hasError;
                    final occupiedTableIds = <String>{};
                    final occupiedTableNames = <String>{};
                    if (ordersSnapshot.hasData) {
                      for (final doc in ordersSnapshot.data!) {
                        final data = doc.data();
                        final tid = data['tableId']?.toString().trim() ?? '';
                        final tName =
                            data['tableName']?.toString().trim() ?? '';
                        final tNum =
                            data['tableNumber']?.toString().trim() ?? '';
                        if (PosService.isActiveTableOccupyingOrderData(
                          data,
                          tableId: tid.isNotEmpty ? tid : null,
                          tableName: tName.isNotEmpty
                              ? tName
                              : (tNum.isNotEmpty ? tNum : null),
                        )) {
                          if (tid.isNotEmpty) {
                            occupiedTableIds.add(tid);
                            occupiedTableNames.add(tid.toLowerCase());
                          }
                          if (tName.isNotEmpty) {
                            occupiedTableNames.add(tName.toLowerCase());
                          }
                          if (tNum.isNotEmpty) {
                            occupiedTableNames.add(tNum.toLowerCase());
                          }
                        }
                      }
                    }

                    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _getPendingRequestsStream(currentBranchId),
                      builder: (context, requestSnapshot) {
                        if (requestSnapshot.hasError) {
                          return _buildEmptyState(
                            'Could not load floor plan',
                            PosService.displayError(requestSnapshot.error),
                          );
                        }
                        final requestsByTable =
                            <String, List<Map<String, dynamic>>>{};
                        for (final doc in requestSnapshot.data?.docs ?? []) {
                          final data = doc.data();
                          final tableId = data['tableId']?.toString() ?? '';
                          if (tableId.isEmpty) continue;
                          requestsByTable
                              .putIfAbsent(tableId, () => [])
                              .add({'id': doc.id, ...data});
                        }

                        return StreamBuilder<List<TableReservation>>(
                          stream: showReservations
                              ? _reservationService
                                  .streamFloorReservations(currentBranchId)
                              : Stream<List<TableReservation>>.value(const []),
                          builder: (context, reservationSnapshot) {
                            if (reservationSnapshot.hasError) {
                              return _buildEmptyState(
                                'Could not load floor plan',
                                PosService.displayError(
                                  reservationSnapshot.error,
                                ),
                              );
                            }
                            final reservationsByTable =
                                <String, List<TableReservation>>{};
                            final nowQatar = TimeUtils.nowQatar();
                            for (final reservation
                                in reservationSnapshot.data ?? const []) {
                              if (reservation.effectiveTableIds.isEmpty) continue;
                              final isToday =
                                  reservation.dateTime.year == nowQatar.year &&
                                      reservation.dateTime.month ==
                                          nowQatar.month &&
                                      reservation.dateTime.day == nowQatar.day;
                              if (!isToday) continue;
                              for (final tId in reservation.effectiveTableIds) {
                                reservationsByTable
                                    .putIfAbsent(tId, () => [])
                                    .add(reservation);
                              }
                            }

                            return StreamBuilder(
                              stream:
                                  _getTablesStream(context, effectiveBranchIds),
                              builder: (context, AsyncSnapshot snapshot) {
                                if (ordersSnapshot.hasError) {
                                  return _buildEmptyState(
                                    'Could not verify active table orders',
                                    PosService.displayError(
                                      ordersSnapshot.error,
                                    ),
                                  );
                                }
                                if (snapshot.hasError) {
                                  return _buildEmptyState(
                                    'Could not load floor plan',
                                    PosService.displayError(snapshot.error),
                                  );
                                }
                                if (snapshot.connectionState ==
                                        ConnectionState.waiting &&
                                    !snapshot.hasData) {
                                  return const Center(
                                      child: CircularProgressIndicator(
                                          color: Color(0xFF8AB4F8)));
                                }

                                if (!snapshot.hasData ||
                                    snapshot.data == null) {
                                  return _buildEmptyState(
                                      'No tables configured',
                                      'Set up tables to start managing dine-in orders');
                                }

                                final branchData =
                                    _asStringMap(snapshot.data!.data());
                                final tables =
                                    TableDataUtils.tablesFromBranch(branchData);
                                _lastKnownTables = tables;

                                if (tables.isEmpty) {
                                  return _buildEmptyState('No tables found',
                                      'Use the Edit Floor Plan button to add tables');
                                }

                                final tableEntries = tables.entries
                                    .where((entry) =>
                                        _asStringMap(entry.value).isNotEmpty)
                                    .toList()
                                  ..sort((a, b) {
                                    final dataA = _asStringMap(a.value);
                                    final dataB = _asStringMap(b.value);
                                    return (dataA['name'] ?? a.key)
                                        .toString()
                                        .compareTo((dataB['name'] ?? b.key)
                                            .toString());
                                  });

                                // Extract unique zones/floors
                                final zones = <String>{'All'};
                                for (final entry in tableEntries) {
                                  final data = _asStringMap(entry.value);
                                  final zone = TableDataUtils.zone(data);
                                  if (zone.isNotEmpty && zone.toLowerCase() != 'all') {
                                    zones.add(zone);
                                  }
                                }

                                // Filter by selected floor/zone
                                final filtered = _selectedFloor == 'All'
                                    ? tableEntries
                                    : tableEntries.where((e) {
                                        final data = _asStringMap(e.value);
                                        final zone = TableDataUtils.zone(data);
                                        return zone.toLowerCase().trim() ==
                                            _selectedFloor.toLowerCase().trim();
                                      }).toList();

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Zone/Floor tabs
                                    if (zones.length > 1 || (canManageTables && activeEditMode))
                                      SizedBox(
                                        height: 44,
                                        child: ListView(
                                          scrollDirection: Axis.horizontal,
                                          children: [
                                            ...zones.map((zone) {
                                              final isSelected =
                                                  _selectedFloor.toLowerCase().trim() ==
                                                      zone.toLowerCase().trim();
                                              return Padding(
                                                padding: const EdgeInsets.only(
                                                    right: 12),
                                                child: FilterChip(
                                                  showCheckmark: false,
                                                  label: Text(zone),
                                                  selected: isSelected,
                                                  selectedColor:
                                                      const Color(0xFF8AB4F8),
                                                  backgroundColor: Theme.of(
                                                                  context)
                                                              .brightness ==
                                                          Brightness.dark
                                                      ? Colors.white
                                                          .withValues(alpha: 0.02)
                                                      : Theme.of(context)
                                                                  .brightness ==
                                                              Brightness.dark
                                                          ? const Color(
                                                              0xFF303134)
                                                          : Colors.white,
                                                  labelStyle: TextStyle(
                                                    color: isSelected
                                                        ? Colors.white
                                                        : Colors.grey[700],
                                                    fontWeight: isSelected
                                                        ? FontWeight.bold
                                                        : FontWeight.w500,
                                                    fontSize: 14,
                                                  ),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                          horizontal: 16,
                                                          vertical: 10),
                                                  onSelected: (_) => setState(
                                                      () =>
                                                          _selectedFloor = zone),
                                                  shape: RoundedRectangleBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              24),
                                                      side: BorderSide(
                                                        color: isSelected
                                                            ? const Color(
                                                                0xFF8AB4F8)
                                                            : Colors.grey[300]!,
                                                      )),
                                                ),
                                              );
                                            }),
                                            if (canManageTables && activeEditMode)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    right: 12),
                                                child: ActionChip(
                                                  avatar: const Icon(
                                                      Icons.add_rounded,
                                                      size: 16),
                                                  label: const Text(
                                                      '+ New Table / Floor'),
                                                  onPressed: () =>
                                                      _showAddTableDialog(
                                                    context,
                                                    currentBranchId,
                                                    allTables: tables,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    if (zones.length > 1 || (canManageTables && activeEditMode))
                                      const SizedBox(height: 20),

                                    // Tables grid or empty floor state
                                    if (filtered.isEmpty)
                                      Expanded(
                                        child: Center(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 24.0, vertical: 32.0),
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.deck_outlined,
                                                    size: 56,
                                                    color: colors.textMuted
                                                        .withValues(alpha: 0.5)),
                                                const SizedBox(height: 16),
                                                Text(
                                                  _selectedFloor == 'All'
                                                      ? 'No tables configured yet'
                                                      : 'No tables on "$_selectedFloor"',
                                                  style: TextStyle(
                                                    fontSize: 18,
                                                    fontWeight: FontWeight.w600,
                                                    color: colors.textPrimary,
                                                  ),
                                                ),
                                                const SizedBox(height: 8),
                                                Text(
                                                  _selectedFloor == 'All'
                                                      ? 'Add your first dining table to start taking orders.'
                                                      : 'Create a table on this floor or switch to another floor.',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                      fontSize: 14,
                                                      color: colors.textMuted),
                                                ),
                                                const SizedBox(height: 20),
                                                Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    if (canManageTables)
                                                      ElevatedButton.icon(
                                                        onPressed: () =>
                                                            _showAddTableDialog(
                                                          context,
                                                          currentBranchId,
                                                          allTables: tables,
                                                        ),
                                                        icon: const Icon(
                                                            Icons.add_rounded,
                                                            size: 18),
                                                        label: Text(
                                                            'Add Table to $_selectedFloor'),
                                                        style: ElevatedButton
                                                            .styleFrom(
                                                          backgroundColor:
                                                              colors.primary,
                                                          foregroundColor:
                                                              colors.onPrimary,
                                                        ),
                                                      ),
                                                    if (_selectedFloor !=
                                                        'All') ...[
                                                      const SizedBox(width: 12),
                                                      OutlinedButton(
                                                        onPressed: () =>
                                                            setState(() =>
                                                                _selectedFloor =
                                                                    'All'),
                                                        child: const Text(
                                                            'View All Tables'),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      )
                                    else
                                      Expanded(
                                        child: Scrollbar(
                                          controller:
                                              _floorGridScrollController,
                                          thumbVisibility: true,
                                          interactive: true,
                                          thickness: 10,
                                          radius: const Radius.circular(8),
                                          child: GridView.builder(
                                            controller:
                                                _floorGridScrollController,
                                            primary: false,
                                            gridDelegate:
                                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                              maxCrossAxisExtent: 180,
                                              crossAxisSpacing: 20,
                                              mainAxisSpacing: 20,
                                              childAspectRatio: 1.0,
                                            ),
                                            itemCount: filtered.length,
                                            itemBuilder: (context, index) {
                                          final entry = filtered[index];
                                          final tableData =
                                              _asStringMap(entry.value);
                                          return _FullScreenFloorPlanTable(
                                            // F8 FIX: Add key to prevent widget
                                            // state reuse on filter/reorder.
                                            key: ValueKey(entry.key),
                                            tableId: entry.key,
                                            tableData: tableData,
                                            occupiedTableIds: occupiedTableIds,
                                            occupiedTableNames:
                                                occupiedTableNames,
                                            showQrOrdering: showQrOrdering,
                                            canManageQr: canManageQr,
                                            serviceRequests:
                                                requestsByTable[entry.key] ??
                                                    const [],
                                            reservations: reservationsByTable[
                                                    entry.key] ??
                                                const [],
                                            orderStreamHealthy:
                                                ordersStreamHealthy,
                                            isEditMode: activeEditMode,
                                            branchId: currentBranchId,
                                            reservationService: _reservationService,
                                            onServiceRequestTap:
                                                (tableId, tableName, reqs) {
                                              _openTableServiceRequest(
                                                context,
                                                tableId: tableId,
                                                tableName: tableName,
                                                branchId: currentBranchId,
                                                serviceRequests: reqs,
                                              );
                                            },
                                            onSeatReservation: (hold) {
                                              _handleSeatReservation(
                                                  context,
                                                  hold,
                                                  currentBranchId);
                                            },
                                            onSelect: (tableId, tableName) {
                                              if (activeEditMode) {
                                                _showEditTableDialog(
                                                    context,
                                                    currentBranchId,
                                                    tableId,
                                                    tableData,
                                                    tables);
                                              } else {
                                                _handleTableSelect(
                                                    context,
                                                    tableId,
                                                    tableName,
                                                    currentBranchId,
                                                    maxSeats: tableData[
                                                                'seats'] !=
                                                            null
                                                        ? int.tryParse(
                                                            tableData['seats']
                                                                .toString())
                                                        : null);
                                              }
                                            },
                                            onOccupiedTap:
                                                (tableId, tableName) {
                                              if (activeEditMode) {
                                                _showEditTableDialog(
                                                    context,
                                                    currentBranchId,
                                                    tableId,
                                                    tableData,
                                                    tables);
                                              } else {
                                                _handleOccupiedTableTap(
                                                    context,
                                                    tableId,
                                                    tableName,
                                                    currentBranchId);
                                              }
                                            },
                                            onLongPress: (tableId, tableName) {
                                              if (!activeEditMode) {
                                                _showTableOptions(
                                                    context,
                                                    tableId,
                                                    tableName,
                                                    currentBranchId,
                                                    tableData,
                                                    showQrOrdering:
                                                        showQrOrdering,
                                                    canManageQr: canManageQr);
                                              }
                                            },
                                          );
                                        },
                                      ),
                                        ),
                                      ),
                                  ],
                                );
                              },
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
  }

  Widget _buildEmptyState(String title, String subtitle) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.table_bar, size: 80, color: Colors.grey[300]),
          const SizedBox(height: 24),
          Text(title,
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey[600])),
          const SizedBox(height: 8),
          Text(subtitle,
              style: TextStyle(fontSize: 15, color: Colors.grey[500])),
        ],
      ),
    );
  }

  void _queueReservationHoldSync(String branchId) {
    if (mounted) {
      try {
        final featureService = context.read<AppFeatureService>();
        final showReservations = FeatureAccessMatrix.isPosSubFeatureAllowed(
          featureService,
          'table_reservations',
          isDevAdmin: false,
        );
        if (!showReservations) return;
      } catch (_) {}
    }
    if (branchId.isEmpty ||
        _reservationHoldSyncQueued ||
        _lastReservationHoldSyncBranchId == branchId) {
      return;
    }
    _reservationHoldSyncQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await _reservationService.syncReservationHoldsForBranch(branchId);
        _lastReservationHoldSyncBranchId = branchId;
      } catch (e) {
        debugPrint('DineInFloorPlanPanel: reservation hold sync skipped: $e');
      } finally {
        _reservationHoldSyncQueued = false;
      }
    });
  }

  Widget _buildLegendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 6),
        Text(label,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: Colors.grey[700])),
      ],
    );
  }

  // F2 FIX: Cache the tables stream to prevent creating a new Firestore
  // listener on every build. Only recreate when the branch changes.
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _getTablesStream(
      BuildContext context, List<String> branchIds) {
    try {
      final branchId = branchIds
          .map((id) => id.trim())
          .firstWhere((id) => id.isNotEmpty, orElse: () => '');
      if (branchId.isEmpty) return null;
      if (branchId != _tablesStreamBranchId || _cachedTablesStream == null) {
        _tablesStreamBranchId = branchId;
        _cachedTablesStream = FirebaseFirestore.instance
            .collection('Branch')
            .doc(branchId)
            .snapshots();
      }
      return _cachedTablesStream;
    } catch (e) {
      return null;
    }
  }

  // F3 FIX: Cache the active orders stream to prevent creating new
  // Firestore listeners on every build.
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
      _getActiveTableOrdersStream(
          BuildContext context, List<String> branchIds) {
    try {
      if (branchIds.isEmpty) return null;
      final branchKey = branchIds.join(',');
      if (branchKey != _ordersStreamBranchKey || _cachedOrdersStream == null) {
        _ordersStreamBranchKey = branchKey;
        _cachedOrdersStream =
            PosOrderQueryService.activeDineInOrdersStream(branchIds);
      }
      return _cachedOrdersStream;
    } catch (e) {
      return null;
    }
  }

  Future<void> _handleSeatReservation(
      BuildContext context, TableReservation hold, String branchId) async {
    final userScope = context.read<UserScopeService>();
    final pos = context.read<PosService>();
    try {
      final result = await _reservationService.seatReservation(
        branchId: branchId,
        reservationId: hold.id,
        tableId: hold.tableId,
        handledBy: userScope.userIdentifier.isNotEmpty
            ? userScope.userIdentifier
            : 'Staff',
      );
      if (result.status != ReservationStatus.seated) {
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception(result.message),
            title: 'Cannot Seat Reservation',
          );
        }
        return;
      }
      if (pos.selectedTableId != null &&
          pos.selectedTableId != hold.tableId &&
          pos.cartItems.isNotEmpty) {
        pos.clearCartItemsOnly();
      }
      pos.setCustomer(hold.customerName, phone: hold.customerPhone);
      pos.setSelectedReservationId(hold.id);
      await pos.switchToTable(
        hold.tableId,
        hold.tableName,
        guestCount: hold.partySize,
        branchIds: [branchId],
      );
      widget.onSwitchToPos();
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception(ReservationService.displayReservationError(e)),
          title: 'Cannot Seat Reservation',
        );
      }
    }
  }

  Future<void> _handleTableSelect(
      BuildContext context, String tableId, String tableName, String branchId,
      {int? maxSeats}) async {
    int guestCount = 1;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            title: Text('Table $tableName'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Enter number of guests:'),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: guestCount > 1
                          ? () => setDialogState(() => guestCount--)
                          : null,
                    ),
                    Text('$guestCount',
                        style: const TextStyle(
                            fontSize: 24, fontWeight: FontWeight.bold)),
                    IconButton(
                      icon: const Icon(Icons.add_circle_outline),
                      onPressed: () => setDialogState(() => guestCount++),
                    ),
                  ],
                ),
                if (maxSeats != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Capacity: $maxSeats',
                        style:
                            const TextStyle(color: Colors.grey, fontSize: 12)),
                  ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8AB4F8),
                    foregroundColor: Colors.white),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Proceed'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true && context.mounted) {
      final pos = context.read<PosService>();
      pos.setCustomer('Walk-in Customer', phone: '');
      pos.setSelectedReservationId(null);

      // Instant switch: 0ms delay for cashier
      unawaited(pos.switchToTable(tableId, tableName,
          guestCount: guestCount, branchIds: [branchId]));
      widget.onSwitchToPos();

      // Perform backend seating hold asynchronously in the background
      unawaited(pos.seatTableDirectFirestore(
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
        guestCount: guestCount,
        allowReservedOverride: true,
      ).catchError((e) {
        debugPrint(
            '⚠️ [DineInFloorPlanPanel] Background seatTableDirectFirestore non-fatal: $e');
        return <String, dynamic>{};
      }));
    }
  }

  void _handleOccupiedTableTap(
      BuildContext context, String tableId, String tableName, String branchId) {
    final pos = context.read<PosService>();
    unawaited(pos.switchToTable(tableId, tableName, branchIds: [branchId]));
    widget.onSwitchToPos();
  }

  // ── Table Management Editing Methods ──

  bool _canManageTables(BuildContext context) {
    try {
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      return userScope.isSuperAdmin ||
          userScope.isDevAdmin ||
          userScope.role == 'branch_admin' ||
          userScope.role == 'manager' ||
          userScope.permissions[Permissions.canManageSettings] == true ||
          userScope.permissions['manage_tables'] == true ||
          userScope.permissions['pos_settings'] == true ||
          userScope.permissions['all'] == true;
    } catch (_) {
      return false;
    }
  }

  void _showAddTableDialog(
    BuildContext context,
    String branchId, {
    Map<String, dynamic>? allTables,
  }) {
    // SEC-1 FIX: Defensive check for table management permission before opening add dialog
    if (!_canManageTables(context)) {
      /* snackbar suppressed in POS */
      return;
    }
    final tables = allTables ?? _lastKnownTables;
    final zones = _extractAvailableZones(tables);
    final activeFloor = _selectedFloor;
    final initial = (activeFloor.isNotEmpty && activeFloor != 'All')
        ? activeFloor
        : (zones.isNotEmpty ? zones.first : 'Main');

    TableDialogHelper.showTableDialog(
      context,
      branchId: branchId,
      existingTableData: null,
      isEdit: false,
      initialZone: initial,
      availableZones: zones,
      onTableSaved: (savedTableId, savedZone) {
        if (mounted && savedZone.isNotEmpty) {
          setState(() {
            _selectedFloor = savedZone;
          });
        }
      },
    );
  }

  void _showEditTableDialog(
      BuildContext context,
      String branchId,
      String tableId,
      Map<String, dynamic> tableData,
      Map<String, dynamic> allTables) {
    // SEC-1 FIX: Defensive check for table management permission before opening edit dialog
    if (!_canManageTables(context)) {
      /* snackbar suppressed in POS */
      return;
    }
    final tables = allTables.isNotEmpty ? allTables : _lastKnownTables;
    final zones = _extractAvailableZones(tables);
    TableDialogHelper.showTableDialog(
      context,
      branchId: branchId,
      existingTableId: tableId,
      existingTableData: tableData,
      isEdit: true,
      initialZone: TableDataUtils.zone(tableData),
      availableZones: zones,
      onTableSaved: (savedTableId, savedZone) {
        if (mounted && savedZone.isNotEmpty) {
          setState(() {
            _selectedFloor = savedZone;
          });
        }
      },
    );
  }

  void _showServiceRequestsDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) {
        String selectedStatus = 'pending';
        final busyActionsByRequestId = <String, String>{};
        final statusOptions = <String, String>{
          'pending': 'Pending',
          'acknowledged': 'Acknowledged',
          'resolved': 'Resolved',
        };

        return StatefulBuilder(
          builder: (context, setDialogState) {
            final modalBounds = ResponsiveHelper.dialogConstraints(
              context,
              maxWidth: 680,
              maxHeight: 680,
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            );
            return Dialog(
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              child: ConstrainedBox(
                constraints: modalBounds,
                child: SizedBox(
                  width: modalBounds.maxWidth,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                  Row(
                    children: [
                      const Icon(Icons.notifications_active,
                          color: Color(0xFF8AB4F8)),
                      const SizedBox(width: 12),
                      Text('Service Requests',
                          style: GoogleFonts.outfit(
                              fontSize: 20, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close)),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: statusOptions.entries.map((entry) {
                      final selected = selectedStatus == entry.key;
                      return ChoiceChip(
                        label: Text(entry.value),
                        selected: selected,
                        onSelected: (_) =>
                            setDialogState(() => selectedStatus = entry.key),
                      );
                    }).toList(),
                  ),
                  const Divider(height: 32),
                  Flexible(
                    child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: QrTokenService().serviceRequestsStream(
                        _currentBranchId,
                        status: selectedStatus,
                      ),
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                                ConnectionState.waiting &&
                            !snapshot.hasData) {
                          return const Center(
                              child: CircularProgressIndicator());
                        }
                        if (snapshot.hasError) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                'Could not load service requests. Please try again.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          );
                        }
                        var docs = snapshot.data?.docs.toList() ?? [];

                        if (selectedStatus == 'acknowledged') {
                          final now = TimeUtils.nowQatar();
                          final startOfToday = TimeUtils.restaurantDateTime(
                            now.year,
                            now.month,
                            now.day,
                          );
                          docs = docs.where((doc) {
                            final data = doc.data();
                            final acknowledgedAt =
                                (data['acknowledgedAt'] as Timestamp?)?.toDate();
                            final createdAt =
                                (data['createdAt'] as Timestamp?)?.toDate() ??
                                    DateTime.fromMillisecondsSinceEpoch(
                                      data['createdAtMs'] is num
                                          ? (data['createdAtMs'] as num).toInt()
                                          : 0,
                                    );
                            final eventTime = TimeUtils.getRestaurantTime(
                              acknowledgedAt ?? createdAt,
                            );
                            return !eventTime.isBefore(startOfToday);
                          }).toList();
                        }

                        docs.sort((a, b) {
                          final ta = a.data()['createdAt'] as Timestamp?;
                          final tb = b.data()['createdAt'] as Timestamp?;
                          if (ta == null && tb == null) return 0;
                          if (ta == null) return 1;
                          if (tb == null) return -1;
                          return tb.compareTo(ta);
                        });

                        if (docs.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                selectedStatus == 'acknowledged'
                                    ? 'No acknowledged requests for today'
                                    : 'No ${statusOptions[selectedStatus]!.toLowerCase()} requests',
                              ),
                            ),
                          );
                        }

                        return ListView.separated(
                          shrinkWrap: true,
                          itemCount: docs.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 12),
                          itemBuilder: (itemContext, i) {
                            final docId = docs[i].id;
                            final data = docs[i].data();
                            return _buildServiceRequestCard(
                              context,
                              requestId: docId,
                              data: data,
                              status: selectedStatus,
                              busyAction: busyActionsByRequestId[docId],
                              onBusyChanged: (action) {
                                if (!context.mounted) return;
                                setDialogState(() {
                                  if (action == null) {
                                    busyActionsByRequestId.remove(docId);
                                  } else {
                                    busyActionsByRequestId[docId] = action;
                                  }
                                });
                              },
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
            );
          },
        );
      },
    );
  }

  Widget _buildServiceRequestCard(
    BuildContext dialogContext, {
    required String requestId,
    required Map<String, dynamic> data,
    required String status,
    required String? busyAction,
    required void Function(String? action) onBusyChanged,
  }) {
    final type = (data['type'] ?? 'call_waiter').toString();
    final tableId = (data['tableId'] ?? '').toString();
    final tableName = (data['tableName'] ?? tableId).toString();
    final sessionId = (data['sessionId'] ?? '').toString();
    final message = (data['message'] ?? '').toString().trim();
    final createdAt = (data['createdAt'] as Timestamp?)?.toDate() ??
        DateTime.fromMillisecondsSinceEpoch(
          data['createdAtMs'] is num ? (data['createdAtMs'] as num).toInt() : 0,
        );
    final acknowledgedAt = (data['acknowledgedAt'] as Timestamp?)?.toDate();
    final resolvedAt = (data['resolvedAt'] as Timestamp?)?.toDate();
    final color = _serviceRequestColor(type);
    final rawStatus = (data['status'] ?? status).toString().toLowerCase();
    final isResolved =
        rawStatus == 'resolved' || status == 'resolved' || resolvedAt != null;
    final displayStatus = isResolved ? 'resolved' : rawStatus;

    return Builder(
      builder: (cardContext) {
        // Read userScope from a live mounted cardContext so it survives parent rebuilds.
        final userScope = cardContext.read<UserScopeService>();
        Future<void> runAction(
          String action,
          Future<void> Function() task,
        ) async {
          if (busyAction != null) return;
          onBusyChanged(action);
          try {
            await task();
          } catch (e) {
            if (!cardContext.mounted) return;
            debugPrint('Service request action failed for $requestId: $e');
            final message = e is QrRequestAlreadyHandledException
                ? 'Already handled by ${e.handledBy}.'
                : 'Could not update this request. Please refresh and try again.';
            showAppErrorDialog(cardContext, Exception(message));
          } finally {
            onBusyChanged(null);
          }
        }

        Widget actionIcon(String action, IconData icon, {Color? spinnerColor}) {
          if (busyAction == action) {
            return SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                valueColor: AlwaysStoppedAnimation<Color>(
                  spinnerColor ?? Theme.of(cardContext).colorScheme.primary,
                ),
              ),
            );
          }
          return Icon(icon, size: 18);
        }

        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: 0.22)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child:
                        Icon(_serviceRequestIcon(type), color: color, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$tableName - ${_serviceRequestLabel(type)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          [
                            'Created ${_relativeAge(createdAt)}',
                            if (sessionId.isNotEmpty) 'Session $sessionId',
                          ].join('  |  '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(color: Colors.grey[600], fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  _buildRequestStatusPill(displayStatus),
                ],
              ),
              if (message.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(message, style: const TextStyle(fontSize: 13)),
              ],
              if (acknowledgedAt != null || resolvedAt != null) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    if (acknowledgedAt != null)
                      Text(
                        'Acknowledged ${_relativeAge(acknowledgedAt)} by ${data['acknowledgedBy'] ?? 'staff'}',
                        style: TextStyle(color: Colors.grey[600], fontSize: 12),
                      ),
                    if (resolvedAt != null)
                      Text(
                        'Resolved ${_relativeAge(resolvedAt)} by ${data['resolvedBy'] ?? 'staff'}',
                        style: TextStyle(color: Colors.grey[600], fontSize: 12),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              if (isResolved)
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: Colors.green.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.history_rounded,
                          size: 18, color: Colors.green),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Resolved request kept for history. No further action is available.',
                          style: TextStyle(
                            color: Colors.green.shade700,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    if (displayStatus == 'pending')
                      OutlinedButton.icon(
                        onPressed: busyAction == null
                            ? () => runAction('acknowledge', () async {
                                  await _readActionableServiceRequest(
                                      requestId);
                                  await QrTokenService()
                                      .acknowledgeServiceRequest(
                                    requestId: requestId,
                                    staffEmail: userScope.userEmail,
                                  );
                                })
                            : null,
                        icon:
                            actionIcon('acknowledge', Icons.visibility_rounded),
                        label: const Text('Acknowledge'),
                      ),
                    ElevatedButton.icon(
                      onPressed: tableId.isEmpty || busyAction != null
                          ? null
                          : () => runAction('open', () async {
                                final latest =
                                    await _readActionableServiceRequest(
                                  requestId,
                                  allowAcknowledged: true,
                                );
                                if ((latest['status'] ?? '').toString() ==
                                    'pending') {
                                  await QrTokenService()
                                      .acknowledgeServiceRequest(
                                    requestId: requestId,
                                    staffEmail: userScope.userEmail,
                                  );
                                }
                                // Use cardContext (still mounted at this point)
                                // to trigger the table open flow.
                                if (!cardContext.mounted) return;
                                await _openRequestTable(
                                  cardContext,
                                  requestId: requestId,
                                  data: latest,
                                );
                              }),
                      icon: actionIcon(
                        'open',
                        type == 'request_bill'
                            ? Icons.payments_rounded
                            : Icons.table_bar_rounded,
                        spinnerColor: Colors.white,
                      ),
                      label: Text(
                          type == 'request_bill' ? 'Open Bill' : 'Open Table'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: color,
                        foregroundColor: Colors.white,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: busyAction == null
                          ? () => runAction('resolve', () async {
                                await _readActionableServiceRequest(
                                  requestId,
                                  allowAcknowledged: true,
                                );
                                await QrTokenService().resolveServiceRequest(
                                  requestId: requestId,
                                  staffEmail: userScope.userEmail,
                                  resolution: 'resolved_from_floor_plan',
                                );
                              })
                          : null,
                      icon: actionIcon('resolve', Icons.check_rounded),
                      label: const Text('Resolve'),
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRequestStatusPill(String status) {
    final MaterialColor color = status == 'resolved'
        ? Colors.green
        : status == 'acknowledged'
            ? Colors.blue
            : Colors.orange;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: color.shade700,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Future<Map<String, dynamic>> _readActionableServiceRequest(
    String requestId, {
    bool allowAcknowledged = false,
  }) =>
      QrTokenService().readActionableRequest(
        requestId,
        allowAcknowledged: allowAcknowledged,
      );

  List<String> _serviceRequestBranchIds(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    if (raw is Iterable) {
      final ids = raw
          .map((branchId) => branchId.toString().trim())
          .where((branchId) => branchId.isNotEmpty)
          .toList();
      if (ids.isNotEmpty) return ids;
    }
    return _currentBranchId.trim().isEmpty
        ? <String>[]
        : <String>[_currentBranchId.trim()];
  }

  Future<void> _openTableServiceRequest(
    BuildContext callerContext, {
    required String tableId,
    required String tableName,
    required String branchId,
    required List<Map<String, dynamic>> serviceRequests,
  }) async {
    if (serviceRequests.isEmpty || !mounted) return;
    final billReq = serviceRequests.cast<Map<String, dynamic>?>().firstWhere(
          (r) => r?['type'] == 'request_bill',
          orElse: () => null,
        );
    final selectedReq = billReq ?? serviceRequests.first;
    final requestId = (selectedReq['id'] ?? '').toString();
    final isBill = selectedReq['type'] == 'request_bill';
    final branchIds = _serviceRequestBranchIds(selectedReq).isNotEmpty
        ? _serviceRequestBranchIds(selectedReq)
        : [branchId];

    final posService = context.read<PosService>();
    final userScopeService = context.read<UserScopeService>();

    await showDialog<void>(
      context: callerContext,
      useRootNavigator: true,
      barrierDismissible: !isBill,
      builder: (_) => MultiProvider(
        providers: [
          ChangeNotifierProvider<PosService>.value(value: posService),
          ChangeNotifierProvider<UserScopeService>.value(
            value: userScopeService,
          ),
        ],
        child: isBill
            ? QrBillRequestDialog(
                tableId: tableId,
                tableName: tableName,
                branchIds: branchIds,
                sourceRequestId: requestId,
                requestData: selectedReq,
              )
            : TableOrdersDialog(
                tableId: tableId,
                tableName: tableName,
                branchIds: branchIds,
                initialAction: TableOrdersInitialAction.none,
                sourceRequestId: requestId.isNotEmpty ? requestId : null,
                onAddItems: () {
                  posService.clearCart();
                  posService.loadTableContext(
                    tableId,
                    tableName,
                    branchIds: branchIds,
                  );
                  widget.onSwitchToPos();
                },
              ),
      ),
    );
  }

  Future<void> _openRequestTable(
    BuildContext callerContext, {
    required String requestId,
    required Map<String, dynamic> data,
  }) async {
    final tableId = (data['tableId'] ?? '').toString();
    final tableName = (data['tableName'] ?? tableId).toString();
    final branchIds = _serviceRequestBranchIds(data);
    final isBill = (data['type'] ?? '').toString() == 'request_bill';
    if (tableId.isEmpty || branchIds.isEmpty) {
      if (callerContext.mounted) {
        showAppErrorDialog(
          callerContext,
          Exception('This request is missing table or branch details.'),
        );
      }
      return;
    }

    // ── Snapshot providers and caller route while contexts are still alive ──
    if (!mounted) return;
    final Route<dynamic>? serviceRequestsRoute =
        callerContext.mounted ? ModalRoute.of(callerContext) : null;
    final NavigatorState? rootNavigator = callerContext.mounted
        ? Navigator.maybeOf(callerContext, rootNavigator: true)
        : null;
    final PosService posService;
    final UserScopeService userScopeService;
    try {
      posService = context.read<PosService>();
      userScopeService = context.read<UserScopeService>();
    } catch (e) {
      if (callerContext.mounted) {
        showAppErrorDialog(
          callerContext,
          Exception('POS services are not ready. Please try again.'),
        );
      }
      return;
    }

    try {
      if (!callerContext.mounted) return;
      await showDialog<void>(
        context: callerContext,
        useRootNavigator: true,
        barrierDismissible: !isBill,
        builder: (tableContext) {
          // Wrap in MultiProvider so TableOrdersDialog / QrBillRequestDialog can
          // always resolve PosService and UserScopeService even when shown at
          // the root navigator level (above the normal Provider scope).
          return MultiProvider(
            providers: [
              ChangeNotifierProvider<PosService>.value(value: posService),
              ChangeNotifierProvider<UserScopeService>.value(value: userScopeService),
            ],
            child: isBill
                ? QrBillRequestDialog(
                    tableId: tableId,
                    tableName: tableName,
                    branchIds: branchIds,
                    sourceRequestId: requestId,
                    requestData: data,
                  )
                : TableOrdersDialog(
                    tableId: tableId,
                    tableName: tableName,
                    branchIds: branchIds,
                    initialAction: TableOrdersInitialAction.none,
                    sourceRequestId: requestId,
                    onAddItems: () {
                      posService.clearCart();
                      posService.loadTableContext(
                          tableId, tableName, branchIds: branchIds);
                      widget.onSwitchToPos();
                    },
                  ),
          );
        },
      );
    } finally {
      // Only close the exact Service Requests route if it is still active.
      if (serviceRequestsRoute != null &&
          serviceRequestsRoute.isActive &&
          rootNavigator != null &&
          rootNavigator.mounted) {
        if (serviceRequestsRoute.isCurrent) {
          rootNavigator.pop();
        } else {
          rootNavigator.removeRoute(serviceRequestsRoute);
        }
      }
    }
  }

  IconData _serviceRequestIcon(String type) {
    switch (type) {
      case 'request_bill':
        return Icons.receipt_long_rounded;
      case 'report_issue':
        return Icons.report_problem_rounded;
      case 'call_waiter':
      default:
        return Icons.person_search_rounded;
    }
  }

  String _serviceRequestLabel(String type) {
    switch (type) {
      case 'request_bill':
        return 'Request Bill';
      case 'report_issue':
        return 'Issue Reported';
      case 'call_waiter':
      default:
        return 'Call Waiter';
    }
  }

  Color _serviceRequestColor(String type) {
    switch (type) {
      case 'request_bill':
        return Colors.green;
      case 'report_issue':
        return Colors.red;
      case 'call_waiter':
      default:
        return Colors.orange;
    }
  }

  String _relativeAge(DateTime dateTime) {
    if (dateTime.millisecondsSinceEpoch <= 0) return 'just now';
    final diff = TimeUtils.nowQatar().difference(dateTime);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  Future<void> _showForceClearDialog(BuildContext context, String tableId,
      String tableName, String branchId) async {
    try {
      final userScope = context.read<UserScopeService>();
      final pos = context.read<PosService>();
      final result = await executeForceClearWithPrompts(
        context,
        posService: pos,
        userScope: userScope,
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
      );
      if (result == null) return;

      if (context.mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception(PosService.displayTableActionError(e)),
        );
      }
    }
  }

  Future<void> _showTableOptions(
    BuildContext context,
    String tableId,
    String tableName,
    String branchId,
    Map<String, dynamic> tableData, {
    required bool showQrOrdering,
    required bool canManageQr,
  }) async {
    final bool isQrActive = (tableData['qrSessionActive'] == true) &&
        (tableData['qrSessionId']?.toString().trim().isNotEmpty ?? false);
    final sessionId = (tableData['qrSessionId'] ?? '').toString().trim();

    if (!isQrActive || !showQrOrdering || !canManageQr) {
      await _showForceClearDialog(context, tableId, tableName, branchId);
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Row(
                    children: [
                      Text(
                        'Table $tableName Actions',
                        style: GoogleFonts.outfit(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.link_off, color: Colors.red),
                  title: const Text('Force Close QR Session'),
                  subtitle: const Text('Disconnects customer devices & resets table'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _forceCloseQrSession(context, tableId, tableName, branchId, sessionId);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.qr_code_2, color: Colors.blue),
                  title: const Text('Manage QR Code'),
                  subtitle: const Text('View, print, or rotate table QR code'),
                  onTap: () {
                    Navigator.pop(ctx);
                    GenerateQrDialog.show(
                      context,
                      branchId: branchId,
                      tableId: tableId,
                      tableName: tableName,
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.cleaning_services, color: Colors.orange),
                  title: const Text('Force Clear Table'),
                  subtitle: const Text('Full manager PIN reset for stuck tables'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _showForceClearDialog(context, tableId, tableName, branchId);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _forceCloseQrSession(
    BuildContext context,
    String tableId,
    String tableName,
    String branchId,
    String sessionId,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.link_off, color: Colors.red),
            const SizedBox(width: 8),
            Text('Force Close QR Session — $tableName'),
          ],
        ),
        content: const Text(
          'This will disconnect all customer devices linked to this table and reset the table to ready for cleaning.\n\n'
          'Use this if a customer left without closing their session, or if the QR table state is stuck.\n\n'
          'Any existing orders will remain in the POS.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Force Close Session'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    try {
      if (sessionId.isNotEmpty) {
        await QrTokenService().closeSession(
          sessionId,
          reason: 'force_closed_by_staff',
        );
      } else {
        // Guard empty-session fallback against active orders & pending requests
        final orderSnap = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: branchId)
            .where('tableId', isEqualTo: tableId)
            .limit(50)
            .get();
        final hasActiveOrder = orderSnap.docs.any((doc) {
          final d = doc.data();
          return PosService.isActiveTableOccupyingOrderData(
            d,
            tableId: tableId,
            tableName: tableName,
          );
        });
        if (hasActiveOrder) {
          throw StateError(
            'Cannot reset this table while active orders remain. Settle or use Force Clear with manager PIN.',
          );
        }

        final reqSnap = await FirebaseFirestore.instance
            .collection('qr_service_requests')
            .where('branchIds', arrayContains: branchId)
            .where('tableId', isEqualTo: tableId)
            .limit(20)
            .get();
        const openStatuses = {
          'pending',
          'acknowledged',
          'open',
          'in_progress',
        };
        final hasOpenReq = reqSnap.docs.any((doc) => openStatuses
            .contains((doc.data()['status'] ?? '').toString().toLowerCase()));
        if (hasOpenReq) {
          throw StateError(
            'Cannot reset this table while open QR service requests remain.',
          );
        }

        final branchRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionBranch)
            .doc(branchId);
        final branchSnap = await branchRef.get();
        final branchData = _asStringMap(branchSnap.data());
        String tablesRoot = 'Tables';
        for (final root in const ['Tables', 'tables', 'DineInTables']) {
          final raw = branchData[root];
          if (raw is Map && raw.containsKey(tableId)) {
            tablesRoot = root;
            break;
          }
        }
        final updatePayload = <String, Object?>{
          '$tablesRoot.$tableId.qrSessionActive': false,
          '$tablesRoot.$tableId.qrSessionId': FieldValue.delete(),
          '$tablesRoot.$tableId.status': 'dirty',
          '$tablesRoot.$tableId.dirtyAt': FieldValue.serverTimestamp(),
        };
        final secondaryRoot = tablesRoot == 'Tables'
            ? (branchData['tables'] is Map ? 'tables' : null)
            : (tablesRoot == 'tables' && branchData['Tables'] is Map
                ? 'Tables'
                : null);
        if (secondaryRoot != null) {
          updatePayload['$secondaryRoot.$tableId.qrSessionActive'] = false;
          updatePayload['$secondaryRoot.$tableId.qrSessionId'] =
              FieldValue.delete();
          updatePayload['$secondaryRoot.$tableId.status'] = 'dirty';
          updatePayload['$secondaryRoot.$tableId.dirtyAt'] =
              FieldValue.serverTimestamp();
        }
        await branchRef.update(updatePayload);
      }
      if (context.mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(context, e);
      }
    }
  }
}

class _FullScreenFloorPlanTable extends StatelessWidget {
  final String tableId;
  final Map<String, dynamic> tableData;
  final Set<String> occupiedTableIds;
  final Set<String> occupiedTableNames;
  final bool showQrOrdering;
  final bool canManageQr;
  final List<Map<String, dynamic>> serviceRequests;
  final List<TableReservation> reservations;
  final bool orderStreamHealthy;
  final bool isEditMode;
  final String branchId;
  final ReservationService? reservationService;
  final void Function(TableReservation hold)? onSeatReservation;
  final void Function(
    String tableId,
    String tableName,
    List<Map<String, dynamic>> requests,
  )? onServiceRequestTap;
  final void Function(String tableId, String tableName) onSelect;
  final void Function(String tableId, String tableName) onOccupiedTap;
  final void Function(String tableId, String tableName)? onLongPress;

  const _FullScreenFloorPlanTable({
    super.key,
    required this.tableId,
    required this.tableData,
    required this.occupiedTableIds,
    this.occupiedTableNames = const <String>{},
    this.showQrOrdering = true,
    this.canManageQr = true,
    required this.serviceRequests,
    required this.reservations,
    required this.orderStreamHealthy,
    required this.isEditMode,
    required this.branchId,
    this.reservationService,
    this.onSeatReservation,
    this.onServiceRequestTap,
    required this.onSelect,
    required this.onOccupiedTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveReservationService =
        reservationService ?? ReservationService();
    final tableName = tableData['name']?.toString() ?? tableId;
    final seatsRaw = tableData['seats'];
    final int? seats =
        seatsRaw != null ? int.tryParse(seatsRaw.toString()) : null;
    final shape = (tableData['shape'] ?? 'rectangle').toString().toLowerCase();

    final pos = context.watch<PosService>();
    final rawFirestoreStatus =
        (tableData['status'] ?? 'available').toString().trim().toLowerCase();
    final optimisticStatus =
        pos.getOptimisticTableStatus(tableId)?.trim().toLowerCase();
    final String tableStatus;
    if (optimisticStatus != null && optimisticStatus.isNotEmpty) {
      if (rawFirestoreStatus == optimisticStatus ||
          ((rawFirestoreStatus == 'dirty' || rawFirestoreStatus == 'available') &&
              optimisticStatus == 'occupied')) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          pos.clearOptimisticTableStatus(tableId);
        });
        tableStatus = rawFirestoreStatus;
      } else {
        tableStatus = optimisticStatus;
      }
    } else {
      tableStatus = rawFirestoreStatus;
    }

    final normalizedName = tableName.trim().toLowerCase();
    final tableNumber =
        (tableData['tableNumber'] ?? '').toString().trim().toLowerCase();
    final bool isOccupiedByOrder = occupiedTableIds.contains(tableId) ||
        (normalizedName.isNotEmpty &&
            occupiedTableNames.contains(normalizedName)) ||
        (tableNumber.isNotEmpty && occupiedTableNames.contains(tableNumber));
    final nowQatar = TimeUtils.nowQatar();
    final activeReservations = reservations
        .where((reservation) =>
            reservation.isUpcoming &&
            reservation.dateTime.year == nowQatar.year &&
            reservation.dateTime.month == nowQatar.month &&
            reservation.dateTime.day == nowQatar.day)
        .toList()
      ..sort((a, b) => a.dateTime.compareTo(b.dateTime));
    final bool isReservationHold = activeReservations.any(
      (reservation) =>
          effectiveReservationService.shouldHoldTable(
            reservation.dateTime,
            durationMinutes: reservation.durationMinutes,
          ),
    );
    final bool isDirtyRaw = tableStatus == 'dirty';
    final bool isQrActive = (tableData['qrSessionActive'] == true) &&
        (tableData['qrSessionId']?.toString().trim().isNotEmpty ?? false);
    final bool isReservationOccupied =
        tableData['occupiedSource']?.toString() == 'reservation';
    final holdExpiresRaw = tableData['seatingHoldExpiresAt'];
    DateTime? holdExpiresAt;
    if (holdExpiresRaw is Timestamp) {
      holdExpiresAt = holdExpiresRaw.toDate();
    } else if (holdExpiresRaw is num) {
      holdExpiresAt = DateTime.fromMillisecondsSinceEpoch(
        holdExpiresRaw.toInt(),
      );
    }
    final bool isActiveSeatingHold =
        tableData['occupiedSource']?.toString() == 'seating_hold' &&
            (holdExpiresAt == null || holdExpiresAt.isAfter(DateTime.now()));

    final occupiedSource = tableData['occupiedSource']?.toString();
    final occupiedResId = tableData['occupiedReservationId']?.toString();
    final bool isReservationSeated = tableStatus == 'occupied' &&
        (occupiedSource == 'reservation' ||
            occupiedSource == 'reservation_seated' ||
            (occupiedResId != null && occupiedResId.isNotEmpty));

    final dynamic occupiedAtRaw = tableData['occupiedAt'] ??
        tableData['lastTableReconciledAt'] ??
        tableData['seatedAt'];
    DateTime? occupiedAt;
    if (occupiedAtRaw is Timestamp) {
      occupiedAt = occupiedAtRaw.toDate();
    } else if (occupiedAtRaw is num) {
      occupiedAt = DateTime.fromMillisecondsSinceEpoch(occupiedAtRaw.toInt());
    } else if (occupiedAtRaw is String) {
      occupiedAt = DateTime.tryParse(occupiedAtRaw);
    }
    final bool isRecentlyOccupied = occupiedAt != null &&
        DateTime.now().difference(occupiedAt).inHours < 4;

    final currentOrderId = tableData['currentOrderId']?.toString().trim() ?? '';
    final rawActiveOrderIds = tableData['activeOrderIds'];
    final bool hasActiveOrderRef = currentOrderId.isNotEmpty ||
        (rawActiveOrderIds is List && rawActiveOrderIds.isNotEmpty);

    final bool isStaleOccupied = orderStreamHealthy &&
        tableStatus == 'occupied' &&
        !isOccupiedByOrder &&
        !isQrActive &&
        serviceRequests.isEmpty &&
        !isReservationOccupied &&
        !isReservationSeated &&
        !isRecentlyOccupied &&
        !isActiveSeatingHold &&
        !hasActiveOrderRef &&
        occupiedSource != 'walkin' &&
        occupiedSource != 'pos' &&
        occupiedSource != 'pos_order';
    // Precedence: live orders / active hold (occupied) > dirty > reserved > available.
    final bool isOccupied = isOccupiedByOrder ||
        isActiveSeatingHold ||
        ((isReservationOccupied || (isReservationSeated && !isStaleOccupied)) &&
            !isDirtyRaw);
    final bool isDirty = !isOccupied && isDirtyRaw;
    final bool isReserved = !isOccupied &&
        !isDirty &&
        (tableStatus == 'reserved' || isReservationHold);
    final bool isAvailable = !isOccupied &&
        !isReserved &&
        !isDirty &&
        !isStaleOccupied &&
        tableStatus != 'occupied';

    // Color coding
    Color borderColor;
    Color bgColor;
    Color textColor;

    final hasBillRequest =
        serviceRequests.any((r) => r['type'] == 'request_bill');
    final hasIssueRequest =
        serviceRequests.any((r) => r['type'] == 'report_issue');
    final hasWaiterRequest = serviceRequests
        .any((r) => r['type'] != 'request_bill' && r['type'] != 'report_issue');

    if (isEditMode) {
      borderColor = Colors.blue;
      bgColor = Colors.blue.withValues(alpha: 0.08);
      textColor = Colors.blue[800]!;
    } else if (hasBillRequest) {
      borderColor = Colors.purple;
      bgColor = Colors.purple.withValues(alpha: 0.15);
      textColor = Colors.purple[800]!;
    } else if (hasIssueRequest) {
      borderColor = Colors.red;
      bgColor = Colors.red.withValues(alpha: 0.14);
      textColor = Colors.red[800]!;
    } else if (hasWaiterRequest) {
      borderColor = Colors.deepOrange;
      bgColor = Colors.deepOrange.withValues(alpha: 0.15);
      textColor = Colors.deepOrange[800]!;
    } else if (isDirty) {
      borderColor = Colors.brown;
      bgColor = Colors.brown.withValues(alpha: 0.08);
      textColor = Colors.brown[800]!;
    } else if (isQrActive && isAvailable) {
      borderColor = Colors.cyan;
      bgColor = Colors.cyan.withValues(alpha: 0.08);
      textColor = Colors.cyan[800]!;
    } else if (isOccupied || (tableStatus == 'occupied' && !isStaleOccupied)) {
      borderColor = Colors.red;
      bgColor = Colors.red.withValues(alpha: 0.08);
      textColor = Colors.red[800]!;
    } else if (isStaleOccupied) {
      borderColor = Colors.amber;
      bgColor = Colors.amber.withValues(alpha: 0.12);
      textColor = Colors.amber[900]!;
    } else if (isReserved) {
      borderColor = Colors.orange;
      bgColor = Colors.orange.withValues(alpha: 0.08);
      textColor = Colors.orange[800]!;
    } else {
      borderColor = Colors.green;
      bgColor = Colors.green.withValues(alpha: 0.08);
      textColor = Colors.green[800]!;
    }

    final isRound = shape == 'circle' || shape == 'round';
    final isSofa = shape == 'corner_sofa' || shape == 'sofa';
    final isStool = shape == 'bar_stool' || shape == 'stool';

    IconData tableIcon;
    if (isSofa) {
      tableIcon = Icons.weekend_rounded;
    } else if (shape == 'booth' || shape == 'sofa') {
      tableIcon = Icons.event_seat_outlined;
    } else if (isStool) {
      tableIcon = Icons.chair_alt_rounded;
    } else if (isRound) {
      tableIcon = Icons.circle_outlined;
    } else if (shape == 'square') {
      tableIcon = Icons.crop_square_rounded;
    } else if (shape == 'oval') {
      tableIcon = Icons.vignette_outlined;
    } else {
      tableIcon = Icons.table_bar_rounded;
    }

    return Tooltip(
      message: isEditMode
          ? 'Tap to edit'
          : hasBillRequest
              ? 'Bill Requested - tap to view'
              : hasIssueRequest
                  ? 'Issue Reported - tap to view'
                  : hasWaiterRequest
                      ? 'Waiter Called - tap to view'
                      : isDirty
                          ? 'Needs Cleaning - tap Mark Clean when ready'
                          : isAvailable
                              ? 'Tap to select'
                              : isReserved
                                  ? 'Reserved'
                                  : isActiveSeatingHold
                                      ? 'Table is being seated'
                                      : isStaleOccupied
                                          ? 'Stuck occupied - tap to force clear'
                                          : isReservationOccupied
                                              ? 'Reservation seated - tap to open'
                                              : 'Occupied',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            if (isEditMode) {
              onSelect(tableId, tableName);
            } else if (hasBillRequest || hasIssueRequest || hasWaiterRequest) {
              if (onServiceRequestTap != null) {
                onServiceRequestTap!(tableId, tableName, serviceRequests);
              } else {
                onOccupiedTap(tableId, tableName);
              }
            } else if (isDirty) {
              final clean = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20)),
                  title: Row(
                    children: [
                      Icon(Icons.cleaning_services_rounded,
                          color: Colors.brown[800]),
                      const SizedBox(width: 8),
                      Text('Table Needs Cleaning',
                          style:
                              GoogleFonts.outfit(fontWeight: FontWeight.bold)),
                    ],
                  ),
                  content: Text(
                      'Table $tableName needs cleaning.\n\nMark it as clean and make it available?',
                      style: GoogleFonts.inter()),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child:
                          Text('No', style: TextStyle(color: Colors.grey[600])),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.brown,
                          foregroundColor: Colors.white),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Yes, Mark Clean'),
                    ),
                  ],
                ),
              );
              if (clean == true && context.mounted) {
                final pos = context.read<PosService>();
                try {
                  await pos.markTableClean(
                    branchIds: [branchId],
                    tableId: tableId,
                  );
                } catch (e) {
                  if (context.mounted) {
                    showAppErrorDialog(
                      context,
                      Exception(PosService.displayTableActionError(e)),
                    );
                  }
                }
              }
            } else if (isAvailable) {
              if (isQrActive) {
                final proceed = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                    title: Row(
                      children: [
                        Icon(Icons.qr_code_2_rounded, color: Colors.cyan[700]),
                        const SizedBox(width: 8),
                        const Expanded(child: Text('Active QR Session')),
                      ],
                    ),
                    content: Text(
                      'Table $tableName currently has an active customer QR session.\n\nSeat walk-in guests on this table anyway?',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.cyan[700],
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Seat Walk-In'),
                      ),
                    ],
                  ),
                );
                if (proceed != true || !context.mounted) return;
              }
              onSelect(tableId, tableName);
            } else if (isReserved) {
              final hold = await effectiveReservationService.getCurrentTableHold(
                branchId: branchId,
                tableId: tableId,
              );
              if (!context.mounted) return;
              if (hold == null && !isOccupiedByOrder && tableStatus != 'reserved') {
                onSelect(tableId, tableName);
                return;
              }

              final action = await showReservedTableActionDialog(
                context: context,
                tableName: tableName,
                hold: hold,
              );
              if (action == null || !context.mounted) return;

              if (action == ReservedTableAction.seatReservation) {
                if (hold != null) {
                  onSeatReservation?.call(hold);
                }
              } else if (action == ReservedTableAction.seatWalkInCancelReservation) {
                if (hold != null) {
                  final userScope = context.read<UserScopeService>();
                  try {
                    await effectiveReservationService.cancelReservation(
                      branchId: branchId,
                      reservationId: hold.id,
                      tableId: tableId,
                      handledBy: userScope.userIdentifier.isNotEmpty
                          ? userScope.userIdentifier
                          : 'Staff',
                    );
                  } catch (e) {
                    if (context.mounted) {
                      showAppErrorDialog(
                        context,
                        Exception(
                            ReservationService.displayReservationError(e)),
                      );
                    }
                    return;
                  }
                }
                if (!context.mounted) return;
                final pos = context.read<PosService>();
                pos.setCustomer('Walk-in Customer', phone: '');
                pos.setSelectedReservationId(null);
                onSelect(tableId, tableName);
              } else if (action == ReservedTableAction.seatWalkInKeepReservation) {
                final pos = context.read<PosService>();
                pos.setCustomer('Walk-in Customer', phone: '');
                pos.setSelectedReservationId(null);
                onSelect(tableId, tableName);
              }
            } else if (isReservationOccupied && !isOccupiedByOrder) {
              onOccupiedTap(tableId, tableName);
            } else if (isOccupiedByOrder) {
              onOccupiedTap(tableId, tableName);
            } else if (tableStatus == 'occupied' && !isStaleOccupied) {
              // Table is marked occupied and not stale. Treat as occupied — load
              // context, recover existing guest count. Never show the guest count
              // dialog for a table that already has guests / an active session.
              onOccupiedTap(tableId, tableName);
            } else if (isStaleOccupied) {
              final proceed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  title: Row(
                    children: [
                      Icon(Icons.info_outline, color: Colors.blue[800]),
                      const SizedBox(width: 8),
                      const Text('Release Stuck Table'),
                    ],
                  ),
                  content: Text(
                      'Table $tableName is marked occupied but has no active orders.\n\nRelease this table and make it available?'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel'),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Release Table'),
                    ),
                  ],
                ),
              );
              if (proceed == true && context.mounted) {
                final pos = context.read<PosService>();
                try {
                  await pos.freeTable(
                    branchIds: [branchId],
                    tableId: tableId,
                  );
                  if (context.mounted) {
                    /* snackbar suppressed in POS */
                  }
                } catch (e) {
                  if (context.mounted) {
                    showAppErrorDialog(
                      context,
                      Exception(PosService.displayTableActionError(e)),
                    );
                  }
                }
              }
            }
          },
          onLongPress: onLongPress != null
              ? () => onLongPress!(tableId, tableName)
              : null,
          borderRadius: BorderRadius.circular(isRound ? 200 : 20),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(isRound ? 200 : 20),
              border: Border.all(
                  color: borderColor.withValues(alpha: 0.5), width: 2.5),
              boxShadow: (isAvailable || isEditMode)
                  ? [
                      BoxShadow(
                        color: borderColor.withValues(alpha: 0.15),
                        blurRadius: 15,
                        spreadRadius: 2,
                        offset: const Offset(0, 6),
                      )
                    ]
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.05),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      )
                    ],
            ),
            child: Stack(
              children: [
                if ((serviceRequests.isNotEmpty ||
                        activeReservations.isNotEmpty) &&
                    !isEditMode)
                  Positioned(
                    top: 8,
                    left: 8,
                    right: 44,
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        ..._buildReservationBadges(activeReservations),
                        ..._buildRequestBadges(),
                      ],
                    ),
                  ),
                if (isEditMode)
                  Positioned(
                    top: 10,
                    right: 10,
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: Colors.blue.withValues(alpha: 0.2),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Colors.blue.withValues(alpha: 0.3)),
                      ),
                      child: const Icon(Icons.settings_outlined,
                          size: 14, color: Colors.blue),
                    ),
                  )
                else if (isDirty)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: Colors.transparent,
                      child: Tooltip(
                        message: 'Mark Table Clean',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: () async {
                            final pos = context.read<PosService>();
                            try {
                              await pos.markTableClean(
                                branchIds: [branchId],
                                tableId: tableId,
                              );
                            } catch (e) {
                              if (context.mounted) {
                                showAppErrorDialog(
                                  context,
                                  Exception(
                                      PosService.displayTableActionError(e)),
                                );
                              }
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.brown.withValues(alpha: 0.15),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.brown.withValues(alpha: 0.4),
                                width: 1.5,
                              ),
                            ),
                            child: const Icon(
                              Icons.cleaning_services_rounded,
                              size: 18,
                              color: Colors.brown,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                else if (isOccupied || isStaleOccupied)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: Colors.transparent,
                      child: Container(
                        decoration: BoxDecoration(
                          color: textColor.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          icon: Icon(
                              isStaleOccupied
                                  ? Icons.cleaning_services_rounded
                                  : Icons.receipt_long_rounded,
                              size: 18),
                          color: textColor,
                          tooltip: isStaleOccupied
                              ? 'Force clear stuck table'
                              : 'Print Invoice',
                          onPressed: () async {
                            if (isStaleOccupied && onLongPress != null) {
                              onLongPress!(tableId, tableName);
                              return;
                            }
                            final safeBranchId = branchId.trim();
                            if (safeBranchId.isEmpty) {
                              showAppErrorDialog(
                                context,
                                Exception(
                                    'Cannot print this table because the branch is missing.'),
                                title: 'Notice',
                              );
                              return;
                            }
                            try {
                              final statusChunks = PosOrderQueryService.chunks(
                                PosOrderQueryService.activeOperationalStatuses,
                                10,
                              );
                              final docsById = <String,
                                  QueryDocumentSnapshot<
                                      Map<String, dynamic>>>{};
                              try {
                                final snapshots = await Future.wait(
                                  statusChunks.map(
                                    (chunk) => FirebaseFirestore.instance
                                        .collection(
                                            AppConstants.collectionOrders)
                                        .where('branchIds',
                                            arrayContains: safeBranchId)
                                        .where('tableId', isEqualTo: tableId)
                                        .where('status', whereIn: chunk)
                                        .get(),
                                  ),
                                );
                                for (final snap in snapshots) {
                                  for (final doc in snap.docs) {
                                    docsById[doc.id] = doc;
                                  }
                                }
                              } catch (_) {
                                final fallbackSnapshot = await FirebaseFirestore
                                    .instance
                                    .collection(AppConstants.collectionOrders)
                                    .where('branchIds',
                                        arrayContains: safeBranchId)
                                    .where('tableId', isEqualTo: tableId)
                                    .limit(100)
                                    .get();
                                for (final doc in fallbackSnapshot.docs) {
                                  docsById[doc.id] = doc;
                                }
                              }

                              final activeDocs = docsById.values
                                  .where((doc) => PosService
                                          .isActiveTableOccupyingOrderData(
                                        doc.data(),
                                        tableId: tableId,
                                        tableName: tableName,
                                      ))
                                  .toList(growable: false);

                              if (activeDocs.isNotEmpty && context.mounted) {
                                for (final doc in activeDocs) {
                                  await PrintingService.printReceipt(
                                      context, doc);
                                }
                              } else if (context.mounted) {
                                /* snackbar suppressed in POS */
                              }
                            } catch (e) {
                              if (context.mounted) {
                                showAppErrorDialog(
                                  context,
                                  Exception('Error printing: $e'),
                                );
                              }
                            }
                          },
                        ),
                      ),
                    ),
                  ),
                Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: borderColor.withValues(alpha: 0.1),
                              shape: isRound ? BoxShape.circle : BoxShape.rectangle,
                              borderRadius:
                                  isRound ? null : BorderRadius.circular(15),
                            ),
                            child: Icon(
                              tableIcon,
                              color: borderColor,
                              size: 32,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            tableName,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.outfit(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: textColor,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (seats != null) ...[
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.people_outline_rounded,
                                    size: 14,
                                    color: textColor.withValues(alpha: 0.7)),
                                const SizedBox(width: 4),
                                Text(
                                  '$seats Seats',
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: textColor.withValues(alpha: 0.7),
                                  ),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: borderColor.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: borderColor.withValues(alpha: 0.2)),
                            ),
                            child: Text(
                              isEditMode
                                  ? 'Tap to Edit'
                                  : hasBillRequest
                                      ? 'BILL REQUESTED'
                                      : hasIssueRequest
                                          ? 'ISSUE REPORTED'
                                          : hasWaiterRequest
                                              ? 'WAITER CALLED'
                                              : isDirty
                                                  ? 'NEEDS CLEANING'
                                                  : isAvailable
                                                      ? 'AVAILABLE'
                                                      : isReserved
                                                          ? 'RESERVED'
                                                          : isStaleOccupied
                                                              ? 'STUCK'
                                                              : 'ACTIVE ORDER',
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: textColor,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // QR Active badge (bottom-left)
                if (showQrOrdering && isQrActive && !isEditMode)
                  Positioned(
                    bottom: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.cyan,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.phone_android,
                              size: 12, color: Colors.white),
                          SizedBox(width: 3),
                          Text('QR',
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                // QR Generate/View button (bottom-right)
                if (showQrOrdering && canManageQr && !isEditMode)
                  Positioned(
                    bottom: 8,
                    right: 8,
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => GenerateQrDialog.show(
                          context,
                          branchId: branchId,
                          tableId: tableId,
                          tableName: tableName,
                        ),
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: (isQrActive ? Colors.cyan : Colors.grey)
                                .withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: (isQrActive ? Colors.cyan : Colors.grey)
                                    .withValues(alpha: 0.3)),
                          ),
                          child: Icon(
                            Icons.qr_code_2,
                            size: 16,
                            color: isQrActive ? Colors.cyan : Colors.grey,
                          ),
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

  List<Widget> _buildReservationBadges(List<TableReservation> reservations) {
    final effectiveReservationService =
        reservationService ?? ReservationService();
    return reservations.map((reservation) {
      final held = effectiveReservationService.shouldHoldTable(
        reservation.dateTime,
        durationMinutes: reservation.durationMinutes,
      );
      final color = held ? Colors.orange.shade700 : Colors.blue.shade600;
      final label =
          held ? 'Hold (${reservation.timeDisplay})' : reservation.timeDisplay;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(999),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.event_available_rounded,
                size: 11, color: Colors.white),
            const SizedBox(width: 3),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 9,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      );
    }).toList();
  }

  List<Widget> _buildRequestBadges() {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final request in serviceRequests) {
      final type = (request['type'] ?? 'call_waiter').toString();
      grouped.putIfAbsent(type, () => []).add(request);
    }
    final types = grouped.keys.toList();
    final visibleTypes = types.take(3).toList();
    final now = TimeUtils.nowQatar();
    final badges = visibleTypes.map((type) {
      final items = grouped[type] ?? const [];
      final isOverdue = items.any((req) {
        final rawCreated = req['createdAt'];
        DateTime? createdAt;
        if (rawCreated is Timestamp) {
          createdAt = rawCreated.toDate();
        } else if (req['createdAtMs'] is num) {
          createdAt = DateTime.fromMillisecondsSinceEpoch(
            (req['createdAtMs'] as num).toInt(),
          );
        }
        if (createdAt == null) return false;
        return now.difference(TimeUtils.getRestaurantTime(createdAt)).inMinutes >
            15;
      });
      final baseColor = _requestColor(type);
      final color = isOverdue ? Colors.red.shade800 : baseColor;
      final label = isOverdue
          ? '${_requestShortLabel(type)} 15m+'
          : _requestShortLabel(type);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(999),
          border: isOverdue
              ? Border.all(color: Colors.white, width: 1.2)
              : null,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_requestIcon(type), size: 11, color: Colors.white),
            const SizedBox(width: 3),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 9,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      );
    }).toList();

    if (types.length > visibleTypes.length) {
      badges.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: Colors.blueGrey,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            '+${types.length - visibleTypes.length}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      );
    }
    return badges;
  }

  IconData _requestIcon(String type) {
    switch (type) {
      case 'request_bill':
        return Icons.receipt_long_rounded;
      case 'report_issue':
        return Icons.report_problem_rounded;
      case 'call_waiter':
      default:
        return Icons.person_search_rounded;
    }
  }

  Color _requestColor(String type) {
    switch (type) {
      case 'request_bill':
        return Colors.purple.shade600;
      case 'report_issue':
        return Colors.red.shade600;
      case 'call_waiter':
      default:
        return Colors.orange.shade700;
    }
  }

  String _requestShortLabel(String type) {
    switch (type) {
      case 'request_bill':
        return 'Bill';
      case 'report_issue':
        return 'Issue';
      case 'call_waiter':
      default:
        return 'Waiter';
    }
  }
}
