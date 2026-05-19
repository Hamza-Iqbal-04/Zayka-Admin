import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../main.dart'; // Imports UserScopeService
import '../../constants.dart'; // For OrderNumberHelper
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/PrintingService.dart';
import '../../utils/web_download.dart';
import '../../utils/order_address_formatter.dart';
import '../../utils/responsive_helper.dart';
import 'dart:convert';
import '../../services/core/global_search_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';

Map<String, dynamic> _safeOrderHistoryData(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return <String, dynamic>{};
}

List<Map<String, dynamic>> _safeOrderHistoryItems(dynamic value) {
  if (value is! Iterable) return <Map<String, dynamic>>[];
  return value
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList();
}

String? _firstNonEmptyString(dynamic value) {
  if (value is Iterable) {
    for (final entry in value) {
      final text = entry?.toString().trim() ?? '';
      if (text.isNotEmpty) return text;
    }
  }
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

class OrderHistoryScreen extends StatefulWidget {
  const OrderHistoryScreen({super.key});

  static final GlobalKey<_OrderHistoryScreenState> globalKey =
      GlobalKey<_OrderHistoryScreenState>();

  @override
  State<OrderHistoryScreen> createState() => _OrderHistoryScreenState();
}

class _OrderHistoryScreenState extends State<OrderHistoryScreen> {
  final int _ordersPerPage = 10;
  List<DocumentSnapshot> _orders = [];
  List<DocumentSnapshot> _allFetchedOrders = [];
  bool _isLoading = false;
  bool _hasMore = true;
  String _errorMessage = '';

  // State for date filtering
  DateTime? _startDate;
  DateTime? _endDate;
  String _searchQuery = '';
  String _globalSearchQuery = '';
  String _orderTypeFilter = 'All'; // New filter
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchOrders();
    });
  }

  void _resetAndFetchOrders() {
    setState(() {
      _orders = [];
      _allFetchedOrders = [];
      _hasMore = true;
    });
    _fetchOrders();
  }

  Future<void> _fetchOrders() async {
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = '';
    });

    try {
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final collection = FirebaseFirestore.instance.collection('Orders');

      // 1. Branch Filtering
      final selectedId = branchFilter.selectedBranchId;
      final filterBranchIds = selectedId != null && selectedId.trim().isNotEmpty
          ? <String>[selectedId.trim()]
          : BranchQuerySnapshotHelper.normalizeBranchIds(userScope.branchIds);
      if (selectedId != null) {
        // handled by branch-safe query helper below
      } else if (filterBranchIds.isNotEmpty) {
        // handled by branch-safe query helper below
      } else if (!userScope.isSuperAdmin && !userScope.isDevAdmin) {
        // If not a super admin and no branchIds are associated,
        // then the user should not see any orders.
        setState(() {
          _isLoading = false;
          _hasMore = false;
        });
        return;
      }

      Query<Map<String, dynamic>> query =
          collection.orderBy('timestamp', descending: true);

      if (_startDate != null) {
        query = query.where('timestamp', isGreaterThanOrEqualTo: _startDate);
      }

      if (_endDate != null) {
        final inclusiveEndDate = DateTime(
            _endDate!.year, _endDate!.month, _endDate!.day, 23, 59, 59);
        query = query.where('timestamp', isLessThanOrEqualTo: inclusiveEndDate);
      }

      final docs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: query.limit(1500),
        branchIds: filterBranchIds,
        isSuperAdmin:
            filterBranchIds.isEmpty && (userScope.isSuperAdmin || userScope.isDevAdmin),
        sort: _sortOrderDocsDesc,
        operation: 'OrderHistory.fetchOrders',
      );

      _allFetchedOrders = docs
          .where(_matchesOrderFilters)
          .take(1500)
          .cast<DocumentSnapshot>()
          .toList();
      final nextCount = (_orders.length + _ordersPerPage)
          .clamp(0, _allFetchedOrders.length)
          .toInt();
      if (mounted) {
        setState(() {
          _orders = _allFetchedOrders.take(nextCount).toList();
          _hasMore = _orders.length < _allFetchedOrders.length;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = "Error fetching orders: ${e.toString()}";
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
        _calculateMetrics();
      }
    }
  }

  double _totalSalesMTD = 0;
  double _avgOrderValue = 0;
  double _fulfillmentRate = 0;
  int _successfulDeliveries = 0;

  void _calculateMetrics() {
    final filtered = _allFilteredOrders;
    if (filtered.isEmpty) {
      setState(() {
        _totalSalesMTD = 0;
        _successfulDeliveries = 0;
        _avgOrderValue = 0;
        _fulfillmentRate = 0;
      });
      return;
    }

    double total = 0;
    int successfulCount = 0;

    // Define successful statuses
    final successStatuses = [
      AppConstants.statusDelivered,
      AppConstants.statusPaid,
      AppConstants.statusCollected,
    ];

    for (var doc in filtered) {
      final data = _safeOrderHistoryData(doc.data());
      final amount = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
      total += amount;

      final currentStatus = data['status']?.toString().toLowerCase() ?? '';
      if (successStatuses.any((s) => s.toLowerCase() == currentStatus)) {
        successfulCount++;
      }
    }

    setState(() {
      _totalSalesMTD = total;
      _successfulDeliveries = successfulCount;
      _avgOrderValue = filtered.isNotEmpty ? total / filtered.length : 0;
      _fulfillmentRate =
          filtered.isNotEmpty ? (successfulCount / filtered.length) * 100 : 0;
    });
  }

  List<DocumentSnapshot> get _filteredOrders {
    // Prefer global search query (from App Bar), fall back to local
    final query = _globalSearchQuery.isNotEmpty
        ? _globalSearchQuery
        : _searchQuery.toLowerCase();
    if (query.isEmpty) return _orders;

    return _orders.where(_searchMatchesOrder).toList();
  }

  List<DocumentSnapshot> get _allFilteredOrders {
    final query = _globalSearchQuery.isNotEmpty
        ? _globalSearchQuery
        : _searchQuery.toLowerCase();
    if (query.isEmpty) return _allFetchedOrders;
    return _allFetchedOrders.where(_searchMatchesOrder).toList();
  }

  bool _searchMatchesOrder(DocumentSnapshot doc) {
      final query = _globalSearchQuery.isNotEmpty
          ? _globalSearchQuery
          : _searchQuery.toLowerCase();
      final data = _safeOrderHistoryData(doc.data());
      final orderId = doc.id.toLowerCase();
      final customer = (data['customerName'] ?? '').toString().toLowerCase();
      final phone = (data['customerPhone'] ??
              data['phone'] ??
              data['customer']?['phone'] ??
              '')
          .toString()
          .toLowerCase();
      final address = OrderAddressFormatter.fromOrder(data).toLowerCase();
      final table = (data['tableName'] ?? data['tableId'] ?? '')
          .toString()
          .toLowerCase();
      final source = (data['Order_source'] ?? data['source'] ?? '')
          .toString()
          .toLowerCase();
      final external = (data['externalOrderId'] ??
              data['aggregatorOrderId'] ??
              data['aggregator']?['orderId'] ??
              '')
          .toString()
          .toLowerCase();
      final rider = (data['riderName'] ?? data['riderId'] ?? '')
          .toString()
          .toLowerCase();
      final payment = (data['paymentMethod'] ?? data['paymentStatus'] ?? '')
          .toString()
          .toLowerCase();
      final orderNum = OrderNumberHelper.getDisplayNumber(data, orderId: doc.id)
          .toLowerCase();

      return orderId.contains(query) ||
          customer.contains(query) ||
          phone.contains(query) ||
          address.contains(query) ||
          table.contains(query) ||
          source.contains(query) ||
          external.contains(query) ||
          rider.contains(query) ||
          payment.contains(query) ||
          orderNum.contains(query);
  }

  bool _matchesOrderFilters(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data();
    if (_statusFilter != 'All') {
      final status = (data['status'] ?? '').toString().toLowerCase();
      if (status != _statusFilter.toLowerCase()) return false;
    }
    if (_sourceFilter != 'All') {
      final source = (data['Order_source'] ?? data['source'] ?? '')
          .toString()
          .toUpperCase();
      if (source != _sourceFilter.toUpperCase()) return false;
    }
    if (_orderTypeFilter != 'All') {
      final normalizedType = AppConstants.normalizeOrderType(_orderTypeFilter);
      final type = (data['Order_type'] ?? data['orderType'] ?? '')
          .toString()
          .toLowerCase();
      if (type != normalizedType.toLowerCase()) return false;
    }
    return true;
  }

  int _sortOrderDocsDesc(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    return _orderTimestampMs(b.data()).compareTo(_orderTimestampMs(a.data()));
  }

  int _orderTimestampMs(Map<String, dynamic> data) {
    final value = data['timestamp'] ?? data['createdAt'] ?? data['created_at'];
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return 0;
  }

  Future<void> _selectDateRange(BuildContext context) async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2023),
      lastDate: DateTime.now(),
      initialDateRange: _startDate != null && _endDate != null
          ? DateTimeRange(start: _startDate!, end: _endDate!)
          : null,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
                  primary: Theme.of(context).colorScheme.primary,
                  onPrimary: Colors.white,
                  surface: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF303134)
                      : Colors.white,
                  onSurface: Theme.of(context).textTheme.bodyLarge?.color,
                ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      setState(() {
        _startDate = picked.start;
        _endDate = picked.end;
      });
      _resetAndFetchOrders();
    }
  }

  // State for advanced filtering
  String _statusFilter = 'All';
  String _sourceFilter = 'All';

  @override
  Widget build(BuildContext context) {
    // Wire up global search service
    _globalSearchQuery =
        context.watch<GlobalSearchService>().query.toLowerCase();
    final isLarge = ResponsiveHelper.isLargeWorkspace(context);

    if (isLarge) {
      return _buildZenithLayout();
    }

    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: theme.brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        centerTitle: true,
        iconTheme: IconThemeData(color: primary),
        title: Text(
          'Order History',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: primary,
            fontSize: 20,
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(
              _startDate != null ? Icons.filter_alt : Icons.filter_alt_outlined,
              color: primary,
            ),
            onPressed: () => _selectDateRange(context),
          ),
          if (_startDate != null)
            IconButton(
              icon: const Icon(Icons.clear, color: Colors.red),
              onPressed: () {
                setState(() {
                  _startDate = null;
                  _endDate = null;
                });
                _resetAndFetchOrders();
              },
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Column(
            children: [
              if (_startDate != null)
                Container(
                  width: double.infinity,
                  color: primary.withOpacity(0.05),
                  padding:
                      const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
                  child: Text(
                    'Filtering: ${DateFormat('MMM d').format(_startDate!)} - ${DateFormat('MMM d').format(_endDate!)}',
                    style:
                        TextStyle(color: primary, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                ),
              Expanded(
                child: _buildOrdersList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> selectDateRange(BuildContext ctx) => _selectDateRange(ctx);

  Widget _buildZenithLayout() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final screenWidth = MediaQuery.of(context).size.width;
    final isSmallZenith = screenWidth < 1200;

    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Container(
      color: theme.scaffoldBackgroundColor,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildKPIGrid(primary, isSmallZenith, isDark, cardBg, glassBorder),
            const SizedBox(height: 32),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Filter Sidebar
                SizedBox(
                  width: 280,
                  child:
                      _buildFilterSidebar(primary, isDark, cardBg, glassBorder),
                ),
                const SizedBox(width: 32),
                // Data Table Section
                Expanded(
                  child: _buildTransactionTable(
                      primary, isDark, cardBg, glassBorder),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildZenithHeader(Color primaryColor) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          ElevatedButton.icon(
            onPressed: () => _selectDateRange(context),
            icon: Icon(
              _startDate != null ? Icons.filter_alt : Icons.filter_alt_outlined,
              size: 18,
            ),
            label: Text(_startDate != null ? 'Change Date' : 'Filter Date'),
            style: ElevatedButton.styleFrom(
              backgroundColor: primaryColor.withOpacity(0.1),
              foregroundColor: primaryColor,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              textStyle: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          if (_startDate != null) ...[
            const SizedBox(width: 12),
            ElevatedButton.icon(
              onPressed: () {
                setState(() {
                  _startDate = null;
                  _endDate = null;
                });
                _resetAndFetchOrders();
              },
              icon: const Icon(Icons.clear, size: 18),
              label: const Text('Clear'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red.withOpacity(0.1),
                foregroundColor: Colors.red,
                elevation: 0,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                textStyle: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchBox(Color primaryColor) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.search,
            size: 20,
            color: _searchQuery.isNotEmpty
                ? theme.colorScheme.primary
                : theme.hintColor),
        const SizedBox(width: 12),
        SizedBox(
          width: 300,
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search orders...',
              hintStyle: TextStyle(fontSize: 13, color: theme.hintColor),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 15),
            ),
            onChanged: (val) {
              setState(() => _searchQuery = val);
            },
          ),
        ),
        if (_searchQuery.isNotEmpty)
          IconButton(
            icon: Icon(Icons.close, size: 16, color: theme.hintColor),
            onPressed: () {
              _searchController.clear();
              setState(() => _searchQuery = '');
            },
          ),
      ],
    );
  }

  Widget _buildKPIGrid(Color primary, bool isSmallZenith, bool isDark,
      Color cardBg, Color glassBorder) {
    return GridView.count(
      shrinkWrap: true,
      crossAxisCount: isSmallZenith ? 2 : 4,
      crossAxisSpacing: 16,
      mainAxisSpacing: 16,
      childAspectRatio: isSmallZenith ? 2.8 : 2.0,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        _buildKPICard('Total Sales', 'QAR ${_totalSalesMTD.toStringAsFixed(0)}',
            '', Icons.payments, primary, isDark, cardBg, glassBorder),
        _buildKPICard(
            'Avg Order Value',
            'QAR ${_avgOrderValue.toStringAsFixed(2)}',
            '',
            Icons.shopping_bag,
            Colors.orange,
            isDark,
            cardBg,
            glassBorder),
        _buildKPICard(
            'Fulfillment Rate',
            '${_fulfillmentRate.toStringAsFixed(1)}%',
            '',
            Icons.verified,
            primary,
            isDark,
            cardBg,
            glassBorder),
        _buildKPICard('Successful Orders', _successfulDeliveries.toString(), '',
            Icons.local_shipping, Colors.green, isDark, cardBg, glassBorder),
      ],
    );
  }

  Widget _buildKPICard(String label, String value, String trend, IconData icon,
      Color accent, bool isDark, Color cardBg, Color glassBorder) {
    final theme = Theme.of(context);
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
              Flexible(
                child: Text(label.toUpperCase(),
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: theme.hintColor,
                        letterSpacing: 1.2),
                    overflow: TextOverflow.ellipsis),
              ),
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
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value,
                    style: TextStyle(
                        fontSize: 24,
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
          ),
        ],
      ),
    );
  }

  Widget _buildFilterSidebar(
      Color primary, bool isDark, Color cardBg, Color glassBorder) {
    final theme = Theme.of(context);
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

    return Column(
      children: [
        Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: glassBorder),
            boxShadow: premiumShadow,
          ),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('ADVANCED FILTER',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5)),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _startDate = null;
                        _endDate = null;
                        _statusFilter = 'All';
                        _sourceFilter = 'All';
                        _orderTypeFilter = 'All';
                      });
                      _resetAndFetchOrders();
                    },
                    child: Text('RESET',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: primary,
                            letterSpacing: 1)),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _buildFilterLabel('Date Range'),
              _buildDateFilterToggle(primary, isDark, glassBorder),
              const SizedBox(height: 20),
              _buildFilterLabel('Order Type'),
              _buildFilterChips(
                  ['All', 'Delivery', 'Takeaway', 'Pickup', 'Dine-in'],
                  _orderTypeFilter, (val) {
                setState(() => _orderTypeFilter = val);
                _resetAndFetchOrders();
              }, primary, isDark, glassBorder),
              const SizedBox(height: 20),
              _buildFilterLabel('Branch Location'),
              Consumer<BranchFilterService>(builder: (context, filter, child) {
                final userScope =
                    Provider.of<UserScopeService>(context, listen: false);
                final branchIds = userScope.branchIds;
                final branchEntries = branchIds
                    .map((id) => MapEntry(id, filter.getBranchName(id)))
                    .toList();

                return _buildFilterDropdown(
                    ['All Branches', ...branchEntries.map((e) => e.value)],
                    filter.selectedBranchId == null
                        ? 'All Branches'
                        : filter.getBranchName(filter.selectedBranchId!),
                    (val) {
                  if (val == 'All Branches') {
                    filter.selectBranch(null);
                  } else {
                    final id =
                        branchEntries.firstWhere((e) => e.value == val).key;
                    filter.selectBranch(id);
                  }
                  _resetAndFetchOrders();
                }, isDark, glassBorder);
              }),
              const SizedBox(height: 20),
              _buildFilterLabel('Order Source'),
              _buildFilterChips(
                  ['All', 'App', 'Web', 'Talabat', 'Snoonu'], _sourceFilter,
                  (val) {
                setState(() => _sourceFilter = val);
                _resetAndFetchOrders();
              }, primary, isDark, glassBorder),
              const SizedBox(height: 20),
              _buildFilterLabel('Status Filter'),
              _buildFilterCheckboxGroup([
                'All',
                'Delivered',
                'Paid',
                'Collected',
                'Cancelled',
                'Refunded',
                'Pending'
              ], primary),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilterLabel(String label) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(label.toUpperCase(),
          style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              color: theme.hintColor,
              letterSpacing: 1.5)),
    );
  }

  Widget _buildDateFilterToggle(Color primary, bool isDark, Color glassBorder) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => _selectDateRange(context),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glassBorder)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _startDate == null
                  ? 'Last 30 Days'
                  : '${DateFormat('MMM d').format(_startDate!)} - ${DateFormat('MMM d').format(_endDate!)}',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: theme.textTheme.bodyLarge?.color),
            ),
            Icon(Icons.calendar_month, size: 16, color: primary),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterDropdown(List<String> items, String current,
      ValueChanged<String?> onChanged, bool isDark, Color glassBorder) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
          color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: glassBorder)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: items.contains(current) ? current : items.first,
          isExpanded: true,
          dropdownColor: isDark ? const Color(0xFF303134) : Colors.white,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: theme.textTheme.bodyLarge?.color,
              fontFamily: 'Inter'),
          items: items
              .map((e) => DropdownMenuItem(
                  value: e,
                  child: Text(e,
                      style:
                          TextStyle(color: theme.textTheme.bodyLarge?.color))))
              .toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildFilterChips(
      List<String> chips,
      String selected,
      ValueChanged<String> onSelect,
      Color primary,
      bool isDark,
      Color glassBorder) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: chips.map((c) {
        final isSelected = selected == c;
        return InkWell(
          onTap: () => onSelect(c),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isSelected
                  ? primary.withOpacity(0.1)
                  : (isDark
                      ? const Color(0xFF202124)
                      : const Color(0xFFF9FAFB)),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: isSelected ? primary.withOpacity(0.3) : glassBorder),
            ),
            child: Text(c,
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: isSelected ? primary : theme.hintColor)),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildFilterCheckboxGroup(List<String> statuses, Color primary) {
    final theme = Theme.of(context);
    return Column(
      children: statuses
          .map((s) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InkWell(
                  onTap: () {
                    setState(() => _statusFilter = s);
                    _resetAndFetchOrders();
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 20,
                        height: 20,
                        child: Checkbox(
                            value: _statusFilter == s,
                            onChanged: (v) {
                              if (v == true) {
                                setState(() => _statusFilter = s);
                                _resetAndFetchOrders();
                              }
                            },
                            activeColor: primary,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(6))),
                      ),
                      const SizedBox(width: 12),
                      Text(s,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: theme.textTheme.bodyLarge?.color)),
                    ],
                  ),
                ),
              ))
          .toList(),
    );
  }

  Widget _buildInsightTip(Color primary) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: primary.withValues(alpha: 0.1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, color: primary, size: 16),
              const SizedBox(width: 8),
              Text('INSIGHT TIP',
                  style: TextStyle(
                      color: primary,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1)),
            ],
          ),
          const SizedBox(height: 12),
          Text(
              'Orders from Talabat have increased by 14% this week. Consider adjusting stock levels at Downtown HQ.',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: theme.hintColor.withOpacity(0.7),
                  height: 1.5)),
        ],
      ),
    );
  }

  Widget _buildTransactionTable(
      Color primary, bool isDark, Color cardBg, Color glassBorder) {
    final theme = Theme.of(context);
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
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('TRANSACTION RECORDS',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        color: theme.textTheme.bodyLarge?.color)),
                Row(
                  children: [
                    _buildTableAction('EXPORT CSV', Icons.download,
                        onTap: _exportToCSV,
                        isDark: isDark,
                        glassBorder: glassBorder),
                    const SizedBox(width: 12),
                    _buildTableAction('PRINT ALL', Icons.print,
                        onTap: _printVisibleOrders,
                        isDark: isDark,
                        glassBorder: glassBorder),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          _buildTableHeader(isDark),
          const Divider(height: 1),
          if (_isLoading && _orders.isEmpty)
            const Padding(
                padding: EdgeInsets.all(100),
                child: CircularProgressIndicator())
          else if (_filteredOrders.isEmpty)
            const Padding(
                padding: EdgeInsets.all(100),
                child: Text('No transactions found.'))
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _filteredOrders.length,
              separatorBuilder: (context, index) =>
                  Divider(height: 1, color: glassBorder),
              itemBuilder: (context, index) {
                final doc = _filteredOrders[index];
                return _buildTransactionRow(_safeOrderHistoryData(doc.data()),
                    doc.id, primary, isDark);
              },
            ),
          const Divider(height: 1),
          _buildPaginationFooter(isDark),
        ],
      ),
    );
  }

  Widget _buildTableAction(String label, IconData icon,
      {VoidCallback? onTap, required bool isDark, required Color glassBorder}) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glassBorder)),
        child: Row(
          children: [
            Icon(icon, size: 14, color: theme.hintColor),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: theme.textTheme.bodyLarge?.color)),
          ],
        ),
      ),
    );
  }

  Color _getSourceColor(String source) {
    switch (source.toUpperCase()) {
      case 'APP':
        return const Color(0xFF8AB4F8);
      case 'TALABAT':
        return Colors.pink;
      case 'SNOONU':
        return Colors.orange;
      case 'WEB':
        return Colors.blue;
      default:
        return Colors.grey;
    }
  }

  Color _getStatusColor(String status) {
    switch (status.toLowerCase()) {
      case 'delivered':
      case 'paid':
      case 'collected':
        return Colors.green;
      case 'cancelled':
        return Colors.red;
      case 'refunded':
        return Colors.orange;
      case 'pending':
        return Colors.blue;
      default:
        return Colors.grey;
    }
  }

  Widget _buildTableHeader(bool isDark) {
    final theme = Theme.of(context);
    return Container(
      color: isDark
          ? const Color(0xFF202124).withOpacity(0.5)
          : const Color(0xFFF9FAFB),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Row(
        children: [
          _buildHeaderCell('Order ID', 1.5),
          _buildHeaderCell('Customer & Branch', 2.5),
          _buildHeaderCell('Timestamp', 2),
          _buildHeaderCell('Amount & Payment', 2),
          _buildHeaderCell('Source', 1),
          _buildHeaderCell('Status', 1.5),
        ],
      ),
    );
  }

  Widget _buildHeaderCell(String label, double flex) {
    final theme = Theme.of(context);
    return Expanded(
      flex: (flex * 10).toInt(),
      child: Text(label.toUpperCase(),
          style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: theme.hintColor,
              letterSpacing: 1)),
    );
  }

  Widget _buildTransactionRow(
      Map<String, dynamic> data, String id, Color primary, bool isDark) {
    final theme = Theme.of(context);
    final status = data['status']?.toString() ?? 'unknown';
    final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
    final totalAmount = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
    final source = data['Order_source'] ??
        (data['Order_type'] == 'delivery' ? 'APP' : 'POS');

    // Get branch name reliably
    final branchService = context.read<BranchFilterService>();
    final branchId = (data['branchIds'] as List?)?.first?.toString();
    final branch =
        branchId != null ? branchService.getBranchName(branchId) : 'N/A';

    final payment = AppConstants.getPaymentDisplayText(data['paymentMethod']);

    return InkWell(
      onTap: () => _printOrder(id),
      onSecondaryTap: () => _showDetails(context, id, data),
      hoverColor: primary.withOpacity(0.04),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Row(
          children: [
            Expanded(
              flex: 15,
              child: Text(
                OrderNumberHelper.getDisplayNumber(data, orderId: id),
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: theme.textTheme.bodyLarge?.color,
                  fontSize: 11,
                  fontFamily: 'Monospace',
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // Customer & Branch
            Expanded(
              flex: 25,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(data['customerName'] ?? 'N/A',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: theme.textTheme.bodyLarge?.color)),
                  Text(branch.toString().toUpperCase(),
                      style: TextStyle(
                          fontSize: 10,
                          color: theme.hintColor,
                          fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            // Timestamp
            Expanded(
              flex: 20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      timestamp != null
                          ? DateFormat('MMM d, yyyy').format(timestamp)
                          : 'N/A',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: theme.textTheme.bodyLarge?.color)),
                  Text(
                      timestamp != null
                          ? DateFormat('HH:mm').format(timestamp)
                          : '',
                      style: TextStyle(fontSize: 10, color: theme.hintColor)),
                ],
              ),
            ),
            // Amount
            Expanded(
              flex: 20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('QAR ${totalAmount.toStringAsFixed(2)}',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: theme.textTheme.bodyLarge?.color)),
                  Row(
                    children: [
                      Icon(Icons.credit_card, size: 10, color: theme.hintColor),
                      const SizedBox(width: 4),
                      Text(payment,
                          style:
                              TextStyle(fontSize: 10, color: theme.hintColor)),
                    ],
                  ),
                ],
              ),
            ),
            // Source
            Expanded(
              flex: 10,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color:
                        _getSourceColor(source).withOpacity(isDark ? 0.2 : 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(source.toString().toUpperCase(),
                      style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          color: _getSourceColor(source))),
                ),
              ),
            ),
            // Status
            Expanded(
              flex: 15,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color:
                      _getStatusColor(status).withOpacity(isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                            color: _getStatusColor(status),
                            shape: BoxShape.circle)),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(AppConstants.getStatusDisplayText(status),
                          style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w900,
                              color: _getStatusColor(status)),
                          overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _printOrder(String docId) async {
    final doc =
        await FirebaseFirestore.instance.collection('Orders').doc(docId).get();
    if (doc.exists && mounted) {
      await PrintingService.printReceipt(context, doc);
    }
  }

  Widget _buildPaginationFooter(bool isDark) {
    if (!_hasMore) return const SizedBox.shrink();
    final primary = Theme.of(context).colorScheme.primary;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 32),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF202124).withOpacity(0.3)
            : const Color(0xFFF9FAFB),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
      ),
      child: Center(
        child: _isLoading
            ? const CircularProgressIndicator(strokeWidth: 2)
            : TextButton.icon(
                onPressed: _fetchOrders,
                icon: const Icon(Icons.add_circle_outline, size: 18),
                label: const Text('LOAD MORE TRANSACTIONS',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1)),
                style: TextButton.styleFrom(foregroundColor: primary),
              ),
      ),
    );
  }

  void _exportToCSV() {
    if (_filteredOrders.isEmpty) return;

    // Industry-grade header — 18 columns
    final List<List<String>> rows = [
      [
        'Order Number',
        'Order ID',
        'Date',
        'Time',
        'Customer Name',
        'Customer Phone',
        'Branch',
        'Order Type',
        'Source',
        'Items Count',
        'Item Names',
        'Subtotal (QAR)',
        'Discount (QAR)',
        'Total (QAR)',
        'Payment Method',
        'Status',
        'Notes',
      ]
    ];

    final branchService = context.read<BranchFilterService>();

    // Helper: quote a value for safe CSV output
    String q(String value) {
      final escaped = value.replaceAll('"', '""');
      if (escaped.contains(',') ||
          escaped.contains('"') ||
          escaped.contains('\n')) {
        return '"$escaped"';
      }
      return escaped;
    }

    for (var doc in _filteredOrders) {
      final data = _safeOrderHistoryData(doc.data());
      final timestamp = (data['timestamp'] as Timestamp?)?.toDate();

      // Branch name
      final branchId = _firstNonEmptyString(data['branchIds']);
      final branchName =
          branchId != null ? branchService.getBranchName(branchId) : 'N/A';

      // Items
      final itemsList = data['items'] as List? ?? [];
      final itemCount = itemsList.length;
      final itemNames = itemsList.map((item) {
        if (item is Map<String, dynamic>) {
          final n = item['name']?.toString() ?? 'Item';
          final qty = item['quantity']?.toString() ?? '1';
          return '$n x$qty';
        }
        return 'Item';
      }).join(' | ');

      // Financials
      final totalAmount = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
      final discount = (data['discountAmount'] as num?)?.toDouble() ??
          (data['discount'] as num?)?.toDouble() ??
          (data['couponDiscount'] as num?)?.toDouble() ??
          0.0;
      final subtotal =
          (data['subtotal'] as num?)?.toDouble() ?? totalAmount + discount;

      // Payment — check all common field names
      final paymentMethod = data['paymentMethod']?.toString() ??
          data['payment_method']?.toString() ??
          data['paymentType']?.toString() ??
          'N/A';

      // Order metadata
      final orderNumber =
          OrderNumberHelper.getDisplayNumber(data, orderId: doc.id);
      final orderType = AppConstants.normalizeOrderType(
          data['Order_type']?.toString() ?? data['order_type']?.toString());
      final source = data['Order_source']?.toString() ??
          data['order_source']?.toString() ??
          'N/A';
      final phone = data['customerPhone']?.toString() ??
          data['phone']?.toString() ??
          'N/A';
      final notes = data['notes']?.toString() ??
          data['specialInstructions']?.toString() ??
          '';

      rows.add([
        q(orderNumber),
        q(doc.id),
        timestamp != null ? DateFormat('yyyy-MM-dd').format(timestamp) : 'N/A',
        timestamp != null ? DateFormat('HH:mm:ss').format(timestamp) : 'N/A',
        q(data['customerName']?.toString() ?? 'Guest'),
        q(phone),
        q(branchName),
        q(orderType),
        q(source),
        itemCount.toString(),
        q(itemNames),
        subtotal.toStringAsFixed(2),
        discount.toStringAsFixed(2),
        totalAmount.toStringAsFixed(2),
        q(paymentMethod),
        q(data['status']?.toString() ?? 'N/A'),
        q(notes),
      ]);
    }

    // UTF-8 BOM ensures Excel opens the file correctly with special characters
    const bom = '\uFEFF';
    final csv = bom + rows.map((e) => e.join(',')).join('\n');
    final bytes = utf8.encode(csv);

    final dateStr = _startDate != null
        ? DateFormat('yyyyMMdd').format(_startDate!)
        : DateFormat('yyyyMMdd').format(DateTime.now());
    downloadCsvBytes(bytes, 'Orders_Export_$dateStr.csv');

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content:
            Text('✅ Exported ${_filteredOrders.length} orders (18 columns)'),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _printVisibleOrders() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text(
              'Bulk printing is not supported. Please select individual orders.'),
          backgroundColor: Colors.orange),
    );
  }

  Widget _buildPageButton(IconData? icon,
      {String? label, bool isSelected = false, bool isActive = true}) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color:
            isSelected ? primary : (isDark ? Colors.white10 : Colors.grey[50]),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: isSelected
                ? primary
                : (isDark ? Colors.white24 : Colors.grey[200]!)),
      ),
      child: Center(
        child: icon != null
            ? Icon(icon,
                size: 16,
                color: isActive
                    ? (isDark ? Colors.white : Colors.grey[800])
                    : Colors.grey[300])
            : Text(label!,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: isSelected
                        ? Colors.white
                        : (isDark ? Colors.white : Colors.grey[800]))),
      ),
    );
  }

  Widget _buildOrdersList() {
    if (_errorMessage.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, color: Colors.red, size: 48),
              const SizedBox(height: 16),
              Text(_errorMessage,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red)),
              const SizedBox(height: 16),
              ElevatedButton(
                  onPressed: _resetAndFetchOrders, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }

    if (_orders.isEmpty && _isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_orders.isEmpty && !_isLoading) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.history, size: 80, color: Colors.grey[300]),
            const SizedBox(height: 16),
            Text('No completed orders found',
                style: TextStyle(
                    fontSize: 18,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Colors.white70
                        : Colors.grey[600])),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _orders.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == _orders.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: _isLoading
                  ? const CircularProgressIndicator()
                  : ElevatedButton(
                      onPressed: _fetchOrders, child: const Text('Load More')),
            ),
          );
        }

        final orderDoc = _orders[index];
        return _OrderHistoryItem(orderDoc: orderDoc);
      },
    );
  }

  void _showDetails(
      BuildContext context, String id, Map<String, dynamic> data) {
    showDialog(
      context: context,
      builder: (context) => OrderDetailsDialog(data: data, orderId: id),
    );
  }
}

