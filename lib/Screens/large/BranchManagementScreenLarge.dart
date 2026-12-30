import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../utils/responsive_helper.dart';
import '../management/BranchManagement.dart'; // For BranchDialog
import '../../services/branch/branch_metrics_service.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/large_kpi_card.dart';
import '../analytics/AnalyticsScreen.dart';
import 'analytics_screen_large.dart';
import 'package:provider/provider.dart';
import '../../constants.dart';
import '../../Widgets/SafeDropdown.dart';

Map<String, dynamic> _branchDocData(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return <String, dynamic>{};
}

class BranchManagementScreenLarge extends StatefulWidget {
  const BranchManagementScreenLarge({super.key});

  @override
  State<BranchManagementScreenLarge> createState() =>
      _BranchManagementScreenLargeState();
}

class _BranchManagementScreenLargeState
    extends State<BranchManagementScreenLarge> {
  String _searchQuery = '';
  String _statusFilter = 'All';
  String _cityFilter = 'All';
  String _sortBy = 'name';
  bool _isGridView = true; // Toggle for Grid vs List View
  final BranchMetricsService _metricsService = BranchMetricsService();
  final Set<String> _statusUpdatingBranchIds = <String>{};

  // Centralized metric streams (eliminating 40+ N+1 listeners)
  Stream<QuerySnapshot>? _branchesStream;
  Stream<Map<String, int>>? _activeOrdersStream;
  Stream<Map<String, int>>? _ridersCountStream;

  String? _selectedMapBranchId;

  @override
  void initState() {
    super.initState();
    _branchesStream =
        FirebaseFirestore.instance.collection('Branch').snapshots();

    _activeOrdersStream = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('status', whereIn: [
          'pending',
          'confirmed',
          'preparing',
          'ready',
          'out_for_delivery'
        ])
        .snapshots()
        .map((snapshot) {
          final map = <String, int>{};
          for (final doc in snapshot.docs) {
            final data = _branchDocData(doc.data());
            final bId = data['branchId']?.toString() ?? '';
            if (bId.isNotEmpty) {
              map[bId] = (map[bId] ?? 0) + 1;
            }
          }
          return map;
        });

    _ridersCountStream = FirebaseFirestore.instance
        .collection('Riders')
        .snapshots()
        .map((snapshot) {
          final map = <String, int>{};
          for (final doc in snapshot.docs) {
            final data = _branchDocData(doc.data());
            final bId =
                (data['assignedBranch'] ?? data['branchId'])?.toString() ?? '';
            if (bId.isNotEmpty) {
              map[bId] = (map[bId] ?? 0) + 1;
            }
          }
          return map;
        });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.watch<UserScopeService>();
    final isSuperAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;

    // Premium Design Tokens
    const Color scaffoldBg = Colors.transparent;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withValues(alpha: 0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withValues(alpha: 0.4)
            : Colors.black.withValues(alpha: 0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    return Scaffold(
      backgroundColor: scaffoldBg,
      body: StreamBuilder<QuerySnapshot>(
        stream: _branchesStream,
        builder: (context, branchSnap) {
          if (branchSnap.connectionState == ConnectionState.waiting) {
            return Center(child: CircularProgressIndicator(color: primary));
          }
          if (branchSnap.hasError) {
            return Center(
              child: Text(
                'Error loading branches: ${branchSnap.error}',
                style: const TextStyle(color: Colors.red),
              ),
            );
          }

          final allBranches = branchSnap.data?.docs ?? [];
          final visibleBranches = allBranches.where((doc) {
            final hasAccess =
                isSuperAdmin || userScope.branchIds.contains(doc.id);
            return hasAccess;
          }).toList();

          return StreamBuilder<Map<String, int>>(
            stream: _activeOrdersStream,
            builder: (context, ordersCountSnap) {
              final activeOrdersMap = ordersCountSnap.data ?? {};

              return StreamBuilder<Map<String, int>>(
                stream: _ridersCountStream,
                builder: (context, ridersCountSnap) {
                  final ridersMap = ridersCountSnap.data ?? {};

                  // Filtered and sorted branch list
                  final filteredBranches = visibleBranches.where((doc) {
                    final data = _branchDocData(doc.data());
                    final name =
                        data['name']?.toString().toLowerCase() ?? '';
                    final addressMap = data['address'] is Map
                        ? data['address'] as Map
                        : null;
                    final city =
                        addressMap?['city']?.toString().toLowerCase() ?? '';
                    final id = doc.id.toLowerCase();
                    final status =
                        (data['isOpen'] ?? false) ? 'Open' : 'Closed';

                    final matchesSearch = name.contains(_searchQuery) ||
                        city.contains(_searchQuery) ||
                        id.contains(_searchQuery);
                    final matchesStatus =
                        _statusFilter == 'All' || status == _statusFilter;
                    final matchesCity = _cityFilter == 'All' ||
                        city.contains(_cityFilter.toLowerCase());

                    return matchesSearch && matchesStatus && matchesCity;
                  }).toList();

                  // Sort branches
                  filteredBranches.sort((a, b) {
                    final dataA = _branchDocData(a.data());
                    final dataB = _branchDocData(b.data());
                    if (_sortBy == 'city') {
                      final addrA = dataA['address'] is Map ? dataA['address'] as Map : null;
                      final addrB = dataB['address'] is Map ? dataB['address'] as Map : null;
                      final cityA = (addrA?['city'] ?? dataA['city'] ?? '').toString();
                      final cityB = (addrB?['city'] ?? dataB['city'] ?? '').toString();
                      return cityA.compareTo(cityB);
                    }
                    if (_sortBy == 'brand') {
                      final brandA = (dataA['brand'] ?? '').toString();
                      final brandB = (dataB['brand'] ?? '').toString();
                      return brandA.compareTo(brandB);
                    }
                    final nameA = (dataA['name'] ?? '').toString();
                    final nameB = (dataB['name'] ?? '').toString();
                    return nameA.compareTo(nameB);
                  });

                  final compactPage =
                      ResponsiveHelper.isCompactWithinLarge(context);
                  return SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: compactPage ? 16 : 32,
                      vertical: compactPage ? 16 : 32,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildPremiumKPIGrid(
                          primary,
                          isDark,
                          cardBg,
                          glassBorder,
                          premiumShadow,
                          visibleBranches,
                          activeOrdersMap,
                          ridersMap,
                        ),
                        SizedBox(height: compactPage ? 18 : 32),
                        _buildFilterBar(
                          primary,
                          isDark,
                          cardBg,
                          innerBoxBg,
                          glassBorder,
                          premiumShadow,
                        ),
                        const SizedBox(height: 32),
                        _isGridView
                            ? _buildBranchGrid(
                                primary,
                                isDark,
                                cardBg,
                                innerBoxBg,
                                glassBorder,
                                premiumShadow,
                                filteredBranches,
                                activeOrdersMap,
                                ridersMap,
                              )
                            : _buildBranchList(
                                primary,
                                isDark,
                                cardBg,
                                innerBoxBg,
                                glassBorder,
                                premiumShadow,
                                filteredBranches,
                                activeOrdersMap,
                              ),
                        const SizedBox(height: 48),
                        _buildActivityAndMap(
                          textTheme,
                          primary,
                          isDark,
                          cardBg,
                          innerBoxBg,
                          glassBorder,
                          premiumShadow,
                          userScope.branchIds,
                          isSuperAdmin,
                          visibleBranches,
                          activeOrdersMap,
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildPremiumKPIGrid(
    Color primary,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<QueryDocumentSnapshot> visibleBranches,
    Map<String, int> activeOrdersMap,
    Map<String, int> ridersMap,
  ) {
    final totalBranches = visibleBranches.length;
    final activeBranches = visibleBranches
        .where((doc) => _branchDocData(doc.data())['isOpen'] == true)
        .length;

    int totalPendingOrders = 0;
    for (final doc in visibleBranches) {
      totalPendingOrders += activeOrdersMap[doc.id] ?? 0;
    }

    int totalFleetSize = 0;
    for (final doc in visibleBranches) {
      totalFleetSize += ridersMap[doc.id] ?? 0;
    }

    return LargeKpiGrid(
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appTextVariant: Theme.of(context).hintColor,
      appText: Theme.of(context).textTheme.bodyLarge?.color ?? Colors.black,
      metrics: [
        LargeKpiMetric(
          label: 'Total Branches',
          value: totalBranches.toString(),
          trend: '',
          progress: 1.0,
          color: primary,
          icon: Icons.business_center,
        ),
        LargeKpiMetric(
          label: 'Active Hubs',
          value: activeBranches.toString(),
          trend: '',
          progress: totalBranches > 0 ? (activeBranches / totalBranches) : 0.0,
          color: Colors.green,
          icon: Icons.sensors,
        ),
        LargeKpiMetric(
          label: 'Active Orders',
          value: totalPendingOrders.toString(),
          trend: '',
          progress: totalPendingOrders > 0 ? 1.0 : 0.0,
          color: Colors.orange,
          icon: Icons.pending_actions,
        ),
        LargeKpiMetric(
          label: 'Fleet Size',
          value: totalFleetSize.toString(),
          trend: '',
          progress: 1.0,
          color: primary,
          icon: Icons.motorcycle,
        ),
      ],
    );
  }

  Widget _buildFilterBar(
    Color primary,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Row(
        children: [
          Icon(Icons.search, color: theme.hintColor, size: 20),
          const SizedBox(width: 16),
          Expanded(
            flex: 3,
            child: TextField(
              onChanged: (val) =>
                  setState(() => _searchQuery = val.toLowerCase()),
              style: TextStyle(
                  color: theme.textTheme.bodyLarge?.color,
                  fontSize: 14,
                  fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                hintText: 'Filter by branch name, ID or city...',
                hintStyle: TextStyle(
                    color: theme.hintColor.withValues(alpha: 0.5),
                    fontSize: 14),
                border: InputBorder.none,
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 32),

          // View Toggle Button Group
          Container(
            decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: glassBorder),
            ),
            child: Row(
              children: [
                _buildViewToggleButton(
                    Icons.grid_view_rounded, true, primary, theme),
                Container(width: 1, height: 24, color: glassBorder),
                _buildViewToggleButton(
                    Icons.view_list_rounded, false, primary, theme),
              ],
            ),
          ),
          const SizedBox(width: 16),

          _buildDropdown(
            label: 'Status',
            selectedValue: _statusFilter,
            items: const ['All', 'Open', 'Closed'],
            onChanged: (val) => setState(() => _statusFilter = val ?? 'All'),
            innerBoxBg: innerBoxBg,
            glassBorder: glassBorder,
          ),
          const SizedBox(width: 16),
          StreamBuilder<List<String>>(
            stream: _metricsService.getUniqueCities(),
            builder: (context, snap) {
              final cities = snap.data ?? ['All'];
              return _buildDropdown(
                label: 'City',
                selectedValue: _cityFilter,
                items: cities,
                onChanged: (val) =>
                    setState(() => _cityFilter = val ?? 'All'),
                innerBoxBg: innerBoxBg,
                glassBorder: glassBorder,
              );
            },
          ),
          const SizedBox(width: 16),
          _buildActionButton('Advanced', Icons.tune, () {
            _showAdvancedFilters();
          }, primary, innerBoxBg, glassBorder),
        ],
      ),
    );
  }

  Widget _buildViewToggleButton(
      IconData icon, bool isGrid, Color primary, ThemeData theme) {
    final isSelected = _isGridView == isGrid;
    return InkWell(
      onTap: () => setState(() => _isGridView = isGrid),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? primary.withValues(alpha: 0.1)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? primary.withValues(alpha: 0.5)
                : Colors.transparent,
          ),
        ),
        child: Icon(
          icon,
          size: 20,
          color: isSelected ? primary : theme.hintColor,
        ),
      ),
    );
  }

  Widget _buildDropdown({
    required String label,
    required String selectedValue,
    required List<String> items,
    required ValueChanged<String?> onChanged,
    required Color innerBoxBg,
    required Color glassBorder,
  }) {
    final theme = Theme.of(context);
    final safeItems = SafeDropdown.uniqueItems<String>(
      items.map((String value) {
        return DropdownMenuItem<String>(
          value: value,
          child: Text('$label: $value'),
        );
      }),
    );
    final safeValue = SafeDropdown.value<String>(selectedValue, safeItems) ??
        SafeDropdown.fallbackValue(safeItems);
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: safeValue,
          dropdownColor: theme.cardColor,
          icon: Icon(Icons.expand_more, color: theme.hintColor, size: 18),
          style: TextStyle(
              color: theme.textTheme.bodyLarge?.color,
              fontSize: 13,
              fontWeight: FontWeight.w600),
          items: safeItems,
          onChanged: safeItems.isEmpty ? null : onChanged,
        ),
      ),
    );
  }

  Widget _buildActionButton(String label, IconData icon, VoidCallback onTap,
      Color primary, Color innerBoxBg, Color glassBorder) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: innerBoxBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: glassBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: primary),
            const SizedBox(width: 8),
            Text(label.toUpperCase(),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color: theme.textTheme.bodyLarge?.color,
                    letterSpacing: 0.5)),
          ],
        ),
      ),
    );
  }

  // List View Implementation
  Widget _buildBranchList(
    Color primary,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<QueryDocumentSnapshot> branches,
    Map<String, int> activeOrdersMap,
  ) {
    if (branches.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(48),
        alignment: Alignment.center,
        child: Text('No matching branches found',
            style: TextStyle(color: Theme.of(context).hintColor)),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, tableConstraints) {
          const double minTableWidth = 860.0;
          final bool scrollHoriz = tableConstraints.maxWidth < minTableWidth;
          final tableWidth = math.max(tableConstraints.maxWidth, minTableWidth);

          final tableColumn = Column(
            children: [
              // Header
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                decoration: BoxDecoration(
                  color: isDark
                      ? primary.withValues(alpha: 0.05)
                      : const Color(0xFFF9FAFB),
                  border: Border(bottom: BorderSide(color: glassBorder)),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(24)),
                ),
                child: Row(
                  children: [
                    _listHeaderCell('BRANCH DETAILS', flex: 3),
                    _listHeaderCell('STATUS', flex: 1),
                    _listHeaderCell('ACTIVE ORDERS', flex: 1),
                    _listHeaderCell('WAIT TIME', flex: 1),
                    _listHeaderCell('CAPACITY', flex: 2),
                    _listHeaderCell('ACTIONS', flex: 2, align: TextAlign.right),
                  ],
                ),
              ),
              // Body
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: branches.length + 1,
                separatorBuilder: (_, __) =>
                    Divider(height: 1, color: glassBorder),
                itemBuilder: (context, index) {
                  if (index == branches.length) {
                    return Padding(
                      padding: const EdgeInsets.all(20.0),
                      child: Center(
                        child: OutlinedButton.icon(
                          onPressed: () => showDialog(
                              context: context,
                              builder: (_) => const BranchDialog()),
                          icon: const Icon(Icons.add),
                          label: const Text('Add New Branch'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: primary,
                            side: BorderSide(
                                color: primary.withValues(alpha: 0.5)),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 24, vertical: 16),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    );
                  }
                  final doc = branches[index];
                  final activeOrders = activeOrdersMap[doc.id] ?? 0;
                  return _buildBranchListRow(
                    doc,
                    primary,
                    isDark,
                    innerBoxBg,
                    glassBorder,
                    activeOrders,
                  );
                },
              ),
            ],
          );

          if (!scrollHoriz) return tableColumn;

          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(width: tableWidth, child: tableColumn),
          );
        },
      ),
    );
  }

  Widget _listHeaderCell(String label,
      {int flex = 1, TextAlign align = TextAlign.left}) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        textAlign: align,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          color: Theme.of(context).hintColor,
          letterSpacing: 1.0,
        ),
      ),
    );
  }

  Widget _buildBranchListRow(
    QueryDocumentSnapshot doc,
    Color primary,
    bool isDark,
    Color innerBoxBg,
    Color glassBorder,
    int activeOrders,
  ) {
    final theme = Theme.of(context);
    final data = _branchDocData(doc.data());
    final name = data['name']?.toString() ?? 'Unnamed';
    final isOpen = data['isOpen'] ?? false;
    final addressMap = data['address'] is Map ? data['address'] as Map : null;
    final city = addressMap?['city']?.toString() ?? 'Unknown';
    final estimatedTime = (data['estimatedTime'] ?? 25).toString();
    final logoUrl = data['logoUrl']?.toString() ?? '';
    final int maxCapacity =
        num.tryParse(data['maxCapacity']?.toString() ?? '')?.toInt() ?? 50;
    final capacity = (activeOrders / maxCapacity * 100).clamp(0.0, 100.0).toInt();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Row(
        children: [
          // Details
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: logoUrl.isNotEmpty
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.network(logoUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (c, e, s) => Icon(Icons.business,
                                  color: primary, size: 22)),
                        )
                      : Icon(Icons.business, color: primary, size: 22),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(name,
                                style: const TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.bold),
                                overflow: TextOverflow.ellipsis),
                          ),
                          if (data['isCentralKitchen'] == true) ...[
                            const SizedBox(width: 6),
                            Icon(Icons.factory, size: 12, color: primary),
                          ],
                        ],
                      ),
                      Row(
                        children: [
                          Text(city,
                              style:
                                  TextStyle(fontSize: 12, color: theme.hintColor)),
                          if ((data['website']?.toString() ?? '').isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Text('•',
                                style: TextStyle(
                                    fontSize: 12, color: theme.hintColor)),
                            const SizedBox(width: 8),
                            Icon(Icons.language, size: 12, color: primary),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                data['website']
                                    .toString()
                                    .replaceFirst(RegExp(r'^https?:\/\/'), '')
                                    .replaceAll(RegExp(r'\/$'), ''),
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: primary),
                                overflow: TextOverflow.ellipsis,
                              ),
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

          // Status
          Expanded(
            flex: 1,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Switch(
                value: isOpen,
                onChanged: _statusUpdatingBranchIds.contains(doc.id)
                    ? null
                    : (val) => _toggleBranchStatus(doc.id, val),
                activeThumbColor: Colors.white,
                activeTrackColor: Colors.green,
                inactiveThumbColor: Colors.red,
              ),
            ),
          ),

          // Orders / Wait Time / Capacity
          Expanded(
            flex: 4,
            child: Row(
              children: [
                Expanded(
                  flex: 1,
                  child: Text('$activeOrders',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold)),
                ),
                Expanded(
                  flex: 1,
                  child: Text('${estimatedTime}m',
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: Colors.orange)),
                ),
                Expanded(
                  flex: 2,
                  child: Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: capacity / 100,
                            backgroundColor:
                                isDark ? Colors.white10 : Colors.grey[200],
                            valueColor: AlwaysStoppedAnimation(
                                capacity > 80 ? Colors.red : Colors.green),
                            minHeight: 6,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text('$capacity%',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: capacity > 80 ? Colors.red : Colors.green)),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Actions
          Expanded(
            flex: 2,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                _buildSmallButton(
                    'ANALYTICS',
                    () => _navigateToDashboard(doc.id),
                    primary,
                    isDark,
                    glassBorder),
                const SizedBox(width: 8),
                _buildSmallIconButton(
                    Icons.edit, () => _editBranch(doc), isDark, glassBorder),
                const SizedBox(width: 8),
                _buildSmallIconButton(
                  Icons.delete_outline,
                  () => _deleteBranch(doc.id, name),
                  isDark,
                  glassBorder,
                  color: Colors.red,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Grid View Implementation
  Widget _buildBranchGrid(
    Color primary,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<QueryDocumentSnapshot> branches,
    Map<String, int> activeOrdersMap,
    Map<String, int> ridersMap,
  ) {
    if (branches.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(48),
        alignment: Alignment.center,
        child: Text('No matching branches found',
            style: TextStyle(color: Theme.of(context).hintColor)),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final int crossAxisCount = width > 1320 ? 3 : (width > 680 ? 2 : 1);
        final double childAspectRatio =
            width > 1320 ? 1.05 : (width < 880 ? 1.0 : 1.12);
        final double spacing = width < 880 ? 16.0 : 24.0;

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
            childAspectRatio: childAspectRatio,
          ),
          itemCount: branches.length + 1,
          itemBuilder: (context, index) {
            if (index == branches.length) {
              return _buildAddBranchPlaceholder(
                  primary, isDark, cardBg, glassBorder, premiumShadow);
            }
            final doc = branches[index];
            final activeOrders = activeOrdersMap[doc.id] ?? 0;
            final ridersCount = ridersMap[doc.id] ?? 0;
            return _buildBranchCard(
              doc,
              index,
              primary,
              isDark,
              cardBg,
              glassBorder,
              premiumShadow,
              activeOrders,
              ridersCount,
            );
          },
        );
      },
    );
  }

  Widget _buildBranchCard(
    QueryDocumentSnapshot doc,
    int index,
    Color primary,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    int activeOrders,
    int ridersCount,
  ) {
    final theme = Theme.of(context);
    final data = _branchDocData(doc.data());
    final name = data['name']?.toString() ?? 'Unnamed';
    final isOpen = data['isOpen'] ?? false;
    final addressMap = data['address'] is Map ? data['address'] as Map : null;
    final city = addressMap?['city']?.toString() ?? 'Unknown';
    final estimatedTime = (data['estimatedTime'] ?? 25).toString();
    final logoUrl = data['logoUrl']?.toString() ?? '';
    final int maxCapacity =
        num.tryParse(data['maxCapacity']?.toString() ?? '')?.toInt() ?? 50;
    final capacity = (activeOrders / maxCapacity * 100).clamp(0.0, 100.0).toInt();

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: logoUrl.isNotEmpty
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Image.network(logoUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (c, e, s) => Icon(Icons.business,
                                  color: primary, size: 26)),
                        )
                      : Icon(Icons.business, color: primary, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.5),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (data['isCentralKitchen'] == true)
                            Icon(Icons.factory, size: 14, color: primary),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.location_on,
                              size: 12, color: theme.hintColor),
                          const SizedBox(width: 4),
                          Text(city.toUpperCase(),
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: theme.hintColor,
                                  letterSpacing: 0.5)),
                        ],
                      ),
                      if ((data['website']?.toString() ?? '').isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Icon(Icons.language,
                                size: 12, color: primary),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                data['website']
                                    .toString()
                                    .replaceFirst(RegExp(r'^https?:\/\/'), '')
                                    .replaceAll(RegExp(r'\/$'), ''),
                                style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: primary),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                Switch(
                  value: isOpen,
                  onChanged: _statusUpdatingBranchIds.contains(doc.id)
                    ? null
                    : (val) => _toggleBranchStatus(doc.id, val),
                  activeThumbColor: Colors.white,
                  activeTrackColor: Colors.green,
                  inactiveThumbColor: Colors.red,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: glassBorder),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildMiniStat('Active Orders', activeOrders.toString(), primary),
                      _buildMiniStat('Wait Time', '${estimatedTime}m', Colors.orange),
                      _buildMiniStat('Fleet', ridersCount.toString(), Colors.blue),
                    ],
                  ),
                  const Spacer(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('LIVE LOAD CAPACITY',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: theme.hintColor,
                              letterSpacing: 1)),
                      Text('$capacity%',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                              color: capacity > 80 ? Colors.red : Colors.green)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    height: 6,
                    width: double.infinity,
                    decoration: BoxDecoration(
                        color: isDark ? Colors.white10 : Colors.grey[200],
                        borderRadius: BorderRadius.circular(3)),
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: capacity / 100,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: capacity > 80
                                ? [Colors.red, Colors.redAccent]
                                : [primary, primary.withValues(alpha: 0.7)],
                          ),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.02)
                  : Colors.grey[50],
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(24)),
              border: Border(top: BorderSide(color: glassBorder)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _buildSmallButton(
                      'ANALYTICS HUB',
                      () => _navigateToDashboard(doc.id),
                      primary,
                      isDark,
                      glassBorder),
                ),
                const SizedBox(width: 8),
                _buildSmallIconButton(
                    Icons.edit, () => _editBranch(doc), isDark, glassBorder),
                const SizedBox(width: 8),
                _buildSmallIconButton(
                  Icons.delete_outline,
                  () => _deleteBranch(doc.id, name),
                  isDark,
                  glassBorder,
                  color: Colors.red,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniStat(String label, String value, Color valueColor) {
    return Column(
      children: [
        Text(label.toUpperCase(),
            style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w900,
                color: Theme.of(context).hintColor,
                letterSpacing: 0.5)),
        const SizedBox(height: 4),
        Text(value,
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: valueColor,
                letterSpacing: -1)),
      ],
    );
  }

  Widget _buildSmallButton(String label, VoidCallback onTap, Color primary,
      bool isDark, Color glassBorder) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202124) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glassBorder)),
        child: Text(label,
            style: const TextStyle(
                fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 1)),
      ),
    );
  }

  Widget _buildSmallIconButton(
      IconData icon, VoidCallback onTap, bool isDark, Color glassBorder,
      {Color? color}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202124) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glassBorder)),
        child:
            Icon(icon, size: 16, color: color ?? Theme.of(context).hintColor),
      ),
    );
  }

  Widget _buildAddBranchPlaceholder(Color primary, bool isDark, Color cardBg,
      Color glassBorder, List<BoxShadow> premiumShadow) {
    return InkWell(
      onTap: () =>
          showDialog(context: context, builder: (_) => const BranchDialog()),
      borderRadius: BorderRadius.circular(24),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
              color: primary.withValues(alpha: 0.3),
              width: 2,
              style: BorderStyle.solid),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.1),
                  shape: BoxShape.circle),
              child: Icon(Icons.add_location_alt, color: primary, size: 32),
            ),
            const SizedBox(height: 16),
            const Text('Add New Branch',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
            const SizedBox(height: 6),
            Text('Configure a new logistics hub',
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).hintColor)),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityAndMap(
    TextTheme textTheme,
    Color primary,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<String> userBranchIds,
    bool isSuperAdmin,
    List<QueryDocumentSnapshot> visibleBranches,
    Map<String, int> activeOrdersMap,
  ) {
    return SizedBox(
      height: 460,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 2,
            child: _buildOperationalAnomalies(
              textTheme,
              primary,
              isDark,
              cardBg,
              innerBoxBg,
              glassBorder,
              premiumShadow,
              userBranchIds,
              isSuperAdmin,
            ),
          ),
          const SizedBox(width: 32),
          Expanded(
            flex: 1,
            child: _buildNetworkMap(
              textTheme,
              primary,
              isDark,
              cardBg,
              glassBorder,
              premiumShadow,
              visibleBranches,
              activeOrdersMap,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOperationalAnomalies(
    TextTheme textTheme,
    Color primary,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<String> userBranchIds,
    bool isSuperAdmin,
  ) {
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compact ? 18 : 28),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('OPERATIONAL ANOMALIES',
                  style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w900, letterSpacing: 1)),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text('ACTIVE BOTTLENECKS',
                    style: TextStyle(
                        fontSize: 10,
                        color: Colors.red,
                        fontWeight: FontWeight.w900)),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .where('status', whereIn: ['pending', 'confirmed', 'preparing'])
                  .limit(100)
                  .snapshots(),
              builder: (context, snapshot) {
                final orders = snapshot.data?.docs ?? [];
                final now = TimeUtils.nowQatar();
                final anomalies = orders.where((doc) {
                  final data = _branchDocData(doc.data());
                  final branchId = data['branchId']?.toString() ?? '';
                  if (!isSuperAdmin &&
                      userBranchIds.isNotEmpty &&
                      !userBranchIds.contains(branchId)) {
                    return false;
                  }

                  final timestamp =
                      (data['timestamp'] as Timestamp?)?.toDate();
                  if (timestamp == null) return false;

                  final duration = now.difference(timestamp);
                  return duration.inMinutes >
                      25; // 25 min threshold for active kitchen bottleneck
                }).toList();

                if (anomalies.isEmpty) {
                  return ListView(
                    children: [
                      _buildAnomalyItem(
                          'System Normal',
                          'All hubs operating within optimal preparation thresholds.',
                          'Now',
                          Colors.green,
                          isDark,
                          innerBoxBg,
                          glassBorder),
                    ],
                  );
                }

                return ListView.builder(
                  itemCount: anomalies.length,
                  itemBuilder: (context, index) {
                    final doc = anomalies[index];
                    final data = _branchDocData(doc.data());
                    final orderId = doc.id.length > 8
                        ? doc.id.substring(0, 8).toUpperCase()
                        : doc.id.toUpperCase();
                    final timestamp =
                        (data['timestamp'] as Timestamp?)?.toDate();
                    final branchId = data['branchId']?.toString() ?? '';
                    final branchFilter = context.read<BranchFilterService>();
                    final branchName = branchFilter.getBranchName(branchId);
                    final duration = timestamp != null
                        ? now.difference(timestamp).inMinutes
                        : 30;

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _buildAnomalyItem(
                          'Delayed Order: #$orderId ($branchName)',
                          'Active for $duration minutes. Kitchen or dispatch bottleneck detected.',
                          timestamp != null
                              ? DateFormat('HH:mm').format(timestamp)
                              : 'Recent',
                          Colors.red,
                          isDark,
                          innerBoxBg,
                          glassBorder),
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

  Widget _buildAnomalyItem(String title, String desc, String time,
      Color borderColor, bool isDark, Color innerBoxBg, Color glassBorder) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: borderColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12)),
            child: Icon(
                borderColor == Colors.red
                    ? Icons.warning_amber_rounded
                    : Icons.verified_user,
                color: borderColor,
                size: 18),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 14,
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.w900)),
                const SizedBox(height: 3),
                Text(desc,
                    style: TextStyle(
                        fontSize: 12,
                        color: theme.hintColor,
                        fontWeight: FontWeight.w500)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(time,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: theme.hintColor)),
        ],
      ),
    );
  }

  Widget _buildNetworkMap(
    TextTheme textTheme,
    Color primary,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<QueryDocumentSnapshot> visibleBranches,
    Map<String, int> activeOrdersMap,
  ) {
    final markers = visibleBranches
        .map((doc) {
          final data = _branchDocData(doc.data());
          final addressMap =
              data['address'] is Map ? data['address'] as Map : null;
          final geoRaw = addressMap?['geolocation'];
          final geo = geoRaw is GeoPoint ? geoRaw : null;
          if (geo == null) return null;
          final isSelected = _selectedMapBranchId == doc.id;
          final isOpen = data['isOpen'] == true;

          return Marker(
            width: 44,
            height: 44,
            point: LatLng(geo.latitude, geo.longitude),
            child: GestureDetector(
              onTap: () {
                setState(() {
                  _selectedMapBranchId =
                      _selectedMapBranchId == doc.id ? null : doc.id;
                });
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isSelected
                      ? primary
                      : (isOpen ? Colors.green : Colors.red),
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      blurRadius: 6,
                    )
                  ],
                ),
                child: Icon(
                  Icons.business,
                  color: Colors.white,
                  size: isSelected ? 24 : 20,
                ),
              ),
            ),
          );
        })
        .whereType<Marker>()
        .toList();

    LatLng center = const LatLng(25.276987, 51.520008); // Doha default
    if (markers.isNotEmpty) {
      double lat = 0, lng = 0;
      for (var m in markers) {
        lat += m.point.latitude;
        lng += m.point.longitude;
      }
      center = LatLng(lat / markers.length, lng / markers.length);
    }

    // Find selected branch doc if any
    QueryDocumentSnapshot? selectedDoc;
    if (_selectedMapBranchId != null) {
      try {
        selectedDoc = visibleBranches
            .firstWhere((doc) => doc.id == _selectedMapBranchId);
      } catch (_) {
        selectedDoc = null;
      }
    }

    final theme = Theme.of(context);
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compact ? 18 : 28),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('NETWORK MAP',
                  style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w900, letterSpacing: 1)),
              Text('${markers.length} LOCATIONS',
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: theme.hintColor,
                      letterSpacing: 1)),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.02)
                    : Colors.grey[100],
                borderRadius: BorderRadius.circular(20),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Stack(
                  children: [
                    FlutterMap(
                      options: MapOptions(
                        initialCenter: center,
                        initialZoom: markers.length > 1 ? 10 : 12,
                      ),
                      children: [
                        TileLayer(
                          urlTemplate:
                              'https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',
                          subdomains: const ['a', 'b', 'c'],
                          tileProvider: NetworkTileProvider(
                            headers: const {
                              'User-Agent': 'ZaykaAdminApp/1.0',
                            },
                          ),
                          errorTileCallback: (tile, error, stackTrace) {},
                        ),
                        MarkerLayer(markers: markers),
                      ],
                    ),

                    // Quick info callout when a marker is tapped
                    if (selectedDoc != null) ...[
                      Positioned(
                        top: 12,
                        left: 12,
                        right: 12,
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: glassBorder),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.2),
                                blurRadius: 10,
                              )
                            ],
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _branchDocData(
                                              selectedDoc.data())['name'] ??
                                          'Branch',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Active Orders: ${activeOrdersMap[selectedDoc.id] ?? 0}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: primary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    _navigateToDashboard(selectedDoc!.id),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                child: const Text('ANALYTICS'),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () => setState(
                                    () => _selectedMapBranchId = null),
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],

                    Positioned(
                      bottom: 12,
                      left: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: cardBg.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: glassBorder),
                        ),
                        child: const Text('LIVE LOGISTICS HUBS',
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                color: Colors.grey,
                                letterSpacing: 1)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showAdvancedFilters() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Advanced Filters & Sorting'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Sort By Brand'),
              leading: Radio<String>(
                value: 'brand',
                groupValue: _sortBy,
                onChanged: (val) {
                  setState(() => _sortBy = val!);
                  Navigator.pop(context);
                },
              ),
              onTap: () {
                setState(() => _sortBy = 'brand');
                Navigator.pop(context);
              },
            ),
            ListTile(
              title: const Text('Sort By Name'),
              leading: Radio<String>(
                value: 'name',
                groupValue: _sortBy,
                onChanged: (val) {
                  setState(() => _sortBy = val!);
                  Navigator.pop(context);
                },
              ),
              onTap: () {
                setState(() => _sortBy = 'name');
                Navigator.pop(context);
              },
            ),
            ListTile(
              title: const Text('Sort By City'),
              leading: Radio<String>(
                value: 'city',
                groupValue: _sortBy,
                onChanged: (val) {
                  setState(() => _sortBy = val!);
                  Navigator.pop(context);
                },
              ),
              onTap: () {
                setState(() => _sortBy = 'city');
                Navigator.pop(context);
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _navigateToDashboard(String branchId) {
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    branchFilter.selectBranch(branchId);

    final nav = AppTabNavigationScope.maybeRead(context);
    if (nav != null) {
      nav(AppTab.analytics);
      return;
    }

    if (ResponsiveHelper.isLargeWorkspace(context)) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => const AnalyticsScreenLarge()),
      );
    } else {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => const AnalyticsScreen()),
      );
    }
  }

  Future<void> _toggleBranchStatus(String id, bool val) async {
    if (_statusUpdatingBranchIds.contains(id)) return;
    setState(() => _statusUpdatingBranchIds.add(id));
    try {
      final scheduleStatus =
          await RestaurantStatusService.checkBranchScheduleStatus(id);
      if (!mounted) return;
      final isScheduleOpen = scheduleStatus['isScheduleOpen'] == true;
      final isOverride =
          (val && !isScheduleOpen) || (!val && isScheduleOpen);
      final branchName = context.read<BranchFilterService>().getBranchName(id);

      setState(() => _statusUpdatingBranchIds.remove(id));
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              Icon(
                isOverride ? Icons.warning_amber_rounded : Icons.storefront,
                color: val ? Colors.green : Colors.red,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isOverride
                      ? (val ? 'Open Outside Schedule?' : 'Close During Schedule?')
                      : (val ? 'Open Branch?' : 'Close Branch?'),
                ),
              ),
            ],
          ),
          content: Text(
            isOverride
                ? '"$branchName" is scheduled to be ${isScheduleOpen ? "OPEN" : "CLOSED"} right now. Continuing creates a manual override until the next scheduled transition.'
                : 'Change live status of "$branchName" to ${val ? "OPEN" : "CLOSED"}?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: val ? Colors.green : Colors.red,
                foregroundColor: Colors.white,
              ),
              child: Text(val ? 'Open Branch' : 'Close Branch'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final userScope = context.read<UserScopeService>();
      final actorName = userScope.displayName.trim().isNotEmpty
          ? userScope.displayName.trim()
          : (userScope.userEmail.trim().isNotEmpty
              ? userScope.userEmail.trim()
              : 'Admin');

      setState(() => _statusUpdatingBranchIds.add(id));
      await RestaurantStatusService.setBranchOpenStatus(
        branchId: id,
        isOpen: val,
        actorName: actorName,
      );
    } catch (error) {
      if (!mounted) return;
      await showAppErrorDialog(
        context,
        Exception(RestaurantStatusService.displayError(error)),
        title: 'Status Not Changed',
      );
    } finally {
      if (mounted) {
        setState(() => _statusUpdatingBranchIds.remove(id));
      }
    }
  }

  void _editBranch(QueryDocumentSnapshot doc) {
    showDialog(
      context: context,
      builder: (_) =>
          BranchDialog(docId: doc.id, initialData: _branchDocData(doc.data())),
    );
  }

  void _deleteBranch(String id, String branchName) async {
    try {
      // 1. Fetch active in-flight orders safely using single-field status index to avoid composite index requirements
      final activeOrdersSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .where('status', whereIn: [
            'pending',
            'confirmed',
            'preparing',
            'ready',
            'out_for_delivery'
          ])
          .get();

      final activeDocs = activeOrdersSnap.docs.where((doc) {
        final data = _branchDocData(doc.data());
        final bIds = (data['branchIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            [];
        final bId = data['branchId']?.toString() ?? '';
        return bIds.contains(id) || bId == id;
      }).toList();

      if (!mounted) return;

      bool shouldDelete = false;
      bool autoCancelOrders = false;

      if (activeDocs.isNotEmpty) {
        final action = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Icon(Icons.warning_amber_rounded,
                    color: Colors.orange, size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Delete "$branchName"?',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            content: Text(
              'Branch "$branchName" currently has ${activeDocs.length} active in-flight order(s) in progress.\n\n'
              'Deleting this branch will cancel all remaining active orders and permanently remove the branch configuration.\n\n'
              'This action cannot be undone.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'cancel'),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () => Navigator.pop(ctx, 'force_delete'),
                child: const Text(
                  'Cancel Orders & Delete Branch',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        );

        if (action == 'force_delete') {
          shouldDelete = true;
          autoCancelOrders = true;
        }
      } else {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('Delete Branch'),
            content: Text(
              'Are you sure you want to permanently delete "$branchName"?\n\n'
              'This will remove branch configuration and staff assignments. This action cannot be undone.',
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
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text(
                  'Delete Permanently',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        );
        shouldDelete = confirmed == true;
      }

      if (!shouldDelete || !mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Deleting branch "$branchName"...'),
          duration: const Duration(seconds: 2),
        ),
      );

      // If active orders need cancellation, batch cancel them
      if (autoCancelOrders && activeDocs.isNotEmpty) {
        final batch = FirebaseFirestore.instance.batch();
        for (final oDoc in activeDocs) {
          batch.update(oDoc.reference, {
            'status': 'cancelled',
            'orderStatus': 'cancelled',
            'cancellationReason': 'Branch deleted by administrator',
            'cancelledAt': FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      }

      // Delete the branch document
      await FirebaseFirestore.instance.collection('Branch').doc(id).delete();

      // Reset selection if this branch was selected
      if (mounted) {
        final branchFilter =
            Provider.of<BranchFilterService>(context, listen: false);
        if (branchFilter.selectedBranchId == id) {
          branchFilter.clearFilter();
        }

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.green,
            content: Text(
                'Branch "$branchName"${autoCancelOrders ? ' and ${activeDocs.length} active order(s)' : ''} deleted successfully.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
            context, Exception('Failed to delete branch: $e'));
      }
    }
  }
}
