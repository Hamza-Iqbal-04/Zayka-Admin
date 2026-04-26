import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../utils/responsive_helper.dart';
import '../management/BranchManagement.dart'; // For BranchDialog
import '../../services/branch_metrics_service.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/BranchFilterService.dart';
import '../analytics/AnalyticsScreen.dart';
import 'analytics_screen_large.dart';
import 'package:provider/provider.dart';
import '../../constants.dart';
import '../../Widgets/ExportReportDialog.dart';
import '../../utils/currency_formatter.dart';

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
  final BranchMetricsService _metricsService = BranchMetricsService();

  // Industrial Grade Palette Getters
  Color get appPrimary => Theme.of(context).colorScheme.primary;
  Color get appBackground => Theme.of(context).scaffoldBackgroundColor;
  Color get appSurface => Theme.of(context).cardColor;
  Color get appText =>
      Theme.of(context).textTheme.bodyLarge?.color ??
      (Theme.of(context).brightness == Brightness.dark
          ? Colors.white
          : Colors.black87);
  Color get appTextVariant =>
      Theme.of(context).textTheme.bodySmall?.color?.withOpacity(0.6) ??
      Colors.grey;
  Color get appBorder => Theme.of(context).dividerColor;
  Color get appTertiary => Colors.orange;
  Color get appError => Colors.red;

  // Palette will be dynamic inside build()

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final isDark = theme.brightness == Brightness.dark;
    final primaryColor =
        isDark ? theme.colorScheme.primary : theme.primaryColor;

    return Scaffold(
      backgroundColor: appBackground,
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(textTheme, primaryColor),
            const SizedBox(height: 40),
            _buildFilterBar(primaryColor),
            const SizedBox(height: 24),
            Consumer<UserScopeService>(
              builder: (context, userScope, _) {
                return _buildBranchGrid(primaryColor, userScope.branchIds);
              },
            ),
            const SizedBox(height: 48),
            _buildActivityAndMap(textTheme),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () =>
            showDialog(context: context, builder: (_) => const BranchDialog()),
        label:
            Text('New Branch', style: TextStyle(fontWeight: FontWeight.bold)),
        icon: Icon(Icons.add_location),
        backgroundColor: appPrimary,
      ),
    );
  }

  Widget _buildHeader(TextTheme textTheme, Color primaryColor) {
    return Consumer<UserScopeService>(
      builder: (context, userScope, _) {
        final theme = Theme.of(context);
        final isDark = theme.brightness == Brightness.dark;
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'BRANCH MANAGEMENT',
                  style: textTheme.headlineLarge?.copyWith(
                    fontWeight: FontWeight.w900,
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    letterSpacing: -1,
                    fontSize: 36,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Operational control of regional logistics hubs.',
                  style: textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.color
                          ?.withOpacity(0.6),
                      fontWeight: FontWeight.w500),
                ),
              ],
            ),
            const SizedBox(width: 24),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                reverse: true,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    StreamBuilder<int>(
                      stream: _metricsService.getActiveBranchesCount(),
                      builder: (context, snap) => _buildKPI(
                          'Active Branches',
                          (snap.data ?? 0).toString(),
                          '+0%',
                          primaryColor,
                          Icons.store_mall_directory_outlined),
                    ),
                    const SizedBox(width: 12),
                    StreamBuilder<double>(
                      stream:
                          _metricsService.getTodayVolume(userScope.branchIds),
                      builder: (context, snap) => _buildKPI(
                          'Today Volume',
                          CurrencyFormatter.format((snap.data ?? 0)),
                          'Live',
                          primaryColor,
                          Icons.bar_chart_rounded),
                    ),
                    const SizedBox(width: 12),
                    StreamBuilder<String>(
                      stream: _metricsService
                          .getTodayAvgDeliveryTime(userScope.branchIds),
                      builder: (context, snap) => _buildKPI(
                          'Avg Delivery',
                          snap.data ?? '--',
                          'Static',
                          appTertiary,
                          Icons.timer_outlined),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: () {
                        ExportReportDialog.show(context, preSelectedSections: {
                          'revenue_by_branch',
                          'sales_summary',
                        });
                      },
                      icon: Icon(Icons.download_rounded, size: 16),
                      label: Text('Export Report',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isDark ? primaryColor : Colors.white,
                        foregroundColor: isDark ? Colors.white : primaryColor,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 20),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                              color:
                                  primaryColor.withOpacity(isDark ? 1 : 0.5)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildKPI(String label, String value, String change, Color accentColor,
      IconData icon) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(minWidth: 170),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withOpacity(0.02)
            : Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.02),
              blurRadius: 10,
              offset: const Offset(0, 4)),
        ],
      ),
      child: Stack(
        children: [
          Positioned(
            top: -5,
            right: -5,
            child: Icon(
              icon,
              color: accentColor.withOpacity(isDark ? 0.18 : 0.05),
              size: 40,
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label.toUpperCase(),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: appTextVariant,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: accentColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      change,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: accentColor,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar(Color primaryColor) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(Icons.search, color: appTextVariant, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              onChanged: (val) =>
                  setState(() => _searchQuery = val.toLowerCase()),
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Filter by branch name, ID or city...',
                hintStyle: TextStyle(color: appTextVariant.withOpacity(0.5)),
                border: InputBorder.none,
                isDense: true,
              ),
            ),
          ),
          _buildDropdown('Status: $_statusFilter', ['All', 'Open', 'Closed'],
              (val) => setState(() => _statusFilter = val!)),
          const SizedBox(width: 12),
          StreamBuilder<List<String>>(
            stream: _metricsService.getUniqueCities(),
            builder: (context, snap) {
              final cities = snap.data ?? ['All'];
              return _buildDropdown('City: $_cityFilter', cities,
                  (val) => setState(() => _cityFilter = val!));
            },
          ),
          const SizedBox(width: 12),
          _buildActionButton('Advanced', Icons.filter_list, () {
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Advanced filters coming soon!')));
          }),
        ],
      ),
    );
  }

  Widget _buildDropdown(
      String label, List<String> items, ValueChanged<String?> onChanged) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.05)
            : Colors.grey[50],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: items.contains(label.split(': ').last)
              ? label.split(': ').last
              : items.first,
          dropdownColor: Theme.of(context).cardColor,
          icon: Icon(Icons.keyboard_arrow_down,
              color: Theme.of(context).hintColor, size: 18),
          style: TextStyle(
              color: Theme.of(context).textTheme.bodyLarge?.color,
              fontSize: 12,
              fontWeight: FontWeight.bold),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          items: items.map((String value) {
            return DropdownMenuItem<String>(
              value: value,
              child: Text(value),
            );
          }).toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildActionButton(String label, IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withOpacity(0.05)
              : Colors.grey[100],
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 16, color: Theme.of(context).textTheme.bodyLarge?.color),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).textTheme.bodyLarge?.color)),
          ],
        ),
      ),
    );
  }

  Widget _buildBranchGrid(Color primaryColor, List<String> userBranchIds) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('Branch')
          .orderBy('name')
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator(color: primaryColor));
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
              child:
                  Text('No branches found', style: TextStyle(color: appText)));
        }

        final branches = snapshot.data!.docs.where((doc) {
          final data = doc.data() as Map<String, dynamic>;
          final name = data['name']?.toString().toLowerCase() ?? '';
          final city =
              (data['address'] as Map?)?['city']?.toString().toLowerCase() ??
                  '';
          final id = doc.id.toLowerCase();
          final status = (data['isOpen'] ?? false) ? 'Open' : 'Closed';

          // User Access Filter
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
            childAspectRatio: 1.1,
          ),
          itemCount: branches.length + 1,
          itemBuilder: (context, index) {
            if (index == branches.length) {
              return _buildAddBranchPlaceholder();
            }
            final doc = branches[index];
            return _buildBranchCard(doc, index, primaryColor);
          },
        );
      },
    );
  }

  Widget _buildBranchCard(
      QueryDocumentSnapshot doc, int index, Color primaryColor) {
    final data = doc.data() as Map<String, dynamic>;
    final name = data['name'] ?? 'Unnamed';
    final isOpen = data['isOpen'] ?? false;
    final city = (data['address'] as Map?)?['city'] ?? 'Unknown';
    final estimatedTime = (data['estimatedTime'] ?? 25).toString();

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.03),
              blurRadius: 15,
              offset: const Offset(0, 5)),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: (isOpen ? Colors.green : appError)
                                  .withOpacity(0.1),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              isOpen ? 'OPEN' : 'CLOSED',
                              style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                  color: isOpen ? Colors.green : appError),
                            ),
                          ),
                          if (data['isCentralKitchen'] == true) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: appPrimary.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.factory, size: 10, color: appPrimary),
                                  const SizedBox(width: 3),
                                  Text(
                                    'CENTRAL KITCHEN',
                                    style: TextStyle(
                                        fontSize: 8,
                                        fontWeight: FontWeight.w900,
                                        color: appPrimary),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.location_on,
                              size: 12, color: appTextVariant),
                          const SizedBox(width: 4),
                          Text(city,
                              style: TextStyle(
                                  fontSize: 12, color: appTextVariant)),
                        ],
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: isOpen,
                  onChanged: (val) => _toggleBranchStatus(doc.id, val),
                  activeColor: appPrimary,
                  activeTrackColor: appPrimary.withOpacity(0.3),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          // Branch Stats Section
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(20),
              child: StreamBuilder<int>(
                  stream: _metricsService.getActiveOrdersCount(doc.id),
                  builder: (context, ordersSnap) {
                    final activeOrders = ordersSnap.data ?? 0;
                    // Use branch-specific max capacity from Firestore, default 50
                    final int maxCapacity =
                        (data['maxCapacity'] as num?)?.toInt() ?? 50;
                    final capacity = (activeOrders / maxCapacity * 100)
                        .clamp(0, 100)
                        .toInt();

                    return Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _buildMiniStat('Active Orders',
                                activeOrders.toString(), primaryColor),
                            _buildMiniStat(
                                'Avg Delivery',
                                '${estimatedTime}m',
                                Theme.of(context).textTheme.bodyLarge?.color ??
                                    Colors.white),
                            StreamBuilder<int>(
                              stream: _metricsService.getRiderCount(doc.id),
                              builder: (context, riderSnap) => _buildMiniStat(
                                  'Riders',
                                  (riderSnap.data ?? 0).toString(),
                                  Theme.of(context)
                                          .textTheme
                                          .bodyLarge
                                          ?.color ??
                                      Colors.white),
                            ),
                          ],
                        ),
                        const Spacer(),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('Hub Load Capacity',
                                style: TextStyle(
                                    fontSize: 12, color: appTextVariant)),
                            Text('$capacity%',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: capacity > 90
                                        ? appError
                                        : Colors.green)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Container(
                          height: 6,
                          width: double.infinity,
                          decoration: BoxDecoration(
                              color: Theme.of(context).dividerColor,
                              borderRadius: BorderRadius.circular(3)),
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: capacity / 100,
                            child: Container(
                              decoration: BoxDecoration(
                                color: capacity > 90 ? appError : Colors.green,
                                borderRadius: BorderRadius.circular(3),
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
            child: Row(
              children: [
                Expanded(
                  child: _buildSmallButton(
                      'View Dashboard', () => _navigateToDashboard(doc.id)),
                ),
                const SizedBox(width: 8),
                _buildSmallIconButton(Icons.settings, () => _editBranch(doc)),
                const SizedBox(width: 8),
                _buildSmallIconButton(Icons.delete, () => _deleteBranch(doc.id),
                    color: appError.withOpacity(0.6)),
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
                fontWeight: FontWeight.bold,
                color: appTextVariant)),
        const SizedBox(height: 4),
        Text(value,
            style: TextStyle(
                fontSize: 20, fontWeight: FontWeight.bold, color: valueColor)),
      ],
    );
  }

  Widget _buildSmallButton(String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Theme.of(context).dividerColor)),
        child: Text(label,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).textTheme.bodyLarge?.color)),
      ),
    );
  }

  Widget _buildSmallIconButton(IconData icon, VoidCallback onTap,
      {Color? color}) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Theme.of(context).dividerColor)),
        child: Icon(icon, size: 14, color: color ?? appTextVariant),
      ),
    );
  }

  Widget _buildAddBranchPlaceholder() {
    return InkWell(
      onTap: () =>
          showDialog(context: context, builder: (_) => const BranchDialog()),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: Theme.of(context).dividerColor,
              width: 2,
              style: BorderStyle.solid),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? Colors.white.withOpacity(0.05)
                      : Colors.grey[100],
                  shape: BoxShape.circle),
              child: Icon(Icons.add_location, color: appPrimary, size: 24),
            ),
            const SizedBox(height: 16),
            Text('Create New Branch',
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).textTheme.bodyLarge?.color)),
            const SizedBox(height: 4),
            Text('Configure a new regional logistics hub',
                style: TextStyle(fontSize: 10, color: appTextVariant)),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityAndMap(TextTheme textTheme) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 2,
          child: _buildOperationalAnomalies(textTheme),
        ),
        const SizedBox(width: 32),
        Expanded(
          flex: 1,
          child: _buildNetworkMap(textTheme),
        ),
      ],
    );
  }

  Widget _buildOperationalAnomalies(TextTheme textTheme) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Operational Anomalies',
                  style: textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).textTheme.bodyLarge?.color)),
              Text('Last 24 Hours',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(context).hintColor)),
            ],
          ),
          const SizedBox(height: 24),
          StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .where('timestamp',
                    isGreaterThanOrEqualTo:
                        DateTime.now().subtract(const Duration(hours: 24)))
                .snapshots(),
            builder: (context, snapshot) {
              final orders = snapshot.data?.docs ?? [];
              final anomalies = orders.where((doc) {
                final data = doc.data() as Map<String, dynamic>;
                final status = data['status']?.toString() ?? '';
                if (AppConstants.isTerminalStatus(status)) return false;

                final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
                if (timestamp == null) return false;

                final duration = DateTime.now().difference(timestamp);
                return duration.inMinutes > 30; // 30 min threshold for anomaly
              }).toList();

              if (anomalies.isEmpty) {
                return _buildAnomalyItem(
                  'System Normal',
                  'All logistics hubs operating within optimal parameters.',
                  'Now',
                  Colors.green,
                );
              }

              return Column(
                children: anomalies.take(3).map((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final orderId = doc.id.substring(0, 8).toUpperCase();
                  final timestamp = (data['timestamp'] as Timestamp).toDate();
                  final duration =
                      DateTime.now().difference(timestamp).inMinutes;

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: _buildAnomalyItem(
                      'Delayed Order: #$orderId',
                      'Order has been active for $duration minutes. Check branch preparation capacity.',
                      DateFormat('HH:mm').format(timestamp),
                      appError,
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

  Widget _buildAnomalyItem(
      String title, String desc, String time, Color borderColor) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.05)
            : Colors.grey[50],
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: borderColor, width: 4)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: borderColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8)),
            child: Icon(
                borderColor == appError ? Icons.warning : Icons.electric_bolt,
                color: borderColor,
                size: 20),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).textTheme.bodyLarge?.color)),
                Text(desc,
                    style: TextStyle(
                        fontSize: 12, color: Theme.of(context).hintColor)),
              ],
            ),
          ),
          Text(time,
              style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).hintColor)),
        ],
      ),
    );
  }

  Widget _buildNetworkMap(TextTheme textTheme) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Network Map',
              style: textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).textTheme.bodyLarge?.color)),
          const SizedBox(height: 16),
          Container(
            height: 300,
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? Colors.white.withOpacity(0.02)
                  : Colors.grey[100],
              borderRadius: BorderRadius.circular(12),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: StreamBuilder<QuerySnapshot>(
                  stream: FirebaseFirestore.instance
                      .collection('Branch')
                      .snapshots(),
                  builder: (context, snapshot) {
                    final branches = snapshot.data?.docs ?? [];
                    final markers = branches
                        .map((doc) {
                          final data = doc.data() as Map<String, dynamic>;
                          final geo = (data['address'] as Map?)?['geolocation']
                              as GeoPoint?;
                          if (geo == null) return null;
                          return Marker(
                            width: 40,
                            height: 40,
                            point: LatLng(geo.latitude, geo.longitude),
                            child: Tooltip(
                              message: data['name'] ?? 'Branch',
                              child: Icon(Icons.location_on,
                                  color: appPrimary, size: 30),
                            ),
                          );
                        })
                        .whereType<Marker>()
                        .toList();

                    // Find center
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
                        const Positioned(
                          bottom: 12,
                          left: 12,
                          child: Text('LIVE DEPLOYMENT VIEW',
                              style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.grey,
                                  letterSpacing: 1)),
                        ),
                      ],
                    );
                  }),
            ),
          ),
        ],
      ),
    );
  }

  // Functional Methods
  void _navigateToDashboard(String branchId) {
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    branchFilter.selectBranch(branchId);

    if (ResponsiveHelper.isDesktop(context)) {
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

  // Functional Methods
  void _toggleBranchStatus(String id, bool val) {
    FirebaseFirestore.instance
        .collection('Branch')
        .doc(id)
        .update({'isOpen': val});
  }

  void _editBranch(QueryDocumentSnapshot doc) {
    showDialog(
      context: context,
      builder: (_) => BranchDialog(
          docId: doc.id, initialData: doc.data() as Map<String, dynamic>),
    );
  }

  void _deleteBranch(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete Branch'),
        content: Text('Are you sure you want to delete this branch?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('Delete', style: TextStyle(color: appError))),
        ],
      ),
    );
    if (confirmed == true) {
      FirebaseFirestore.instance.collection('Branch').doc(id).delete();
    }
  }
}
