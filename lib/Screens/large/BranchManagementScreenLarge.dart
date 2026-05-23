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
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/TimeUtils.dart';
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
  String _sortBy = 'brand';
  bool _isGridView = true; // ✅ Toggle for Grid vs List View
  final BranchMetricsService _metricsService = BranchMetricsService();
  final Set<String> _statusUpdatingBranchIds = <String>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    // ✅ Premium Design Tokens (Google Dark Mode Palette)
    final Color scaffoldBg = Colors.transparent; // Let parent handle background
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    return Scaffold(
      backgroundColor: scaffoldBg,
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildPremiumKPIGrid(
                primary, isDark, cardBg, glassBorder, premiumShadow),
            const SizedBox(height: 32),
            _buildFilterBar(primary, isDark, cardBg, innerBoxBg, glassBorder,
                premiumShadow),
            const SizedBox(height: 32),
            Consumer<UserScopeService>(
              builder: (context, userScope, _) {
                return _isGridView
                    ? _buildBranchGrid(primary, isDark, cardBg, innerBoxBg,
                        glassBorder, premiumShadow, userScope.branchIds)
                    : _buildBranchList(primary, isDark, cardBg, innerBoxBg,
                        glassBorder, premiumShadow, userScope.branchIds);
              },
            ),
            const SizedBox(height: 48),
            // ✅ Fixed layout gaps for bottom section
            _buildActivityAndMap(textTheme, primary, isDark, cardBg, innerBoxBg,
                glassBorder, premiumShadow),
          ],
        ),
      ),
    );
  }

  Widget _buildPremiumKPIGrid(Color primary, bool isDark, Color cardBg,
      Color glassBorder, List<BoxShadow> premiumShadow) {
    return StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance.collection('Branch').snapshots(),
        builder: (context, snapshot) {
          final branches = snapshot.data?.docs ?? [];
          final totalBranches = branches.length;
          final activeBranches = branches
              .where((doc) => _branchDocData(doc.data())['isOpen'] == true)
              .length;

          return GridView.count(
            shrinkWrap: true,
            crossAxisCount: 4,
            crossAxisSpacing: 20,
            mainAxisSpacing: 20,
            childAspectRatio: 2.2,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _buildKPICard(
                  'Total Branches',
                  totalBranches.toString(),
                  '',
                  Icons.business_center,
                  primary,
                  isDark,
                  cardBg,
                  glassBorder,
                  premiumShadow),
              _buildKPICard(
                  'Active Hubs',
                  activeBranches.toString(),
                  '',
                  Icons.sensors,
                  Colors.green,
                  isDark,
                  cardBg,
                  glassBorder,
                  premiumShadow),
              StreamBuilder<QuerySnapshot>(
                stream: FirebaseFirestore.instance
                    .collection('Orders')
                    .where('status', isEqualTo: 'pending')
                    .snapshots(),
                builder: (context, s) => _buildKPICard(
                    'Pending Orders',
                    (s.data?.docs.length ?? 0).toString(),
                    '',
                    Icons.pending_actions,
                    Colors.orange,
                    isDark,
                    cardBg,
                    glassBorder,
                    premiumShadow),
              ),
              StreamBuilder<QuerySnapshot>(
                stream:
                    FirebaseFirestore.instance.collection('Riders').snapshots(),
                builder: (context, s) => _buildKPICard(
                    'Fleet Size',
                    (s.data?.docs.length ?? 0).toString(),
                    '',
                    Icons.motorcycle,
                    primary,
                    isDark,
                    cardBg,
                    glassBorder,
                    premiumShadow),
              ),
            ],
          );
        });
  }

  Widget _buildKPICard(
      String label,
      String value,
      String trend,
      IconData icon,
      Color accent,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label.toUpperCase(),
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: theme.hintColor,
                      letterSpacing: 1.2)),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accent.withOpacity(isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: accent, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(value,
                  style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: theme.textTheme.bodyLarge?.color)),
              if (trend.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(trend,
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: accent)),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar(Color primary, bool isDark, Color cardBg,
      Color innerBoxBg, Color glassBorder, List<BoxShadow> premiumShadow) {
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
                    color: theme.hintColor.withOpacity(0.5), fontSize: 14),
                border: InputBorder.none,
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 32),

          // ✅ View Toggle Button Group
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
              'Status: $_statusFilter',
              ['All', 'Open', 'Closed'],
              (val) => setState(() => _statusFilter = val!),
              innerBoxBg,
              glassBorder),
          const SizedBox(width: 16),
          StreamBuilder<List<String>>(
            stream: _metricsService.getUniqueCities(),
            builder: (context, snap) {
              final cities = snap.data ?? ['All'];
              return _buildDropdown(
                  'City: $_cityFilter',
                  cities,
                  (val) => setState(() => _cityFilter = val!),
                  innerBoxBg,
                  glassBorder);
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
          color: isSelected ? primary.withOpacity(0.1) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? primary.withOpacity(0.5) : Colors.transparent,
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

  Widget _buildDropdown(String label, List<String> items,
      ValueChanged<String?> onChanged, Color innerBoxBg, Color glassBorder) {
    final theme = Theme.of(context);
    final safeItems = SafeDropdown.uniqueItems<String>(
      items.map((String value) {
        return DropdownMenuItem<String>(
          value: value,
          child: Text(value),
        );
      }),
    );
    final selectedValue =
        items.contains(label.split(': ').last) ? label.split(': ').last : null;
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

  // ✅ NEW: List View Implementation
  Widget _buildBranchList(
      Color primary,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      List<String> userBranchIds) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('Branch')
          .orderBy(_sortBy == 'city' ? 'address.city' : _sortBy)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator(color: primary));
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
              child: Text('No branches found',
                  style: TextStyle(color: Theme.of(context).hintColor)));
        }

        final branches = snapshot.data!.docs.where((doc) {
          final data = _branchDocData(doc.data());
          final name = data['name']?.toString().toLowerCase() ?? '';
          final city =
              (data['address'] as Map?)?['city']?.toString().toLowerCase() ??
                  '';
          final id = doc.id.toLowerCase();
          final status = (data['isOpen'] ?? false) ? 'Open' : 'Closed';

          bool hasAccess =
              userBranchIds.isEmpty || userBranchIds.contains(doc.id);
          if (!hasAccess) return false;

          final matchesSearch = name.contains(_searchQuery) ||
              city.contains(_searchQuery) ||
              id.contains(_searchQuery);
          final matchesStatus =
              _statusFilter == 'All' || status == _statusFilter;
          final matchesCity =
              _cityFilter == 'All' || city.contains(_cityFilter.toLowerCase());

          return matchesSearch && matchesStatus && matchesCity;
        }).toList();

        return Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: glassBorder),
            boxShadow: premiumShadow,
          ),
          child: Column(
            children: [
              // Header
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                decoration: BoxDecoration(
                  color: isDark
                      ? primary.withOpacity(0.05)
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
                      padding: const EdgeInsets.all(24.0),
                      child: Center(
                        child: OutlinedButton.icon(
                          onPressed: () => showDialog(
                              context: context,
                              builder: (_) => const BranchDialog()),
                          icon: const Icon(Icons.add),
                          label: const Text('Add New Branch'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: primary,
                            side: BorderSide(color: primary.withOpacity(0.5)),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 24, vertical: 16),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    );
                  }
                  return _buildBranchListRow(branches[index], primary, isDark,
                      innerBoxBg, glassBorder);
                },
              ),
            ],
          ),
        );
      },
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

  Widget _buildBranchListRow(QueryDocumentSnapshot doc, Color primary,
      bool isDark, Color innerBoxBg, Color glassBorder) {
    final theme = Theme.of(context);
    final data = _branchDocData(doc.data());
    final name = data['name'] ?? 'Unnamed';
    final isOpen = data['isOpen'] ?? false;
    final city = (data['address'] as Map?)?['city'] ?? 'Unknown';
    final estimatedTime = (data['estimatedTime'] ?? 25).toString();
    final logoUrl = data['logoUrl'] as String? ?? '';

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
                    color: primary.withOpacity(0.1),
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
                      const SizedBox(height: 2),
                      Text(city,
                          style:
                              TextStyle(fontSize: 12, color: theme.hintColor)),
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
                activeColor: Colors.green,
                inactiveThumbColor: Colors.red,
              ),
            ),
          ),

          // Orders / Wait Time / Capacity
          Expanded(
            flex: 4,
            child: StreamBuilder<int>(
                stream: _metricsService.getActiveOrdersCount(doc.id),
                builder: (context, ordersSnap) {
                  final activeOrders = ordersSnap.data ?? 0;
                  final int maxCapacity =
                      (data['maxCapacity'] as num?)?.toInt() ?? 50;
                  final capacity = (activeOrders / maxCapacity * 100)
                      .clamp(0.0, 100.0)
                      .toInt();

                  return Row(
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
                                  backgroundColor: isDark
                                      ? Colors.white10
                                      : Colors.grey[200],
                                  valueColor: AlwaysStoppedAnimation(
                                      capacity > 80
                                          ? Colors.red
                                          : Colors.green),
                                  minHeight: 6,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text('$capacity%',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: capacity > 80
                                        ? Colors.red
                                        : Colors.green)),
                          ],
                        ),
                      ),
                    ],
                  );
                }),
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
                _buildSmallIconButton(Icons.delete_outline,
                    () => _deleteBranch(doc.id), isDark, glassBorder,
                    color: Colors.red),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ✅ Original Grid View Implementation
  Widget _buildBranchGrid(
      Color primary,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      List<String> userBranchIds) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('Branch')
          .orderBy(_sortBy == 'city' ? 'address.city' : _sortBy)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator(color: primary));
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
              child: Text('No branches found',
                  style: TextStyle(color: Theme.of(context).hintColor)));
        }

        final branches = snapshot.data!.docs.where((doc) {
          final data = _branchDocData(doc.data());
          final name = data['name']?.toString().toLowerCase() ?? '';
          final city =
              (data['address'] as Map?)?['city']?.toString().toLowerCase() ??
                  '';
          final id = doc.id.toLowerCase();
          final status = (data['isOpen'] ?? false) ? 'Open' : 'Closed';

          bool hasAccess =
              userBranchIds.isEmpty || userBranchIds.contains(doc.id);
          if (!hasAccess) return false;

          final matchesSearch = name.contains(_searchQuery) ||
              city.contains(_searchQuery) ||
              id.contains(_searchQuery);
          final matchesStatus =
              _statusFilter == 'All' || status == _statusFilter;
          final matchesCity =
              _cityFilter == 'All' || city.contains(_cityFilter.toLowerCase());

          return matchesSearch && matchesStatus && matchesCity;
        }).toList();

        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: 24,
            mainAxisSpacing: 24,
            childAspectRatio: 1.05,
          ),
          itemCount: branches.length + 1,
          itemBuilder: (context, index) {
            if (index == branches.length) {
              return _buildAddBranchPlaceholder(
                  primary, isDark, cardBg, glassBorder, premiumShadow);
            }
            final doc = branches[index];
            return _buildBranchCard(doc, index, primary, isDark, cardBg,
                glassBorder, premiumShadow);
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
      List<BoxShadow> premiumShadow) {
    final theme = Theme.of(context);
    final data = _branchDocData(doc.data());
    final name = data['name'] ?? 'Unnamed';
    final isOpen = data['isOpen'] ?? false;
    final city = (data['address'] as Map?)?['city'] ?? 'Unknown';
    final estimatedTime = (data['estimatedTime'] ?? 25).toString();
    final logoUrl = data['logoUrl'] as String? ?? '';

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
            padding: const EdgeInsets.all(24),
            child: Row(
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: logoUrl.isNotEmpty
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Image.network(logoUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (c, e, s) => Icon(Icons.business,
                                  color: primary, size: 28)),
                        )
                      : Icon(Icons.business, color: primary, size: 28),
                ),
                const SizedBox(width: 16),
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
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.5),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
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
                    ],
                  ),
                ),
                Switch(
                  value: isOpen,
                  onChanged: _statusUpdatingBranchIds.contains(doc.id)
                      ? null
                      : (val) => _toggleBranchStatus(doc.id, val),
                  activeColor: Colors.green,
                  inactiveThumbColor: Colors.red,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: glassBorder),
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(24),
              child: StreamBuilder<int>(
                  stream: _metricsService.getActiveOrdersCount(doc.id),
                  builder: (context, ordersSnap) {
                    final activeOrders = ordersSnap.data ?? 0;
                    final int maxCapacity =
                        (data['maxCapacity'] as num?)?.toInt() ?? 50;
                    final capacity = (activeOrders / maxCapacity * 100)
                        .clamp(0.0, 100.0)
                        .toInt();

                    return Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _buildMiniStat('Active Orders',
                                activeOrders.toString(), primary),
                            _buildMiniStat('Wait Time', '${estimatedTime}m',
                                Colors.orange),
                            StreamBuilder<int>(
                              stream: _metricsService.getRiderCount(doc.id),
                              builder: (context, riderSnap) => _buildMiniStat(
                                  'Fleet',
                                  (riderSnap.data ?? 0).toString(),
                                  Colors.blue),
                            ),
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
                                    color: capacity > 80
                                        ? Colors.red
                                        : Colors.green)),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          height: 8,
                          width: double.infinity,
                          decoration: BoxDecoration(
                              color: isDark ? Colors.white10 : Colors.grey[200],
                              borderRadius: BorderRadius.circular(4)),
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: capacity / 100,
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: capacity > 80
                                      ? [Colors.red, Colors.redAccent]
                                      : [primary, primary.withOpacity(0.7)],
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isDark ? Colors.white.withOpacity(0.02) : Colors.grey[50],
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
                _buildSmallIconButton(Icons.delete_outline,
                    () => _deleteBranch(doc.id), isDark, glassBorder,
                    color: Colors.red),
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
        const SizedBox(height: 6),
        Text(value,
            style: TextStyle(
                fontSize: 22,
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
        padding: const EdgeInsets.symmetric(vertical: 12),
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
        padding: const EdgeInsets.all(12),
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
              color: primary.withOpacity(0.3),
              width: 2,
              style: BorderStyle.solid),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: primary.withOpacity(0.1), shape: BoxShape.circle),
              child: Icon(Icons.add_location_alt, color: primary, size: 32),
            ),
            const SizedBox(height: 20),
            const Text('Add New Branch',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
            const SizedBox(height: 8),
            Text('Configure a new logistics hub',
                style: TextStyle(
                    fontSize: 12, color: Theme.of(context).hintColor)),
          ],
        ),
      ),
    );
  }

  // ✅ Fixed the layout gaps by using a fixed height for both panels and making the anomaly list scrollable
  Widget _buildActivityAndMap(
      TextTheme textTheme,
      Color primary,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow) {
    return SizedBox(
      height: 450, // Fixed height prevents awkward stretching and gaps
      child: Row(
        crossAxisAlignment: CrossAxisAlignment
            .stretch, // Ensures both boxes are exactly 450px tall
        children: [
          Expanded(
            flex: 2,
            child: _buildOperationalAnomalies(textTheme, primary, isDark,
                cardBg, innerBoxBg, glassBorder, premiumShadow),
          ),
          const SizedBox(width: 32),
          Expanded(
            flex: 1,
            child: _buildNetworkMap(
                textTheme, primary, isDark, cardBg, glassBorder, premiumShadow),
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
      List<BoxShadow> premiumShadow) {
    return Container(
      padding: const EdgeInsets.all(32),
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
                  color: Colors.red.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text('LAST 24 HOURS',
                    style: TextStyle(
                        fontSize: 10,
                        color: Colors.red,
                        fontWeight: FontWeight.w900)),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .where('timestamp',
                      isGreaterThanOrEqualTo: Timestamp.fromDate(
                          TimeUtils.nowQatar()
                              .subtract(const Duration(hours: 24))))
                  .snapshots(),
              builder: (context, snapshot) {
                final orders = snapshot.data?.docs ?? [];
                final anomalies = orders.where((doc) {
                  final data = _branchDocData(doc.data());
                  final status = data['status']?.toString() ?? '';
                  if (AppConstants.isTerminalStatus(status)) return false;

                  final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
                  if (timestamp == null) return false;

                  final duration = TimeUtils.nowQatar().difference(timestamp);
                  return duration.inMinutes >
                      30; // 30 min threshold for anomaly
                }).toList();

                if (anomalies.isEmpty) {
                  return ListView(
                    children: [
                      _buildAnomalyItem(
                          'System Normal',
                          'All logistics hubs operating within optimal parameters.',
                          'Now',
                          Colors.green,
                          isDark,
                          innerBoxBg,
                          glassBorder),
                    ],
                  );
                }

                // ✅ Guaranteed scrollable list format below the heading
                return ListView.builder(
                  itemCount: anomalies.length,
                  itemBuilder: (context, index) {
                    final data = _branchDocData(anomalies[index].data());
                    final orderId =
                        anomalies[index].id.substring(0, 8).toUpperCase();
                    final timestamp =
                        (data['timestamp'] as Timestamp?)?.toDate();
                    if (timestamp == null) return const SizedBox.shrink();
                    final duration =
                        TimeUtils.nowQatar().difference(timestamp).inMinutes;

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: _buildAnomalyItem(
                          'Delayed Order: #$orderId',
                          'Order has been active for $duration minutes. Check branch preparation capacity.',
                          DateFormat('HH:mm').format(timestamp),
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
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        crossAxisAlignment:
            CrossAxisAlignment.start, // ✅ Fixes the "messed up" icon alignment!
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
                color: borderColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12)),
            child: Icon(
                borderColor == Colors.red
                    ? Icons.warning_amber_rounded
                    : Icons.verified_user,
                color: borderColor,
                size: 20),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 15,
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.w900)),
                const SizedBox(height: 4),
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

  Widget _buildNetworkMap(TextTheme textTheme, Color primary, bool isDark,
      Color cardBg, Color glassBorder, List<BoxShadow> premiumShadow) {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('NETWORK MAP',
              style: textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w900, letterSpacing: 1)),
          const SizedBox(height: 24),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color:
                    isDark ? Colors.white.withOpacity(0.02) : Colors.grey[100],
                borderRadius: BorderRadius.circular(20),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance
                        .collection('Branch')
                        .snapshots(),
                    builder: (context, snapshot) {
                      final branches = snapshot.data?.docs ?? [];
                      final markers = branches
                          .map((doc) {
                            final data = _branchDocData(doc.data());
                            final geo = (data['address']
                                as Map?)?['geolocation'] as GeoPoint?;
                            if (geo == null) return null;
                            return Marker(
                              width: 40,
                              height: 40,
                              point: LatLng(geo.latitude, geo.longitude),
                              child: Tooltip(
                                message: data['name'] ?? 'Branch',
                                child: Icon(Icons.location_on,
                                    color: primary, size: 30),
                              ),
                            );
                          })
                          .whereType<Marker>()
                          .toList();

                      LatLng center =
                          const LatLng(25.276987, 51.520008); // Doha default
                      if (markers.isNotEmpty) {
                        double lat = 0, lng = 0;
                        for (var m in markers) {
                          lat += m.point.latitude;
                          lng += m.point.longitude;
                        }
                        center =
                            LatLng(lat / markers.length, lng / markers.length);
                      }

                      return Stack(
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
                              ),
                              MarkerLayer(markers: markers),
                            ],
                          ),
                          Positioned(
                            bottom: 16,
                            left: 16,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: cardBg.withOpacity(0.8),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: glassBorder),
                              ),
                              child: const Text('LIVE DEPLOYMENT VIEW',
                                  style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w900,
                                      color: Colors.grey,
                                      letterSpacing: 1)),
                            ),
                          ),
                        ],
                      );
                    }),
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
      await RestaurantStatusService.setBranchOpenStatus(
        branchId: id,
        isOpen: val,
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

  void _deleteBranch(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Branch'),
        content: const Text('Are you sure you want to delete this branch?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirmed == true) {
      FirebaseFirestore.instance.collection('Branch').doc(id).delete();
    }
  }
}