class _OrderHistoryItem extends StatelessWidget {
  final DocumentSnapshot orderDoc;

  const _OrderHistoryItem({required this.orderDoc});

  Color _getStatusColor(String status) {
    switch (status.toLowerCase()) {
      case 'delivered':
      case 'paid':
      case 'collected':
        return Colors.green;
      case 'cancelled':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  void _showDetails(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => OrderDetailsDialog(orderDoc: orderDoc),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final data = _safeOrderHistoryData(orderDoc.data());
    final status = data['status']?.toString() ?? 'Unknown';
    final orderNumber =
        OrderNumberHelper.getDisplayNumber(data, orderId: orderDoc.id);
    final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
    final totalAmount = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
    final customerName = data['customerName']?.toString() ?? 'Guest';
    final orderType = data['Order_type']?.toString() ?? 'Delivery';

    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF303134) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
              blurRadius: 10,
              offset: const Offset(0, 4)),
        ],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _showDetails(context),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Order #$orderNumber',
                    style: const TextStyle(
                        fontWeight: FontWeight.w900, fontSize: 16),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _getStatusColor(status).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: _getStatusColor(status).withOpacity(0.3)),
                    ),
                    child: Text(
                      AppConstants.getStatusDisplayText(status),
                      style: TextStyle(
                        color: _getStatusColor(status),
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.calendar_today, size: 12, color: theme.hintColor),
                  const SizedBox(width: 6),
                  Text(
                    timestamp != null
                        ? DateFormat('MMM d, yyyy • h:mm a').format(timestamp)
                        : 'No Date',
                    style: TextStyle(color: theme.hintColor, fontSize: 12),
                  ),
                ],
              ),
              const Divider(height: 32),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('CUSTOMER',
                          style: TextStyle(
                              color: theme.hintColor,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5)),
                      const SizedBox(height: 4),
                      Text(customerName,
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    ],
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('TOTAL',
                          style: TextStyle(
                              color: theme.hintColor,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5)),
                      const SizedBox(height: 4),
                      Text(
                        'QAR ${totalAmount.toStringAsFixed(2)}',
                        style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 16,
                            color: primary),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (status.toLowerCase() == 'cancelled' &&
                  data['cancellationReason'] != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.red.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.red.withOpacity(0.1)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.info_outline,
                          color: Colors.red, size: 14),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Cancelled: ${data['cancellationReason']}',
                          style: TextStyle(
                              color: Colors.red,
                              fontSize: 12,
                              fontWeight: FontWeight.bold),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color:
                      isDark ? Colors.white.withOpacity(0.05) : Colors.grey[50],
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      orderType.toLowerCase() == 'delivery'
                          ? Icons.delivery_dining
                          : Icons.storefront,
                      size: 16,
                      color: primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      orderType,
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    Text('View Details',
                        style: TextStyle(
                            color: primary,
                            fontSize: 11,
                            fontWeight: FontWeight.w900)),
                    const SizedBox(width: 4),
                    Icon(Icons.arrow_forward_ios, size: 10, color: primary),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class OrderDetailsDialog extends StatelessWidget {
  final Map<String, dynamic>? data;
  final String? orderId;
  final DocumentSnapshot? orderDoc;

  const OrderDetailsDialog({super.key, this.data, this.orderId, this.orderDoc});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final Map<String, dynamic> orderData =
        data ?? _safeOrderHistoryData(orderDoc?.data());
    final id = orderId ?? orderDoc?.id ?? 'Unknown';
    final status = orderData['status']?.toString() ?? 'unknown';
    final orderNumber =
        OrderNumberHelper.getDisplayNumber(orderData, orderId: id);
    final items = _safeOrderHistoryItems(orderData['items']);
    final double subtotal = (orderData['subtotal'] as num?)?.toDouble() ?? 0.0;
    final double deliveryFee = (orderData['riderPaymentAmount'] as num? ??
                orderData['deliveryFee'] as num?)
            ?.toDouble() ??
        0.0;
    final double totalAmount =
        (orderData['totalAmount'] as num?)?.toDouble() ?? 0.0;

    // Cancellation Details
    final String? cancellationReason = orderData['cancellationReason'];
    final String? rejectedBy = orderData['rejectedBy'];
    final Timestamp? rejectedAt = orderData['rejectedAt'];

    return Dialog(
        backgroundColor: isDark ? const Color(0xFF303134) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 600),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Order #$orderNumber',
                            style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                                color: primary),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            DateFormat('MMM d, yyyy • h:mm a').format(
                                (orderData['timestamp'] as Timestamp).toDate()),
                            style:
                                TextStyle(color: theme.hintColor, fontSize: 14),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close)),
                  ],
                ),
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 24),

                // 🛑 CANCELLATION INFO (Only if cancelled)
                if (status.toLowerCase() == 'cancelled') ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.red.withOpacity(0.1)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.cancel,
                                color: Colors.red, size: 20),
                            const SizedBox(width: 8),
                            const Text(
                              'ORDER CANCELLED',
                              style: TextStyle(
                                color: Colors.red,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (cancellationReason != null)
                          Text('Reason: $cancellationReason',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                        if (rejectedBy != null)
                          Text('Cancelled by: $rejectedBy',
                              style: TextStyle(
                                  fontSize: 12, color: theme.hintColor)),
                        if (rejectedAt != null)
                          Text(
                            'Time: ${DateFormat('h:mm a').format(rejectedAt.toDate())}',
                            style:
                                TextStyle(fontSize: 12, color: theme.hintColor),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                // Customer Details
                _buildSectionTitle('Customer Details', Icons.person, primary),
                const SizedBox(height: 16),
                _buildDetailRow(
                    context, 'Name', orderData['customerName'] ?? 'N/A'),
                _buildDetailRow(
                    context, 'Phone', orderData['customerPhone'] ?? 'N/A'),
                if (orderData['Order_type'] == 'delivery')
                  _buildDetailRow(
                      context,
                      'Address',
                      OrderAddressFormatter.fromOrder(orderData,
                          emptyFallback: 'N/A')),

                const SizedBox(height: 32),

                // Items
                _buildSectionTitle(
                    'Order Items', Icons.restaurant_menu, primary),
                const SizedBox(height: 16),
                ...items.map((item) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                                color: primary.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(8)),
                            child: Text('${item['quantity']}x',
                                style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 12,
                                    color: primary)),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                              child: Text(item['name'] ?? 'Item',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold))),
                          Text(
                            'QAR ${((item['price'] ?? 0) * (item['quantity'] ?? 1)).toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.w900),
                          ),
                        ],
                      ),
                    )),

                const SizedBox(height: 32),
                const Divider(),
                const SizedBox(height: 24),

                // Payment Summary
                _buildSummaryRow(context, 'Subtotal', subtotal),
                if (deliveryFee > 0)
                  _buildSummaryRow(context, 'Delivery Fee', deliveryFee),
                const SizedBox(height: 12),
                _buildSummaryRow(context, 'Total Amount', totalAmount,
                    isBold: true, color: primary),

                const SizedBox(height: 32),
                _buildSectionTitle(
                    'Internal Tracking', Icons.info_outline, primary),
                const SizedBox(height: 16),
                _buildDetailRow(context, 'Order ID', id),
                _buildDetailRow(context, 'Branch', () {
                  final branchService = context.read<BranchFilterService>();
                  final branchIds =
                      List<String>.from(orderData['branchIds'] ?? []);
                  if (branchIds.isEmpty) return 'N/A';
                  return branchIds
                      .map((id) => branchService.getBranchName(id))
                      .join(', ');
                }()),

                const SizedBox(height: 40),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(context),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                    ),
                    child: const Text('DISMISS',
                        style: TextStyle(
                            fontWeight: FontWeight.w900, letterSpacing: 1)),
                  ),
                )
              ],
            ),
          ),
        ));
  }

  Widget _buildSectionTitle(String title, IconData icon, Color primary) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: primary.withOpacity(0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 16, color: primary),
        ),
        const SizedBox(width: 12),
        Text(title.toUpperCase(),
            style: const TextStyle(
                fontSize: 12, fontWeight: FontWeight.w900, letterSpacing: 1)),
      ],
    );
  }

  Widget _buildDetailRow(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(label,
                style: TextStyle(
                    color: theme.hintColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w500)),
          ),
          Expanded(
            child: Text(value,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryRow(BuildContext context, String label, double amount,
      {bool isBold = false, Color? color}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                fontSize: isBold ? 16 : 14,
                fontWeight: isBold ? FontWeight.w900 : FontWeight.w500,
                color:
                    isBold ? theme.textTheme.bodyLarge?.color : theme.hintColor,
              )),
          Text(
            'QAR ${amount.toStringAsFixed(2)}',
            style: TextStyle(
              fontSize: isBold ? 20 : 14,
              fontWeight: isBold ? FontWeight.w900 : FontWeight.bold,
              color: color ?? theme.textTheme.bodyLarge?.color,
            ),
          ),
        ],
      ),
    );
  }
}
