import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../services/print/printer_config_service.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../Widgets/OrderService.dart';
import '../../services/orders/order_mutation_service.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/OrderUIComponents.dart';
import '../../Widgets/PrintingService.dart';
import '../../Widgets/RiderAssignment.dart';
import '../../Widgets/AutoAssignmentTracker.dart';
import '../../Widgets/CancellationDialog.dart';
import '../../Widgets/RafeeqDeliveryStatusCard.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../constants.dart';
import '../pos/pos_payment_dialog.dart';
import '../../services/pos/pos_models.dart';
import '../../services/pos/pos_order_lifecycle.dart';
import '../../services/pos/pos_service.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/integrations/rafeeq_delivery_service.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/order_address_formatter.dart';
import '../../services/core/global_search_service.dart';
import '../../services/orders/live_order_safety.dart';
import '../../services/promotions/discount_engine.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/safe_firestore_value.dart';

Map<String, dynamic> _orderDataMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return <String, dynamic>{};
}

List<Map<String, dynamic>> _orderMapList(dynamic value) {
  if (value is! Iterable) return <Map<String, dynamic>>[];
  return value
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList();
}

AggregatorOrderCharge _safeOrderAggregatorCharge(
  Map<String, dynamic> data, {
  List<AggregatorConfig> configs = const <AggregatorConfig>[],
  required String source,
}) {
  try {
    return AggregatorService.calculateOrderCharge(data, configs: configs);
  } catch (error, stack) {
    LargeScreenErrorState.logTechnical(source, error, stack);
    final total = OrderService.orderRevenueAmount(data);
    return AggregatorOrderCharge(
      isAggregator: false,
      sourceKey: AppConstants.orderSourcePos,
      displayName: 'POS',
      riderMode: AggregatorService.riderModeOwn,
      grossOrderAmount: total,
      commissionPercent: 0,
      commissionPercentAmount: 0,
      commissionPerOrderAmount: 0,
      aggregatorRiderFee: 0,
      ownRiderCost: 0,
      totalAggregatorDeduction: 0,
      netReceivableFromAggregator: total,
      netAfterOwnRiderCost: total,
    );
  }
}

class OrdersScreenLarge extends StatefulWidget {
  final String? initialOrderType;
  final String? initialOrderId;
  final String? initialStatus;
  const OrdersScreenLarge({
    super.key,
    this.initialOrderType,
    this.initialOrderId,
    this.initialStatus,
  });
  @override
  State<OrdersScreenLarge> createState() => _OrdersScreenLargeState();
}

class _OrdersScreenLargeState extends State<OrdersScreenLarge>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final AggregatorService _aggregatorService = AggregatorService();
  late final Stream<List<AggregatorConfig>> _aggregatorConfigsStream;
  final Map<String, Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>>
      _orderTableStreams = {};

  final _orderTypeMap = {
    'Delivery': 'delivery',
    'Takeaway': 'takeaway',
    'Pickup': 'pickup',
    'Dine-in': 'dine_in',
  };

  String? _selectedOrderId;
  DocumentSnapshot? _selectedOrderDoc;
  String _statusFilter = 'all';

  // Track last branch so we can clear selection when it changes
  String? _lastBranchFilterId;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _orderTypeMap.length, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) return;
      if (_selectedOrderId != null || _selectedOrderDoc != null) {
        setState(() {
          _selectedOrderId = null;
          _selectedOrderDoc = null;
        });
      }
    });
    _aggregatorConfigsStream = _aggregatorService.streamConfigs();
    if (widget.initialOrderId != null) _selectedOrderId = widget.initialOrderId;
    if (widget.initialOrderType != null) {
      final idx =
          _orderTypeMap.values.toList().indexOf(widget.initialOrderType!);
      if (idx != -1) _tabController.animateTo(idx);
    }
    if (widget.initialStatus != null && widget.initialStatus!.isNotEmpty) {
      _statusFilter = widget.initialStatus!;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter = context.read<BranchFilterService>();
    if (_lastBranchFilterId == null) {
      _lastBranchFilterId = branchFilter.selectedBranchId;
    } else if (_lastBranchFilterId != branchFilter.selectedBranchId) {
      _lastBranchFilterId = branchFilter.selectedBranchId;
      _orderTableStreams.clear();
      if (_selectedOrderId != null || _selectedOrderDoc != null) {
        setState(() {
          _selectedOrderId = null;
          _selectedOrderDoc = null;
        });
      }
    }
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _getOrderStream({
    required String orderType,
    required String status,
    required UserScopeService userScope,
    required List<String> filterBranchIds,
  }) {
    final sortedBranches = List<String>.from(filterBranchIds)..sort();
    final key =
        '$orderType|$status|${sortedBranches.join(',')}|${userScope.isSuperAdmin}|${userScope.userIdentifier}';
    return _orderTableStreams.putIfAbsent(
      key,
      () => OrderService().getOrdersStreamMerged(
        orderType: orderType,
        status: status,
        userScope: userScope,
        filterBranchIds: filterBranchIds,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant OrdersScreenLarge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialOrderId != widget.initialOrderId &&
        widget.initialOrderId != null) {
      setState(() {
        _selectedOrderId = widget.initialOrderId;
        _selectedOrderDoc = null;
      });
    }
    if (oldWidget.initialOrderType != widget.initialOrderType &&
        widget.initialOrderType != null) {
      final idx =
          _orderTypeMap.values.toList().indexOf(widget.initialOrderType!);
      if (idx != -1 && idx != _tabController.index) {
        _tabController.animateTo(idx);
      }
    }
    if (oldWidget.initialStatus != widget.initialStatus &&
        widget.initialStatus != null &&
        widget.initialStatus!.isNotEmpty) {
      setState(() {
        _statusFilter = widget.initialStatus!;
        _orderTableStreams.clear();
      });
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final primary = Theme.of(context).colorScheme.primary;
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = context.appColors;

    // Premium Layout Box Config
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = colors.panelShadow(blur: 32, y: 12);

    return Scaffold(
      backgroundColor:
          Colors.transparent, // Let MainScreen canvas show through
      body: StreamBuilder<List<AggregatorConfig>>(
        stream: _aggregatorConfigsStream,
        builder: (context, aggregatorSnapshot) {
          if (aggregatorSnapshot.hasError) {
            LargeScreenErrorState.logTechnical(
              'OrdersScreenLarge.aggregatorConfigs',
              aggregatorSnapshot.error,
            );
          }
          final aggregatorConfigs =
              aggregatorSnapshot.data ?? const <AggregatorConfig>[];

          return Column(
            children: [
              const SizedBox(height: 24),
              _buildOrderTypeTabs(primary, isDark),
              const SizedBox(height: 8),
              _buildStatusFilterBar(primary, isDark),
              Expanded(
                child: Builder(builder: (context) {
                  final isCompactTablet =
                      ResponsiveHelper.isCompactWithinLarge(context);
                  if (isCompactTablet && _selectedOrderId != null) {
                    return _OrderDetailPanel(
                      key: ValueKey(_selectedOrderId),
                      orderId: _selectedOrderId!,
                      initialOrder: _selectedOrderDoc,
                      userScope: userScope,
                      aggregatorConfigs: aggregatorConfigs,
                      isStandalone: true,
                      onClose: () => setState(() {
                        _selectedOrderDoc = null;
                        _selectedOrderId = null;
                      }),
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      isDark: isDark,
                    );
                  }
                  return Row(
                    children: [
                      // ── Left: Order Table ──
                      Expanded(
                        flex: _selectedOrderId != null ? 6 : 10,
                        child: TabBarView(
                          controller: _tabController,
                          children: _orderTypeMap.values
                              .map((t) => _buildOrderTable(
                                  t,
                                  userScope,
                                  branchFilter,
                                  currentSearchQuery,
                                  cardBg,
                                  glassBorder,
                                  premiumShadow,
                                  isDark,
                                  aggregatorConfigs))
                              .toList(),
                        ),
                      ),
                      // ── Right: Detail Panel ──
                      if (_selectedOrderId != null && !isCompactTablet)
                        SizedBox(
                          width: MediaQuery.sizeOf(context).width < 1260
                              ? 360
                              : 420,
                          child: _OrderDetailPanel(
                            key: ValueKey(_selectedOrderId),
                            orderId: _selectedOrderId!,
                            initialOrder: _selectedOrderDoc,
                            userScope: userScope,
                            aggregatorConfigs: aggregatorConfigs,
                            onClose: () => setState(() {
                              _selectedOrderDoc = null;
                              _selectedOrderId = null;
                            }),
                            cardBg: cardBg,
                            glassBorder: glassBorder,
                            premiumShadow: premiumShadow,
                            isDark: isDark,
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ],
          );
        },
      ),
    );
  }

  // ─── Order Type Tabs (Premium Pill Style) ───
  Widget _buildOrderTypeTabs(Color primary, bool isDark) {
    final colors = context.appColors;
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      margin: EdgeInsets.symmetric(horizontal: compact ? 14 : 24),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
      ),
      child: TabBar(
        controller: _tabController,
        indicator: BoxDecoration(
          color: primary,
          borderRadius: BorderRadius.circular(10),
        ),
        labelColor: Colors.white,
        unselectedLabelColor: colors.textSecondary,
        labelStyle: const TextStyle(
            fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 0.5),
        unselectedLabelStyle: const TextStyle(
            fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.5),
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: Colors.transparent,
        padding: const EdgeInsets.all(4),
        tabs:
            _orderTypeMap.keys.map((t) => Tab(text: t.toUpperCase())).toList(),
      ),
    );
  }

  // ─── Status Filter Bar ───
  Widget _buildStatusFilterBar(Color primary, bool isDark) {
    // ✅ Edge #10: Added Served, Collected, Refunded chips
    final statuses = [
      ('All', 'all', Icons.apps),
      ('Pending', AppConstants.statusPending, Icons.schedule),
      ('Preparing', AppConstants.statusPreparing, Icons.restaurant),
      ('Ready', AppConstants.statusPrepared, Icons.check_circle_outline),
      ('Served', AppConstants.statusServed, Icons.restaurant_menu),
      (
        'Needs Rider',
        AppConstants.statusNeedsAssignment,
        Icons.person_pin_circle_outlined
      ),
      (
        'Rider Assigned',
        AppConstants.statusRiderAssigned,
        Icons.delivery_dining
      ),
      ('Picked Up', AppConstants.statusPickedUp, Icons.local_shipping),
      ('Delivered', AppConstants.statusDelivered, Icons.done_all),
      ('Collected', AppConstants.statusCollected, Icons.shopping_bag_outlined),
      ('Paid', AppConstants.statusPaid, Icons.payments),
      ('Cancelled', AppConstants.statusCancelled, Icons.cancel),
      ('Refunded', 'refunded', Icons.assignment_return_outlined),
    ];

    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.symmetric(vertical: compact ? 6 : 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 24),
        child: Row(
          children: statuses.map((s) {
            final isSelected = _statusFilter == s.$2;
            final color = s.$2 == 'all' ? primary : StatusUtils.getColor(s.$2);

            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                showCheckmark: false,
                avatar: Icon(s.$3,
                    size: 14, color: isSelected ? Colors.white : color),
                label: Text(s.$1),
                selected: isSelected,
                selectedColor: color,
                backgroundColor: color.withOpacity(0.08),
                labelStyle: TextStyle(
                  color: isSelected ? Colors.white : color,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                  fontSize: 12,
                ),
                onSelected: (_) => setState(() {
                  _statusFilter = s.$2;
                  _selectedOrderDoc = null;
                  _selectedOrderId = null;
                  _orderTableStreams.clear();
                }),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(
                      color: isSelected ? color : color.withOpacity(0.3)),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  // ─── Order Table ───
  Widget _buildOrderTable(
      String orderType,
      UserScopeService userScope,
      BranchFilterService branchFilter,
      String currentSearchQuery,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      bool isDark,
      List<AggregatorConfig> aggregatorConfigs) {
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final primary = Theme.of(context).colorScheme.primary;

    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: _getOrderStream(
          orderType: orderType,
          status: _statusFilter,
          userScope: userScope,
          filterBranchIds: filterBranchIds),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const SingleChildScrollView(
            padding: EdgeInsets.all(20),
            child: QoreTableSkeleton(rows: 8, columns: 6),
          );
        }
        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Orders could not load',
            message:
                'This order list could not refresh safely. Check branch access or try again.',
            source: 'OrdersScreenLarge.orderTable.$orderType',
            error: snapshot.error,
            compact: true,
            onRetry: () {
              _orderTableStreams.clear();
              setState(() {});
            },
          );
        }
        var orders = snapshot.data ?? const [];

        // Apply normalized search filter
        final cleanQuery = currentSearchQuery.trim().toLowerCase();
        if (cleanQuery.isNotEmpty) {
          orders = orders.where((o) {
            final d = o.data();
            final orderNum = SafeFirestoreValue.text(
              d['dailyOrderNumber'],
              fallback: o.id,
            ).toLowerCase();
            final docId = o.id.toLowerCase();
            final customer =
                SafeFirestoreValue.text(d['customerName']).toLowerCase();
            final phone =
                SafeFirestoreValue.text(d['customerPhone']).toLowerCase();
            final tableNumber =
                SafeFirestoreValue.text(d['tableNumber']).toLowerCase();
            final carPlate =
                SafeFirestoreValue.text(d['carPlateNumber']).toLowerCase();
            final address =
                OrderAddressFormatter.fromOrder(d, emptyFallback: '')
                    .toLowerCase();
            final rawItems = d['items'];
            final itemsMatch = rawItems is Iterable &&
                rawItems.any((it) {
                  if (it is Map) {
                    final name = (it['name'] ?? '').toString().toLowerCase();
                    return name.contains(cleanQuery);
                  }
                  return false;
                });

            return orderNum.contains(cleanQuery) ||
                docId.contains(cleanQuery) ||
                customer.contains(cleanQuery) ||
                phone.contains(cleanQuery) ||
                tableNumber.contains(cleanQuery) ||
                carPlate.contains(cleanQuery) ||
                address.contains(cleanQuery) ||
                itemsMatch;
          }).toList();
        }

        if (orders.isEmpty) {
          if (cleanQuery.isNotEmpty) {
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.search_off_rounded,
                    size: 64, color: Theme.of(context).disabledColor),
                const SizedBox(height: 16),
                Text('No orders matching "$cleanQuery"',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).textTheme.bodyMedium?.color)),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () =>
                      context.read<GlobalSearchService>().clearQuery(),
                  icon: const Icon(Icons.clear, size: 16),
                  label: const Text('Clear Search'),
                ),
              ]),
            );
          }
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.receipt_long_outlined,
                  size: 64, color: Theme.of(context).disabledColor),
              const SizedBox(height: 16),
              Text('No orders found',
                  style: TextStyle(
                      fontSize: 16,
                      color: Theme.of(context).textTheme.bodySmall?.color)),
            ]),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final compactTable = constraints.maxWidth < 900;
            final outerHorizontal = compactTable ? 14.0 : 24.0;
            final innerCardWidth = math.max(
              0.0,
              constraints.maxWidth - outerHorizontal - (_selectedOrderId != null ? 14.0 : outerHorizontal),
            );
            const double minTableRowWidth = 760.0;
            final bool needsHorizontalScroll = innerCardWidth < minTableRowWidth;

            Widget buildTableContent() => Column(
                  children: [
                    // Table header
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: compactTable ? 14 : 20,
                        vertical: compactTable ? 12 : 16,
                      ),
                      decoration: BoxDecoration(
                        color: context.appColors.surfaceSubtle,
                        border: Border(bottom: BorderSide(color: glassBorder)),
                      ),
                      child: const Row(
                        children: [
                          Expanded(flex: 2, child: _ColHeader('ORDER ID')),
                          Expanded(flex: 3, child: _ColHeader('CUSTOMER / TABLE')),
                          Expanded(flex: 2, child: _ColHeader('ORDER TYPE')),
                          Expanded(flex: 2, child: _ColHeader('TOTAL')),
                          Expanded(flex: 2, child: _ColHeader('STATUS')),
                          Expanded(flex: 2, child: _ColHeader('TIME')),
                          SizedBox(width: 28),
                        ],
                      ),
                    ),
                    // Table body
                    Expanded(
                      child: ListView.separated(
                        padding: EdgeInsets.all(compactTable ? 6 : 8),
                        itemCount: orders.length,
                        separatorBuilder: (_, __) => Divider(
                            height: 1,
                            color: glassBorder,
                            indent: 12,
                            endIndent: 12),
                        itemBuilder: (context, index) {
                          final order = orders[index];
                          final data = order.data();
                          final isSelected = _selectedOrderId == order.id;
                          return _buildOrderRow(order, data, isSelected,
                              orderType, primary, isDark, aggregatorConfigs);
                        },
                      ),
                    ),
                  ],
                );

            return Container(
              margin: EdgeInsets.fromLTRB(
                outerHorizontal,
                14,
                _selectedOrderId != null ? 14 : outerHorizontal,
                outerHorizontal,
              ),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius:
                    BorderRadius.circular(24), // ✅ Premium Floating Card
                border: Border.all(color: glassBorder),
                boxShadow: premiumShadow,
              ),
              clipBehavior: Clip.antiAlias,
              child: needsHorizontalScroll
                  ? SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: minTableRowWidth,
                        height: math.max(
                          240.0,
                          constraints.maxHeight - 14.0 - outerHorizontal,
                        ),
                        child: buildTableContent(),
                      ),
                    )
                  : buildTableContent(),
            );
          },
        );
      },
    );
  }

  Widget _buildOrderRow(
      QueryDocumentSnapshot<Map<String, dynamic>> order,
      Map<String, dynamic> data,
      bool isSelected,
      String orderType,
      Color primary,
      bool isDark,
      List<AggregatorConfig> aggregatorConfigs) {
    final orderModel = LiveOrderReadModel(id: order.id, data: data);
    final status = orderModel.status;
    final statusColor = StatusUtils.getColor(status);
    final orderNum =
        OrderNumberHelper.getDisplayNumber(data, orderId: order.id);
    final rawTs = orderModel.timestamp;
    final ts = rawTs != null ? TimeUtils.getRestaurantTime(rawTs) : null;
    final timeStr =
        ts != null ? DateFormat('MMM d, hh:mm a').format(ts) : 'N/A';
    final total = orderModel.totalAmount;
    final customerName =
        SafeFirestoreValue.text(data['customerName'], fallback: 'Guest');
    final customerPhone = SafeFirestoreValue.text(data['customerPhone']);
    final tableNumber = SafeFirestoreValue.text(data['tableNumber']);
    final displayOrderType = AppConstants.normalizeOrderType(orderType)
        .replaceAll('_', ' ')
        .split(' ')
        .map(
            (w) => w.isNotEmpty ? '${w[0].toUpperCase()}${w.substring(1)}' : '')
        .join(' ');
    final aggregatorCharge = _safeOrderAggregatorCharge(
      data,
      configs: aggregatorConfigs,
      source: 'OrdersScreenLarge.row.${order.id}',
    );
    final sourceLabel = OrderSourceUtils.labelForOrder(
      data,
      configs: aggregatorConfigs,
      uppercase: true,
    );
    final sourceColor = OrderSourceUtils.colorForOrder(
      data,
      configs: aggregatorConfigs,
    );
    final sourceIcon = OrderSourceUtils.iconForOrder(
      data,
      configs: aggregatorConfigs,
    );
    final showSourceBadge =
        sourceLabel != 'POS' || aggregatorCharge.isAggregator;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: InkWell(
        onTap: () => setState(() {
          _selectedOrderId = order.id;
          _selectedOrderDoc = order;
        }),
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
              color: isSelected
                  ? primary.withOpacity(isDark ? 0.15 : 0.08)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(
                  16), // ✅ Soft rounded highlight instead of hard border
              border: Border.all(
                color:
                    isSelected ? primary.withOpacity(0.5) : Colors.transparent,
              )),
          child: Row(
            children: [
              Expanded(
                  flex: 2,
                  child: Text('#$orderNum',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: isSelected
                              ? primary
                              : Theme.of(context).textTheme.bodyLarge?.color,
                          fontSize: 14))),
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        AppConstants.isDineInOrder(orderType) &&
                                tableNumber.isNotEmpty
                            ? 'Table $tableNumber'
                            : customerName,
                        style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            color:
                                Theme.of(context).textTheme.bodyLarge?.color),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    if (customerPhone.isNotEmpty)
                      Text(customerPhone,
                          style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.color)),
                  ],
                ),
              ),
              Expanded(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: primary.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(displayOrderType,
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: primary),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center),
                      ),
                      if (aggregatorCharge.isAggregator) ...[
                        const SizedBox(height: 5),
                        _buildAggregatorBadge(
                          aggregatorCharge.displayName,
                          isDark: isDark,
                        ),
                      ] else if (showSourceBadge) ...[
                        const SizedBox(height: 5),
                        _buildSourceBadge(sourceLabel, sourceColor, sourceIcon),
                      ],
                    ],
                  ),
                ),
              ),
              Expanded(
                  flex: 2,
                  child: Text(
                      CurrencyFormatter.format(total),
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: primary,
                          fontSize: 14))),
              Expanded(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle, color: statusColor)),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                            StatusUtils.getDisplayText(status,
                                orderType: orderType),
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: statusColor),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ),
                    ]),
                  ),
                ),
              ),
              Expanded(
                  flex: 2,
                  child: Text(timeStr,
                      style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).textTheme.bodySmall?.color,
                          fontWeight: FontWeight.w500))),
              Icon(Icons.chevron_right,
                  size: 20,
                  color:
                      isSelected ? primary : Theme.of(context).disabledColor),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAggregatorBadge(String name, {required bool isDark}) {
    final label = name.trim().isEmpty ? 'Aggregator' : name.trim();
    final color = Colors.deepOrange.shade600;
    return Tooltip(
      message: 'Aggregator order: $label',
      child: Container(
        constraints: const BoxConstraints(maxWidth: 170),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.18 : 0.1),
          border: Border.all(color: color.withValues(alpha: 0.45)),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.storefront_rounded, size: 11, color: color),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                'AGGREGATOR · ${label.toUpperCase()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.2,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSourceBadge(String label, Color color, IconData icon) {
    return Tooltip(
      message: 'Order source: $label',
      child: Container(
        constraints: const BoxConstraints(maxWidth: 150),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          border: Border.all(color: color.withValues(alpha: 0.32)),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.2,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Column Header ───
class _ColHeader extends StatelessWidget {
  final String text;
  const _ColHeader(this.text);
  @override
  Widget build(BuildContext context) => Text(text,
      style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary.withOpacity(0.6),
          letterSpacing: 0.5));
}

// ═══════════════════════════════════════════════════════════════
// ORDER DETAIL PANEL (right side)
// ═══════════════════════════════════════════════════════════════
class _OrderDetailPanel extends StatefulWidget {
  final String orderId;
  final DocumentSnapshot? initialOrder;
  final UserScopeService userScope;
  final List<AggregatorConfig> aggregatorConfigs;
  final VoidCallback onClose;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final bool isDark;
  final bool isStandalone;

  const _OrderDetailPanel({
    super.key,
    required this.orderId,
    this.initialOrder,
    required this.userScope,
    required this.aggregatorConfigs,
    required this.onClose,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.isDark,
    this.isStandalone = false,
  });
  @override
  State<_OrderDetailPanel> createState() => _OrderDetailPanelState();
}

class _OrderDetailPanelState extends State<_OrderDetailPanel> {
  String? _loadingActionKey;
  bool _isStartingAutoAssignment = false;
  bool _isPrintingKot = false;
  bool _isPrintingReceipt = false;
  late Stream<DocumentSnapshot> _orderStream;
  DocumentSnapshot? _currentDoc;

  DocumentReference get _orderRef => FirebaseFirestore.instance
      .collection(AppConstants.collectionOrders)
      .doc(widget.orderId);

  bool get _hasPendingAction => _loadingActionKey != null;

  bool _isActionLoading(String key) => _loadingActionKey == key;

  EdgeInsets get _panelMargin => EdgeInsets.fromLTRB(
        widget.isStandalone ? 14 : 0,
        16,
        widget.isStandalone ? 14 : 24,
        24,
      );

  static bool _isOrderAlreadyPaid(Map<String, dynamic> data) {
    final paymentStatus =
        (data['paymentStatus'] ?? '').toString().trim().toLowerCase();
    final status = (data['status'] ?? '').toString().trim().toLowerCase();
    final paymentMethod =
        (data['payment_method'] ?? data['paymentMethod'] ?? '').toString();
    return data['isPaid'] == true ||
        paymentStatus == 'paid' ||
        status == AppConstants.statusPaid ||
        AppConstants.isPrepaidPayment(paymentMethod) ||
        paymentMethod.toLowerCase().contains('wallet') ||
        paymentMethod.toLowerCase().contains('point');
  }

  @override
  void initState() {
    super.initState();
    _currentDoc = widget.initialOrder;
    _orderStream = _orderRef.snapshots();
  }

  @override
  void didUpdateWidget(covariant _OrderDetailPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // ✅ Bug #6 fix: Only reset _isStartingAutoAssignment if the order ID
    // actually changed (new order selected).
    if (oldWidget.orderId != widget.orderId) {
      _isStartingAutoAssignment = false;
      _currentDoc = widget.initialOrder;
      _orderStream = _orderRef.snapshots();
    } else if (widget.initialOrder != null && _currentDoc == null) {
      _currentDoc = widget.initialOrder;
    }
  }

  Future<bool> _processPayment(
    DocumentSnapshot? orderDoc,
    Map<String, dynamic> data, {
    bool completeAsCollected = false,
  }) async {
    const actionKey = 'payment';
    if (_hasPendingAction) return false;
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    late DocumentSnapshot freshDoc;
    late LiveOrderReadModel latestOrder;
    late Map<String, dynamic> latestRawData;
    final ref = orderDoc?.reference ?? _orderRef;
    try {
      freshDoc = await ref.get();
      if (!freshDoc.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      latestRawData = freshDoc.data() is Map
          ? Map<String, dynamic>.from(freshDoc.data() as Map)
          : <String, dynamic>{};
      latestOrder = LiveOrderReadModel.fromSnapshot(freshDoc);
      LiveOrderReadModel.ensureCanCollectPayment(
        latestOrder,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
      );
    } catch (error, stack) {
      debugPrint('Orders payment pre-check failed: $error\n$stack');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(error)),
        );
      }
      return false;
    }

    final branchIds = <String>{
      ...latestOrder.branchIds,
      if (latestOrder.branchId.isNotEmpty) latestOrder.branchId,
    }.toList(growable: false);

    // Calculate actual outstanding balance rather than charging grand total on partially paid orders
    final outstanding = PosOrderLifecycle.outstandingAmount(latestRawData);
    final totalToCollect =
        outstanding > 0 ? outstanding : latestOrder.totalAmount;

    if (!mounted) return false;
    final PosPayment? payment = await showDialog<PosPayment>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PosPaymentDialog(
        totalAmount: 0,
        existingTableTotal: totalToCollect,
        existingOrders: [freshDoc],
        branchIds: branchIds,
        useExplicitOrdersOnly: true,
        returnPaymentOnly: true,
        onPaymentComplete: (orderId) {},
      ),
    );

    if (payment != null && mounted) {
      final branchId = branchIds
          .map((id) => id.trim())
          .firstWhere((id) => id.isNotEmpty, orElse: () => '');
      try {
        setState(() => _loadingActionKey = actionKey);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Processing payment...'),
            duration: Duration(seconds: 1),
          ),
        );

        // Re-verify order validity before applying mutation
        final fresh = await ref.get();
        if (!fresh.exists) {
          throw const LiveOrderSafetyException(
            'This order is no longer available.',
          );
        }
        final freshOrder = LiveOrderReadModel.fromSnapshot(fresh);
        LiveOrderReadModel.ensureCanCollectPayment(
          freshOrder,
          userScope.branchIds,
          hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
        );
        if (!mounted) return false;

        // Read active register session BEFORE finalizing payment so the
        // atomic payment transaction writes paymentRegisterSessionIds and
        // payments[i].registerSessionId for Z-Report accuracy.
        String? activeRegisterSessionId;
        try {
          if (mounted) {
            final posService = Provider.of<PosService>(context, listen: false);
            final sid = posService.registerSessionId?.trim();
            if (sid != null && sid.isNotEmpty) {
              activeRegisterSessionId = sid;
            }
          }
        } catch (_) {}

        // Atomic transaction payment finalization & ledger logging
        await OrderService().markOrderAsPaidWithPayment(
          context,
          widget.orderId,
          payment,
          currentUserEmail: userScope.userEmail,
          registerSessionId: activeRegisterSessionId,
        );

        // Capture wallet reservation if wallet tender was used
        if (payment.walletHoldIds.isNotEmpty && branchId.isNotEmpty) {
          WalletPosPaymentSettlement().capturePaymentEventually(
            payment: payment,
            branchId: branchId,
            orderId: widget.orderId,
            source: 'orders_screen',
          );
        }

        // Read fresh post-payment state for reliable lifecycle completion
        final postPaymentSnap = await ref.get();
        final postData = postPaymentSnap.data() as Map<String, dynamic>? ?? {};
        final postOrderType = PosOrderLifecycle.orderTypeFromData(postData);
        final postStatus = AppConstants.normalizeStatus(
          postData['status']?.toString(),
        ).toLowerCase();

        final updates = <String, dynamic>{};

        // Shift session attribution for POS registers & Z-reports
        try {
          if (mounted) {
            final posService = Provider.of<PosService>(context, listen: false);
            if (posService.registerSessionId != null &&
                posService.registerSessionId!.isNotEmpty &&
                postData['registerSessionId'] == null) {
              updates['registerSessionId'] = posService.registerSessionId;
            }
          }
        } catch (_) {}

        // Resolve stale order flag if present
        if (postData['staleOrder'] == true) {
          updates['staleOrder'] = false;
          updates['staleResolvedAt'] = FieldValue.serverTimestamp();
          updates['staleResolution'] = 'paid';
        }

        // Canonical lifecycle completion by order type:
        // A. Takeaway / Pickup / Walk-in: Prepared food handed off at counter upon payment
        if ((postOrderType == AppConstants.orderTypeTakeaway ||
                postOrderType == AppConstants.orderTypePickup ||
                postOrderType == AppConstants.orderTypeWalkIn) &&
            (postStatus == AppConstants.statusPrepared ||
                completeAsCollected)) {
          updates['status'] = AppConstants.statusCollected;
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
          updates['collectedAt'] = FieldValue.serverTimestamp();
          updates['timestamps.${AppConstants.statusCollected}'] =
              FieldValue.serverTimestamp();
        }
        // B. Dine-In: If food was already served to table, payment finalizes the dine-in visit
        else if (postOrderType == AppConstants.orderTypeDineIn &&
            postStatus == AppConstants.statusServed) {
          updates['status'] = AppConstants.statusPaid;
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
          updates['timestamps.${AppConstants.statusPaid}'] =
              FieldValue.serverTimestamp();
          updates['timestamps.completed'] = FieldValue.serverTimestamp();
        }
        // C. Doorstep Delivery: If rider delivered, payment finalizes delivery
        else if (postOrderType == AppConstants.orderTypeDelivery &&
            postStatus == AppConstants.statusDelivered) {
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
          updates['timestamps.completed'] = FieldValue.serverTimestamp();
        }

        if (updates.isNotEmpty) {
          try {
            await ref.update(updates);
          } catch (e) {
            debugPrint('Orders post-payment status finalize failed: $e');
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Payment recorded, but order status could not finish updating. Please refresh.',
                  ),
                  backgroundColor: Colors.orange,
                  duration: Duration(seconds: 5),
                ),
              );
            }
          }
        }

        // If a Dine-In table visit finished, ensure table occupancy is released
        if (postOrderType == AppConstants.orderTypeDineIn) {
          final tableId = postData['tableId']?.toString() ?? '';
          if (tableId.isNotEmpty) {
            PosService.cleanupTableIfEmpty(
              branchIds: branchIds,
              tableId: tableId,
            ).catchError((e) {
              debugPrint('⚠️ OrdersScreenLarge: Table cleanup failed: $e');
            });
          }
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Order marked as paid successfully!'),
              backgroundColor: Colors.green,
            ),
          );
        }
        return true;
      } catch (e, stack) {
        debugPrint('Orders payment failed: $e\n$stack');
        if (payment.walletHoldIds.isNotEmpty && branchId.isNotEmpty) {
          WalletPosPaymentSettlement().releasePaymentEventually(
            payment: payment,
            branchId: branchId,
            reason: 'orders_payment_failed',
          );
        }
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(LiveOrderReadModel.friendlyError(e)),
          );
        }
        return false;
      } finally {
        if (mounted) setState(() => _loadingActionKey = null);
      }
    }
    return false;
  }

  Future<bool> _updateStatus(String newStatus,
      {String? reason, String? actionKey}) async {
    if (_hasPendingAction) return false;
    final loadingKey = actionKey ?? 'status:$newStatus';
    final doc = _currentDoc;
    final data = _orderDataMap(doc?.data());
    final orderType =
        (data['Order_type'] ?? data['orderType'] ?? '').toString();
    final isAlreadyPaid = _isOrderAlreadyPaid(data);
    final normalizedType = AppConstants.normalizeOrderType(orderType);
    if (newStatus == AppConstants.statusCollected &&
        !isAlreadyPaid &&
        (normalizedType == AppConstants.orderTypeTakeaway ||
            normalizedType == AppConstants.orderTypePickup)) {
      return _processPayment(doc, data, completeAsCollected: true);
    }
    final riderId = (data['riderId'] ?? '').toString();
    final aggregatorCharge = _safeOrderAggregatorCharge(
      data,
      configs: widget.aggregatorConfigs,
      source: 'OrdersScreenLarge.status.precheck.${widget.orderId}',
    );
    final shouldShowAutoAssignLoading =
        newStatus == AppConstants.statusPreparing &&
            AppConstants.isDeliveryOrder(orderType) &&
            riderId.isEmpty &&
            aggregatorCharge.requiresOwnRider;
    bool statusUpdated = false;

    setState(() {
      _loadingActionKey = loadingKey;
      if (shouldShowAutoAssignLoading) {
        _isStartingAutoAssignment = true;
      }
    });
    try {
      final fresh = await _orderRef.get();
      if (!fresh.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final freshOrder = LiveOrderReadModel.fromSnapshot(fresh);
      LiveOrderReadModel.ensureCanUpdateStatus(
        freshOrder,
        newStatus,
        widget.userScope.branchIds,
        hasAllBranchAccess:
            widget.userScope.isSuperAdmin || widget.userScope.isDevAdmin,
      );
      if (LiveOrderReadModel.isSameStatus(freshOrder.status, newStatus)) {
        statusUpdated = true;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Order is already in that status.'),
              duration: Duration(seconds: 1),
            ),
          );
        }
        return true;
      }
      if (!mounted) return false;
      await OrderService().updateOrderStatus(
        context,
        widget.orderId,
        newStatus,
        reason: reason,
        currentUserEmail: widget.userScope.userIdentifier,
      );
      statusUpdated = true;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'Status updated to "${StatusUtils.getDisplayText(newStatus)}"'),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 1),
        ));
      }
      return true;
    } catch (e) {
      debugPrint('Orders status update failed: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
      return false;
    } finally {
      if (mounted) {
        setState(() {
          _loadingActionKey = null;
          if (!statusUpdated) {
            _isStartingAutoAssignment = false;
          }
        });
      }
    }
  }

  Future<void> _handleCancelPress() async {
    if (_hasPendingAction) return;
    if (!await NetworkUtils.hasConnectivity()) {
      if (mounted) NetworkUtils.showNetworkError(context);
      return;
    }
    if (!mounted) return;
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const CancellationReasonDialog(),
    );
    if (reason != null && reason.isNotEmpty) {
      final ok = await _updateStatus(AppConstants.statusCancelled,
          reason: reason, actionKey: 'cancel');
      if (ok && mounted) {
        widget.onClose();
      }
    }
  }

  Future<void> _assignRiderManually() async {
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final data = _orderDataMap(_currentDoc?.data());
    final aggregatorCharge = _safeOrderAggregatorCharge(
      data,
      configs: widget.aggregatorConfigs,
      source: 'OrdersScreenLarge.assign.precheck.${widget.orderId}',
    );
    if (aggregatorCharge.isThirdPartyRiderFlow) {
      scaffoldMessenger.showSnackBar(
        SnackBar(
          content: Text(
              '${aggregatorCharge.displayName} rider orders are handled by the aggregator.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    String? branchId;
    if (data['branchIds'] is List && (data['branchIds'] as List).isNotEmpty) {
      branchId = data['branchIds'][0].toString();
    }
    if (branchId == null) {
      for (final raw in widget.userScope.branchIds) {
        final id = raw.toString().trim();
        if (id.isNotEmpty) {
          branchId = id;
          break;
        }
      }
    }
    // ✅ Bug #1 fix: Dialog now returns a record (riderId, forceAssign)
    // so we can correctly pass forceAssign:true for busy riders.
    final result = await showDialog<(String, bool)>(
      context: context,
      builder: (_) => _RiderSelectionDialog(currentBranchId: branchId),
    );
    if (result != null && result.$1.isNotEmpty) {
      if (_hasPendingAction) return;
      final riderId = result.$1;
      final forceAssign = result.$2;
      if (!mounted) return;
      setState(() => _loadingActionKey = 'assign_rider');
      try {
        final fresh = await _orderRef.get();
        if (!fresh.exists) {
          throw const LiveOrderSafetyException(
            'This order is no longer available. Refresh the order list.',
          );
        }
        final freshOrder = LiveOrderReadModel.fromSnapshot(fresh);
        final freshCharge = _safeOrderAggregatorCharge(
          freshOrder.data,
          configs: widget.aggregatorConfigs,
          source: 'OrdersScreenLarge.assign.latest.${widget.orderId}',
        );
        LiveOrderReadModel.ensureCanAssignRider(
          freshOrder,
          widget.userScope.branchIds,
          hasAllBranchAccess:
              widget.userScope.isSuperAdmin || widget.userScope.isDevAdmin,
          isThirdPartyRiderFlow: freshCharge.isThirdPartyRiderFlow,
        );
        final assignResult = await RiderAssignmentService.manualAssignRider(
            orderId: widget.orderId,
            riderId: riderId,
            forceAssign: forceAssign);
        if (mounted) {
          scaffoldMessenger.showSnackBar(
            SnackBar(
              content: Text(assignResult.message),
              backgroundColor: assignResult.backgroundColor,
            ),
          );
        }
      } catch (e) {
        debugPrint('Orders rider assignment failed: $e');
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(LiveOrderReadModel.friendlyError(e)),
          );
        }
      } finally {
        if (mounted) setState(() => _loadingActionKey = null);
      }
    }
  }

  Future<void> _handleRefundAction(bool approved, String? proofImageUrl) async {
    if (_hasPendingAction) return;
    setState(() => _loadingActionKey = 'refund');
    try {
      final fresh = await _orderRef.get();
      if (!fresh.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final freshOrder = LiveOrderReadModel.fromSnapshot(fresh);
      LiveOrderReadModel.ensureCanHandleRefund(
        freshOrder,
        widget.userScope.branchIds,
        hasAllBranchAccess:
            widget.userScope.isSuperAdmin || widget.userScope.isDevAdmin,
      );
      await OrderMutationService().handleRefund(
        orderId: widget.orderId,
        approved: approved,
      );
      if (mounted) {
        final status = approved ? 'accepted' : 'rejected';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Refund $status'),
            backgroundColor: approved ? Colors.green : Colors.grey));
      }
    } catch (e) {
      debugPrint('Orders refund action failed: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingActionKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot>(
      stream: _orderStream,
      initialData: _currentDoc,
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data != null) {
          _currentDoc = snapshot.data;
        }
        if (snapshot.hasError) {
          return _buildDetailFallback(
            title: 'Order details unavailable',
            message:
                'This order could not refresh safely. Close the panel and reopen it from the list.',
            error: snapshot.error,
          );
        }
        if (snapshot.hasData && snapshot.data?.exists == false) {
          return _buildDetailFallback(
            title: 'Order no longer available',
            message: 'This order may have been moved, deleted, or hidden.',
          );
        }
        final doc = snapshot.data ?? _currentDoc;
        if (doc == null || !doc.exists) {
          return Container(
            margin: _panelMargin,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: widget.cardBg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: widget.glassBorder),
              boxShadow: widget.premiumShadow,
            ),
            child: const QoreListCardSkeleton(
              count: 4,
              padding: EdgeInsets.zero,
            ),
          );
        }
        final data = _orderDataMap(doc.data());
        final orderModel = LiveOrderReadModel(id: widget.orderId, data: data);
        final status = orderModel.status;
        final items = _orderMapList(data['items']);
        final orderNum =
            OrderNumberHelper.getDisplayNumber(data, orderId: widget.orderId);
        final rawTs = orderModel.timestamp;
        final ts = rawTs != null ? TimeUtils.getRestaurantTime(rawTs) : null;
        final total = orderModel.totalAmount;
        final subtotal = SafeFirestoreValue.number(data['subtotal']);
        final deliveryFee = SafeFirestoreValue.number(
          data['deliveryFee'] ??
              data['deliveryCharge'] ??
              data['riderPaymentAmount'] ??
              data['delivery'] ??
              _orderDataMap(data['deliveryAddress'])['fee'],
        );
        final orderType =
            (data['Order_type'] ?? data['orderType'] ?? '').toString();
        final specialInstructions =
            (data['specialInstructions'] ?? '').toString();
        final statusColor = StatusUtils.getColor(status);
        final bool isDelivery = AppConstants.isDeliveryOrder(orderType);
        final bool isDineIn = AppConstants.isDineInOrder(orderType);
        final riderId = data['riderId']?.toString() ?? '';
        final aggregatorCharge = _safeOrderAggregatorCharge(
          data,
          configs: widget.aggregatorConfigs,
          source: 'OrdersScreenLarge.detail.${widget.orderId}',
        );
        final bool isAutoAssigning = (data.containsKey('autoAssignStarted') ||
                _isStartingAutoAssignment) &&
            isDelivery &&
            aggregatorCharge.requiresOwnRider &&
            riderId.isEmpty &&
            !LiveOrderReadModel.isTerminalStatus(status) &&
            status != AppConstants.statusRiderAssigned;

        return Container(
          margin: _panelMargin,
          decoration: BoxDecoration(
            color: widget.cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: widget.glassBorder),
            boxShadow: widget.premiumShadow,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              // ── Panel Header Bar (Fixed Title & Close) ──
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                decoration: BoxDecoration(
                    border:
                        Border(bottom: BorderSide(color: widget.glassBorder))),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text('Order #$orderNum',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyLarge
                                  ?.color)),
                    ),
                    IconButton(
                        onPressed: widget.onClose,
                        icon: Icon(Icons.close,
                            color: Theme.of(context).disabledColor)),
                  ],
                ),
              ),
              // ── Single Scrollable Body for Full Responsiveness ──
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Status & Timestamp Row
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: statusColor.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                      shape: BoxShape.circle, color: statusColor)),
                              const SizedBox(width: 6),
                              Text(
                                  StatusUtils.getDisplayText(status,
                                      orderType: orderType),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: statusColor)),
                            ]),
                          ),
                          if (aggregatorCharge.isAggregator)
                            _buildAggregatorHeaderBadge(
                                aggregatorCharge.displayName),
                          if (ts != null)
                            Text(DateFormat('MMM d, hh:mm a').format(ts),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.color)),
                        ],
                      ),
                      const SizedBox(height: 14),
                      // ── Action Buttons & Rider Assignment Banner (TOP) ──
                      _buildActionHeader(context, doc, data, status, orderType, isDelivery,
                          isDineIn, total, isAutoAssigning, riderId),
                      const SizedBox(height: 20),
                      // Refund Section
                      _buildRefundSection(data),
                      // Pricing Review Section
                      _buildPricingReviewSection(data, status: status),
                      // Customer Info
                      _sectionTitle('Customer Details'),
                      const SizedBox(height: 12),
                      _buildCustomerInfo(data, orderType),
                      const SizedBox(height: 20),
                      // ── Auto-Assignment Tracker ──
                      if (isAutoAssigning &&
                          !ResponsiveHelper.isMobile(context))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 20),
                          child: AutoAssignmentTracker(
                            orderId: widget.orderId,
                            compact: false,
                            onManualAssign: _assignRiderManually,
                          ),
                        ),
                      if (RafeeqDeliveryService.isRafeeqOrder(
                        data,
                        configs: widget.aggregatorConfigs,
                      )) ...[
                        RafeeqDeliveryStatusCard(
                          orderId: widget.orderId,
                          orderData: data,
                          aggregatorConfigs: widget.aggregatorConfigs,
                        ),
                        const SizedBox(height: 20),
                      ],
                      // Items
                      _sectionTitle('Itemized Order'),
                      const SizedBox(height: 12),
                      ...items.map((item) => _buildItemRow(item)),
                      const SizedBox(height: 20),
                      // Special Instructions
                      if (specialInstructions.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.orange.withOpacity(0.05),
                            border: Border.all(
                                color: Colors.orange.withOpacity(0.2)),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.info_outline,
                                    color: Colors.orange, size: 20),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text('INSTRUCTIONS',
                                            style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: Colors.orange,
                                                letterSpacing: 0.5)),
                                        const SizedBox(height: 6),
                                        Text('"$specialInstructions"',
                                            style: TextStyle(
                                                fontSize: 13,
                                                color: Theme.of(context)
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.color
                                                    ?.withOpacity(0.8),
                                                fontStyle: FontStyle.italic)),
                                      ]),
                                ),
                              ]),
                        ),
                        const SizedBox(height: 20),
                      ],
                      // Payment Summary
                      _sectionTitle('Payment Summary'),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: context.appColors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: widget.glassBorder),
                        ),
                        child: Column(
                          children: [
                            _summaryRow('Subtotal', subtotal),
                            () {
                              final discount =
                                  DiscountEngine.resolveOrderDiscount(data);
                              final couponCode = (data['couponCode'] ??
                                      data['coupon_code'] ??
                                      data['promoCode'] ??
                                      '')
                                  .toString()
                                  .trim()
                                  .toUpperCase();
                              if (discount <= 0 && couponCode.isEmpty) {
                                return const SizedBox.shrink();
                              }
                              final label = couponCode.isNotEmpty
                                  ? 'Discount ($couponCode)'
                                  : 'Discount';
                              return _summaryRow(label, -discount);
                            }(),
                            () {
                              final tax = SafeFirestoreValue.number(
                                data['taxAmount'] ??
                                    data['vatAmount'] ??
                                    data['tax'],
                              );
                              return tax > 0
                                  ? _summaryRow('Tax / VAT', tax)
                                  : const SizedBox.shrink();
                            }(),
                            if (deliveryFee > 0)
                              _summaryRow('Delivery Fee', deliveryFee),
                            if (aggregatorCharge.isAggregator &&
                                aggregatorCharge.totalAggregatorDeduction > 0)
                              _summaryRow(
                                'Aggregator Deduction',
                                aggregatorCharge.totalAggregatorDeduction,
                              ),
                            if (aggregatorCharge.isAggregator &&
                                aggregatorCharge.ownRiderCost > 0)
                              _summaryRow(
                                'Own Rider Cost',
                                aggregatorCharge.ownRiderCost,
                              ),
                            Divider(height: 24, color: widget.glassBorder),
                            _summaryRow('Total', total, isTotal: true),
                            () {
                              final method = (data['payment_method'] ??
                                      data['paymentMethod'] ??
                                      '')
                                  .toString()
                                  .trim();
                              final paid = _isOrderAlreadyPaid(data);
                              final outstanding =
                                  PosOrderLifecycle.outstandingAmount(data);
                              return Column(
                                children: [
                                  if (method.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text('Payment',
                                              style: TextStyle(
                                                  fontSize: 12.5,
                                                  color: Theme.of(context)
                                                      .textTheme
                                                      .bodySmall
                                                      ?.color)),
                                          Flexible(
                                            child: Text(
                                              '${method.toUpperCase()} · ${paid ? 'PAID' : 'UNPAID'}',
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                                color: paid
                                                    ? Colors.green.shade700
                                                    : Colors.orange.shade800,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (outstanding > 0 && outstanding < total)
                                    _summaryRow('Outstanding', outstanding),
                                ],
                              );
                            }(),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),
                      // ── Print KOT & Receipt (Print Invoice) Buttons ──
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isPrintingKot
                                  ? null
                                  : () async {
                                      setState(() => _isPrintingKot = true);
                                      try {
                                        await PrintingService.printKOT(
                                          context,
                                          doc,
                                          forceReprint: true,
                                        );
                                      } catch (e) {
                                        if (mounted) {
                                          showAppErrorDialog(context, e);
                                        }
                                      } finally {
                                        if (mounted) {
                                          setState(
                                              () => _isPrintingKot = false);
                                        }
                                      }
                                    },
                              icon: _isPrintingKot
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : const Icon(Icons.print, size: 16),
                              label: const Text('Print KOT',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12, fontWeight: FontWeight.bold)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor:
                                    Theme.of(context).colorScheme.primary,
                                side: BorderSide(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary
                                        .withOpacity(0.4)),
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isPrintingReceipt
                                  ? null
                                  : () async {
                                      setState(() => _isPrintingReceipt = true);
                                      try {
                                        await PrintingService.printReceipt(
                                          context,
                                          doc,
                                        );
                                      } catch (e) {
                                        if (mounted) {
                                          showAppErrorDialog(context, e);
                                        }
                                      } finally {
                                        if (mounted) {
                                          setState(
                                              () => _isPrintingReceipt = false);
                                        }
                                      }
                                    },
                              icon: _isPrintingReceipt
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : const Icon(Icons.receipt_long, size: 16),
                              label: const Text('Receipt',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12, fontWeight: FontWeight.bold)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor:
                                    Theme.of(context).textTheme.bodyLarge?.color,
                                side: BorderSide(color: widget.glassBorder),
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionTitle(String t) => Text(t.toUpperCase(),
      style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: Theme.of(context).colorScheme.primary.withOpacity(0.5),
          letterSpacing: 1.2));

  Widget _buildDetailFallback({
    required String title,
    required String message,
    Object? error,
  }) {
    return Container(
      margin: _panelMargin,
      decoration: BoxDecoration(
        color: widget.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: widget.glassBorder),
        boxShadow: widget.premiumShadow,
      ),
      child: Column(
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              onPressed: widget.onClose,
              icon: Icon(Icons.close, color: Theme.of(context).disabledColor),
            ),
          ),
          Expanded(
            child: LargeScreenErrorState(
              title: title,
              message: message,
              source: 'OrdersScreenLarge.detail.${widget.orderId}',
              error: error,
              compact: true,
              onRetry: () => setState(() {
                _orderStream = _orderRef.snapshots();
              }),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAggregatorHeaderBadge(String name) {
    final label = name.trim().isEmpty ? 'Aggregator' : name.trim();
    final color = Colors.deepOrange.shade600;
    return Tooltip(
      message: 'Aggregator order: $label',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: widget.isDark ? 0.18 : 0.1),
          border: Border.all(color: color.withValues(alpha: 0.45)),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.storefront_rounded, size: 12, color: color),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                'AGGREGATOR · ${label.toUpperCase()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.2,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryRow(String label, double amount, {bool isTotal = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: isTotal ? 16 : 14,
                    fontWeight: isTotal ? FontWeight.w800 : FontWeight.w500,
                    color: isTotal
                        ? Theme.of(context).textTheme.bodyLarge?.color
                        : Theme.of(context).textTheme.bodySmall?.color)),
          ),
          const SizedBox(width: 12),
          Text(CurrencyFormatter.format(amount),
              style: TextStyle(
                  fontSize: isTotal ? 16 : 14,
                  fontWeight: isTotal ? FontWeight.w900 : FontWeight.w600,
                  color: isTotal
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).textTheme.bodyLarge?.color)),
        ],
      ),
    );
  }

  Widget _buildCustomerInfo(Map<String, dynamic> data, String orderType) {
    final name = data['customerName']?.toString() ?? 'Guest';
    final phone = data['customerPhone']?.toString() ?? 'N/A';
    final table = data['tableNumber']?.toString() ?? '';
    final carPlate = data['carPlateNumber']?.toString() ?? '';
    final aggregatorCharge = _safeOrderAggregatorCharge(
      data,
      configs: widget.aggregatorConfigs,
      source: 'OrdersScreenLarge.customer.${widget.orderId}',
    );
    final sourceLabel = OrderSourceUtils.labelForOrder(
      data,
      configs: widget.aggregatorConfigs,
    );
    final sourceKey = OrderSourceUtils.sourceFromOrder(data);
    final addressText =
        OrderAddressFormatter.fromOrder(data, emptyFallback: 'N/A');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.appColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: widget.glassBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _detailRow(Icons.person, 'Customer', name),
        _detailRow(Icons.phone, 'Phone', phone),
        if (AppConstants.isDineInOrder(orderType) && table.isNotEmpty)
          _detailRow(Icons.table_restaurant, 'Table', table),
        if (AppConstants.isDeliveryOrder(orderType))
          _detailRow(Icons.location_on, 'Address', addressText),
        if (AppConstants.isTakeawayOrder(orderType) && carPlate.isNotEmpty)
          _detailRow(Icons.directions_car, 'Car Plate', carPlate),
        if (aggregatorCharge.isAggregator ||
            (sourceKey.isNotEmpty && sourceKey != AppConstants.orderSourcePos))
          _detailRow(
            Icons.info_outline,
            'Source',
            aggregatorCharge.isAggregator
                ? aggregatorCharge.displayName
                : sourceLabel,
          ),
        if (aggregatorCharge.isAggregator) ...[
          _detailRow(
            Icons.receipt_long_outlined,
            'Aggregator Fee',
            CurrencyFormatter.format(aggregatorCharge.totalAggregatorDeduction),
          ),
          _detailRow(
            Icons.delivery_dining,
            'Rider Mode',
            aggregatorCharge.usesAggregatorRider
                ? 'Aggregator rider'
                : 'Own rider',
          ),
        ],
        if (data['riderId']?.toString().isNotEmpty == true)
          _detailRow(
            Icons.delivery_dining,
            'Rider',
            SafeFirestoreValue.text(
              data['riderName'],
              fallback: data['riderId'].toString(),
            ),
          ),
      ]),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Icon(icon,
            size: 16,
            color: Theme.of(context).colorScheme.primary.withOpacity(0.6)),
        const SizedBox(width: 12),
        SizedBox(
            width: 80,
            child: Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).textTheme.bodySmall?.color))),
        Expanded(
            child: Text(value,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Theme.of(context).textTheme.bodyLarge?.color),
                overflow: TextOverflow.ellipsis)),
      ]),
    );
  }

  Widget _buildItemRow(Map<String, dynamic> item) {
    final name = SafeFirestoreValue.text(item['name'], fallback: 'Item');
    final qty = SafeFirestoreValue.number(item['quantity'], fallback: 1)
        .round()
        .clamp(1, 999)
        .toInt();
    final price = SafeFirestoreValue.number(item['price']);
    final discountedRaw = item['discountedPrice'];
    final discountedPrice =
        discountedRaw == null ? null : SafeFirestoreValue.number(discountedRaw);
    final finalPrice = item['finalPrice'] == null
        ? (discountedPrice ?? price)
        : SafeFirestoreValue.number(item['finalPrice']);
    final isCombo = item['isCombo'] == true;
    final hasDiscount = discountedPrice != null && discountedPrice < price;
    final subItems = <Map<String, dynamic>>[];
    if (isCombo && item['comboSubItems'] != null) {
      subItems.addAll(_orderMapList(item['comboSubItems']));
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
                color: context.appColors.surfaceSubtle,
                border: Border.all(color: widget.glassBorder),
                borderRadius: BorderRadius.circular(12)),
            child: item['imageUrl'] != null &&
                    item['imageUrl'].toString().isNotEmpty
                ? AppCachedImage(
                    imageUrl: item['imageUrl'].toString(),
                    width: 44,
                    height: 44,
                    borderRadius: BorderRadius.circular(12),
                    fallbackIcon: Icons.fastfood,
                    fallbackColor: Colors.grey,
                  )
                : const Icon(Icons.fastfood, color: Colors.grey, size: 20),
          ),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                if (isCombo)
                  Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withOpacity(0.1),
                        borderRadius: BorderRadius.circular(6)),
                    child: Text('COMBO',
                        style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: Theme.of(context).colorScheme.primary)),
                  ),
                if (hasDiscount)
                  Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                        color: Colors.green.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(6)),
                    child: const Text('PROMO',
                        style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: Colors.green)),
                  ),
                Flexible(
                    child: Text(name,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color:
                                Theme.of(context).textTheme.bodyLarge?.color))),
              ]),
              const SizedBox(height: 2),
              Text('Qty: $qty',
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).textTheme.bodySmall?.color)),
              if ((item['variantName'] ?? item['selectedVariant']) != null &&
                  (item['variantName'] ?? item['selectedVariant'])
                      .toString()
                      .trim()
                      .isNotEmpty)
                Text(
                  'Variant: ${(item['variantName'] ?? item['selectedVariant']).toString()}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(context).textTheme.bodySmall?.color,
                  ),
                ),
              () {
                final rawAddons = item['addons'] ?? item['selectedAddons'];
                if (rawAddons is! Iterable || rawAddons.isEmpty) {
                  return const SizedBox.shrink();
                }
                final addonLabels = rawAddons
                    .map((a) => a is Map
                        ? (a['name'] ?? a['title'] ?? '').toString().trim()
                        : a.toString().trim())
                    .where((s) => s.isNotEmpty)
                    .toList();
                if (addonLabels.isEmpty) return const SizedBox.shrink();
                return Text(
                  'Add-ons: ${addonLabels.join(', ')}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                );
              }(),
              if ((item['notes'] ?? item['note'] ?? item['specialInstructions'])
                      ?.toString()
                      .trim()
                      .isNotEmpty ==
                  true)
                Text(
                  'Note: ${(item['notes'] ?? item['note'] ?? item['specialInstructions']).toString().trim()}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontStyle: FontStyle.italic,
                    color: Colors.orange.shade800,
                  ),
                ),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            if (hasDiscount)
              Text(
                  CurrencyFormatter.format(price * qty),
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).disabledColor,
                      decoration: TextDecoration.lineThrough)),
            Text(
                CurrencyFormatter.format(finalPrice * qty),
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: hasDiscount
                        ? Colors.green.shade700
                        : Theme.of(context).textTheme.bodyLarge?.color)),
          ]),
        ]),
        if (subItems.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 58, top: 6),
            child: Column(
                children: subItems.map((s) {
              final sName = s['name']?.toString() ?? 'Item';
              final sQty = SafeFirestoreValue.number(s['quantity'], fallback: 1).toInt();
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(children: [
                  Icon(Icons.subdirectory_arrow_right,
                      size: 14,
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withOpacity(0.5)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(sQty > 1 ? '$sName (x$sQty)' : sName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).textTheme.bodySmall?.color)),
                  ),
                ]),
              );
            }).toList()),
          ),
      ]),
    );
  }

  Widget _buildRefundSection(Map<String, dynamic> data) {
    final refund = _orderDataMap(data['refundRequest']);
    if (refund.isEmpty) {
      return const SizedBox.shrink();
    }
    if (refund['status'] != 'pending') {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: Colors.red.withOpacity(0.05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.red.withOpacity(0.2))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.money_off, color: Colors.red.shade700, size: 20),
          const SizedBox(width: 10),
          Text('Refund Request',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Colors.red.shade900)),
        ]),
        const SizedBox(height: 10),
        Text('Reason: ${refund['reason'] ?? 'No reason'}',
            style: TextStyle(fontSize: 13, color: Colors.red.shade800)),
        if (refund['imageUrl'] != null &&
            refund['imageUrl'].toString().isNotEmpty) ...[
          const SizedBox(height: 12),
          AppCachedImage(
            imageUrl: refund['imageUrl'].toString(),
            height: 140,
            width: double.infinity,
            borderRadius: BorderRadius.circular(12),
            fallbackIcon: Icons.broken_image,
            fallbackColor: Colors.grey,
          ),
        ],
        const SizedBox(height: 16),
        if (_isActionLoading('refund'))
          const Center(child: CircularProgressIndicator(strokeWidth: 2))
        else
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _hasPendingAction
                    ? null
                    : () => _handleRefundAction(false, refund['imageUrl']),
                style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.grey.shade700,
                    side: BorderSide(color: Colors.grey.withOpacity(0.5)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10))),
                child: const Text('Reject',
                    style:
                        TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _hasPendingAction
                    ? null
                    : () => _handleRefundAction(true, refund['imageUrl']),
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    elevation: 0),
                child: const Text('Approve',
                    style:
                        TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              ),
            ),
          ]),
      ]),
    );
  }

  Widget _buildPricingReviewSection(Map<String, dynamic> data, {String? status}) {
    final bool failed = data['pricingIntegrityFailed'] == true;
    final bool review = data['requiresReview'] == true;
    final bool fraud = data['fraudFlag'] == true;
    if (!failed && !review && !fraud) {
      return const SizedBox.shrink();
    }
    final effectiveStatus = (status ?? data['status'] ?? '').toString();
    final orderStatus = (data['orderStatus'] ?? '').toString();
    final bool isCancelled = effectiveStatus.toLowerCase() == 'cancelled' ||
        effectiveStatus.toLowerCase() == 'canceled' ||
        orderStatus.toLowerCase() == 'cancelled' ||
        orderStatus.toLowerCase() == 'canceled' ||
        PosOrderLifecycle.isCancelled(data) ||
        LiveOrderReadModel.isTerminalStatus(effectiveStatus);
    if (isCancelled) {
      return const SizedBox.shrink();
    }
    final logText = data['pricingIntegrityLog']?.toString() ??
        'Pricing integrity review required before kitchen processing.';
    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.orange.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.orange.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.price_check_rounded,
                  color: Colors.orange.shade800, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Pricing Review Required',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: Colors.orange.shade900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            logText,
            style: TextStyle(
                fontSize: 12.5, color: Colors.orange.shade900, height: 1.3),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _hasPendingAction
                  ? null
                  : () => _approvePricingReview(_orderRef),
              icon: _isActionLoading('pricing_review')
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.check_circle_outline, size: 18),
              label: Text(
                _isActionLoading('pricing_review')
                    ? 'Approving...'
                    : 'Approve Pricing & Unblock KDS',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade800,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _approvePricingReview(DocumentReference ref) async {
    if (_hasPendingAction) return;
    if (!await NetworkUtils.hasConnectivity()) {
      if (mounted) NetworkUtils.showNetworkError(context);
      return;
    }
    if (!mounted) return;
    final userScope = context.read<UserScopeService>();
    final role = userScope.role.trim().toLowerCase();
    final canApprove = userScope.isSuperAdmin ||
        userScope.isDevAdmin ||
        role == 'admin' ||
        role == 'branch_admin' ||
        role == 'branch_manager' ||
        role == 'manager';
    if (!canApprove) {
      showAppErrorDialog(
        context,
        Exception('Only managers or admins can approve pricing reviews.'),
      );
      return;
    }
    setState(() => _loadingActionKey = 'pricing_review');
    try {
      final fresh = await ref.get();
      if (!fresh.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final freshOrder = LiveOrderReadModel.fromSnapshot(fresh);
      LiveOrderReadModel.ensureCanUpdateStatus(
        freshOrder,
        freshOrder.status,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
      );
      if (freshOrder.isCancelledLike ||
          LiveOrderReadModel.isTerminalStatus(freshOrder.status)) {
        throw const LiveOrderSafetyException(
          'Cannot approve pricing for a cancelled or completed order.',
        );
      }
      await ref.update({
        'pricingIntegrityFailed': FieldValue.delete(),
        'requiresReview': FieldValue.delete(),
        'fraudFlag': FieldValue.delete(),
        'pricingIntegrityVerified': true,
        'pricingIntegrityApprovedBy': userScope.userIdentifier,
        'pricingIntegrityApprovedAt': FieldValue.serverTimestamp(),
        'pricingIntegrityLog':
            'Approved by manager (${userScope.userIdentifier})',
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Order approved! KDS is now unblocked for this order.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingActionKey = null);
    }
  }

  // ─── Action Header (Top panel action buttons + rider assignment banner) ───
  Widget _buildActionHeader(
      BuildContext context,
      DocumentSnapshot doc,
      Map<String, dynamic> data,
      String status,
      String orderType,
      bool isDelivery,
      bool isDineIn,
      double total,
      bool isAutoAssigning,
      String riderId) {
    final isPickup = AppConstants.normalizeOrderType(orderType) ==
        AppConstants.orderTypePickup;
    final isTakeaway = AppConstants.normalizeOrderType(orderType) ==
        AppConstants.orderTypeTakeaway;
    final needsManualAssignment =
        status == AppConstants.statusNeedsAssignment && isDelivery;

    final actionBtns = _buildActionButtons(doc, data, status, isDelivery, isDineIn,
        isPickup, isTakeaway, riderId, isAutoAssigning, needsManualAssignment);

    final showAutoAssigningBanner = isAutoAssigning &&
        riderId.isEmpty &&
        !needsManualAssignment &&
        isDelivery &&
        !ResponsiveHelper.isMobile(context);

    if (!showAutoAssigningBanner && actionBtns.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showAutoAssigningBanner) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context)
                    .colorScheme
                    .primary
                    .withOpacity(0.18),
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Auto-assigning rider… see details below',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (actionBtns.isNotEmpty) const SizedBox(height: 10),
        ],
        if (actionBtns.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              if (actionBtns.length == 1) {
                return actionBtns.first;
              }
              const spacing = 8.0;
              final colWidth = constraints.maxWidth >= 300
                  ? (constraints.maxWidth - spacing) / 2.0
                  : constraints.maxWidth;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: actionBtns.asMap().entries.map((entry) {
                  final isOddLast = actionBtns.length.isOdd &&
                      entry.key == actionBtns.length - 1;
                  return SizedBox(
                    width: isOddLast ? constraints.maxWidth : colWidth,
                    child: entry.value,
                  );
                }).toList(),
              );
            },
          ),
      ],
    );
  }

  List<Widget> _buildActionButtons(
      DocumentSnapshot doc,
      Map<String, dynamic> data,
      String status,
      bool isDelivery,
      bool isDineIn,
      bool isPickup,
      bool isTakeaway,
      String riderId,
      bool isAutoAssigning,
      bool needsManualAssignment) {
    final List<Widget> buttons = [];
    final aggregatorCharge = _safeOrderAggregatorCharge(
      data,
      configs: widget.aggregatorConfigs,
      source: 'OrdersScreenLarge.actions.${widget.orderId}',
    );
    final bool isAlreadyPaid = _isOrderAlreadyPaid(data);
    final rafeeqExternalStatus = RafeeqDeliveryService.externalStatus(data);
    final bool isRafeeqApiActive = RafeeqDeliveryService.isRafeeqOrder(data,
            configs: widget.aggregatorConfigs) &&
        RafeeqDeliveryService.hasExternalDelivery(data) &&
        !const {'completed', 'cancelled', 'failed'}
            .contains(rafeeqExternalStatus);

    // Accept Order
    if (status == AppConstants.statusPending) {
      buttons.add(_actionBtn('Accept Order', Icons.check_circle,
          Theme.of(context).colorScheme.primary, () async {
        final ok = await _updateStatus(AppConstants.statusPreparing);
        if (ok &&
            PrinterConfigService.instance.autoPrintKotOnAccept &&
            mounted) {
          unawaited(PrintingService.printKOT(context, doc));
        }
      }, actionKey: 'status:${AppConstants.statusPreparing}'));
    }

    // Non-delivery flows
    if (!isDelivery) {
      if (status == AppConstants.statusPreparing) {
        buttons.add(_actionBtn(
            'Mark Prepared',
            Icons.check_circle_outline,
            Colors.teal.shade600,
            () => _updateStatus(AppConstants.statusPrepared),
            actionKey: 'status:${AppConstants.statusPrepared}'));
      }
      if (status == AppConstants.statusPrepared) {
        if (isDineIn) {
          buttons.add(_actionBtn(
              'Mark Served',
              Icons.restaurant_menu,
              Colors.green.shade600,
              () => _updateStatus(AppConstants.statusServed),
              actionKey: 'status:${AppConstants.statusServed}'));
        } else if (isPickup || isTakeaway) {
          buttons.add(_actionBtn(
              'Collected',
              Icons.shopping_bag_outlined,
              Colors.green.shade700,
              () => !isAlreadyPaid
                  ? _processPayment(doc, data)
                  : _updateStatus(AppConstants.statusCollected),
              actionKey: 'status:${AppConstants.statusCollected}'));
          if (!isAlreadyPaid) {
            buttons.add(_actionBtn(
                'Mark Paid', Icons.payments, Colors.blue.shade700, () {
              _processPayment(doc, data);
            }, actionKey: 'payment'));
          }
        }
      }

      if (status == AppConstants.statusServed && isDineIn) {
        if (!isAlreadyPaid) {
          buttons.add(
              _actionBtn('Mark Paid', Icons.payments, Colors.blue.shade700, () {
            _processPayment(doc, data);
          }, actionKey: 'payment'));
        }
      }

      if (needsManualAssignment) {
        buttons.add(_actionBtn(
            isDineIn ? 'Mark Served' : (isPickup ? 'Collected' : 'Mark Paid'),
            isDineIn ? Icons.restaurant_menu : Icons.local_mall,
            Colors.green.shade700,
            () => isDineIn
                ? _updateStatus(AppConstants.statusServed)
                : (isPickup
                    ? (!isAlreadyPaid
                        ? _processPayment(doc, data)
                        : _updateStatus(AppConstants.statusCollected))
                    : _processPayment(doc, data)),
            actionKey: isDineIn
                ? 'status:${AppConstants.statusServed}'
                : (isPickup
                    ? 'status:${AppConstants.statusCollected}'
                    : 'payment')));
      }
    }

    // Delivery flows
    if (isDelivery &&
        aggregatorCharge.isThirdPartyRiderFlow &&
        !ResponsiveHelper.isMobile(context)) {
      if (status == AppConstants.statusPreparing ||
          status == AppConstants.statusNeedsAssignment) {
        buttons.add(_actionBtn(
            'Mark as Ready',
            Icons.kitchen,
            Colors.blue.shade700,
            () => _updateStatus(AppConstants.statusPrepared),
            actionKey: 'status:${AppConstants.statusPrepared}'));
      }
      if (status == AppConstants.statusPrepared ||
          status == AppConstants.statusRiderAssigned) {
        buttons.add(_actionBtn(
            'Hand to Aggregator Rider',
            Icons.handshake_outlined,
            const Color(0xFF1565C0),
            () => _updateStatus(AppConstants.statusPickedUp),
            actionKey: 'status:${AppConstants.statusPickedUp}'));
      }
      if (!isRafeeqApiActive && status == AppConstants.statusPickedUp) {
        buttons.add(_actionBtn(
            'Mark Delivered',
            Icons.done_all,
            Colors.green.shade700,
            () => _updateStatus(AppConstants.statusDelivered),
            actionKey: 'status:${AppConstants.statusDelivered}'));
      }
    } else if (isDelivery && !ResponsiveHelper.isMobile(context)) {
      // 1. Assign Driver Button (if rider is absent)
      if ((status == AppConstants.statusPreparing ||
              status == AppConstants.statusPrepared ||
              status == AppConstants.statusNeedsAssignment) &&
          !isAutoAssigning &&
          !_isStartingAutoAssignment &&
          riderId.isEmpty &&
          aggregatorCharge.requiresOwnRider) {
        buttons.add(_actionBtn(
            aggregatorCharge.isAggregator
                ? 'Assign Own Rider'
                : (needsManualAssignment
                    ? 'Assign Driver (Manual)'
                    : 'Assign Driver'),
            Icons.person_add,
            needsManualAssignment
                ? Colors.orange.shade700
                : Theme.of(context).colorScheme.primary,
            _assignRiderManually,
            actionKey: 'assign_rider'));
      }

      // 2. Linear State Machine Advancements
      if (status == AppConstants.statusPreparing || status == AppConstants.statusNeedsAssignment) {
        buttons.add(_actionBtn(
            'Mark as Ready',
            Icons.kitchen,
            Colors.blue.shade700,
            () => _updateStatus(AppConstants.statusPrepared),
            actionKey: 'status:${AppConstants.statusPrepared}'));
      } else if (status == AppConstants.statusPrepared) {
        buttons.add(_actionBtn(
            'Hand to Rider',
            Icons.local_shipping,
            Colors.orange.shade700,
            () => _updateStatus(AppConstants.statusPickedUp),
            actionKey: 'status:${AppConstants.statusPickedUp}'));
        buttons.add(_actionBtn(
            'Mark Delivered',
            Icons.done_all,
            Colors.green.shade700,
            () => _updateStatus(AppConstants.statusDelivered),
            actionKey: 'status:${AppConstants.statusDelivered}'));
      } else if (status == AppConstants.statusRiderAssigned) {
        buttons.add(_actionBtn('Mark Picked Up', Icons.local_shipping,
            Colors.indigo, () => _updateStatus(AppConstants.statusPickedUp),
            actionKey: 'status:${AppConstants.statusPickedUp}'));
        buttons.add(_actionBtn(
            'Mark Delivered',
            Icons.done_all,
            Colors.green.shade700,
            () => _updateStatus(AppConstants.statusDelivered),
            actionKey: 'status:${AppConstants.statusDelivered}'));
      } else if (status == AppConstants.statusPickedUp) {
        buttons.add(_actionBtn(
            'Mark Delivered',
            Icons.done_all,
            Colors.green.shade700,
            () => _updateStatus(AppConstants.statusDelivered),
            actionKey: 'status:${AppConstants.statusDelivered}'));
      }

      // Record mid-flight payment for active delivery order
      if (!isAlreadyPaid && !const {'cancelled', 'refunded', 'voided'}.contains(status.toLowerCase())) {
        buttons.add(_actionBtn(
            'Record Payment', Icons.payments, Colors.teal.shade700, () {
          _processPayment(doc, data);
        }, actionKey: 'payment'));
      }
    }

    // Cancel (for non-terminal statuses)
    if (!LiveOrderReadModel.isTerminalStatus(status)) {
      buttons.add(SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _hasPendingAction ? null : _handleCancelPress,
          icon: _isActionLoading('cancel')
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.red.shade700,
                  ),
                )
              : const Icon(Icons.cancel, size: 16),
          label: const Text('Cancel Order',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.red,
            side: BorderSide(color: Colors.red.withOpacity(0.5)),
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ));
    }

    return buttons;
  }

  Widget _actionBtn(
    String label,
    IconData icon,
    Color color,
    VoidCallback onTap, {
    String? actionKey,
  }) {
    final isLoading = actionKey != null && _isActionLoading(actionKey);
    final isDisabled = _hasPendingAction;
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: isDisabled ? null : onTap,
        icon: isLoading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Icon(icon, size: 18),
        label: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 0,
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ROBUST RIDER SELECTION DIALOG
// ═══════════════════════════════════════════════════════════════════════════
// Uses a SINGLE-INDEX query (staffType == 'driver') with client-side
// filtering to avoid composite-index failures. Shows ALL riders with
// status badges so admin can override assignment even for busy riders.
// ═══════════════════════════════════════════════════════════════════════════
class _RiderSelectionDialog extends StatefulWidget {
  final String? currentBranchId;
  const _RiderSelectionDialog({required this.currentBranchId});

  @override
  State<_RiderSelectionDialog> createState() => _RiderSelectionDialogState();
}

class _RiderSelectionDialogState extends State<_RiderSelectionDialog> {
  String _searchQuery = '';
  String _statusFilter = 'all'; // all | available | busy | offline
  final TextEditingController _searchCtrl = TextEditingController();
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _ridersStream;

  @override
  void initState() {
    super.initState();
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collection(AppConstants.collectionStaff)
        .where('staffType', isEqualTo: 'driver');
    final branchId = widget.currentBranchId?.trim() ?? '';
    if (branchId.isNotEmpty) {
      query = query.where('branchIds', arrayContains: branchId);
    }
    _ridersStream = query.limit(200).snapshots();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic> _safeMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: theme.dialogBackgroundColor,
      titlePadding: EdgeInsets.zero,
      contentPadding: EdgeInsets.zero,
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      title: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Column(children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(Icons.delivery_dining, color: primary, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Assign Rider',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: theme.textTheme.bodyLarge?.color)),
                  Text(
                      widget.currentBranchId != null &&
                              widget.currentBranchId!.trim().isNotEmpty
                          ? 'Showing riders assigned to this branch'
                          : 'Showing all company riders',
                      style: TextStyle(
                          fontSize: 11,
                          color: theme.textTheme.bodySmall?.color)),
                ],
              ),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: Icon(Icons.close, size: 20, color: theme.disabledColor),
            ),
          ]),
          const SizedBox(height: 12),
          // ── Search ──
          TextField(
            controller: _searchCtrl,
            onChanged: (v) =>
                setState(() => _searchQuery = v.trim().toLowerCase()),
            decoration: InputDecoration(
              hintText: 'Search by name or phone...',
              prefixIcon: Icon(Icons.search, size: 18, color: theme.hintColor),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(Icons.close, size: 16, color: theme.hintColor),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: context.appColors.surfaceSubtle,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none),
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
              isDense: true,
            ),
            style: TextStyle(
                fontSize: 13, color: theme.textTheme.bodyLarge?.color),
          ),
          const SizedBox(height: 10),
          // ── Status Filter Chips ──
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildStatusChip('All', 'all', Icons.groups, primary),
                const SizedBox(width: 6),
                _buildStatusChip(
                    'Available', 'available', Icons.check_circle, Colors.green),
                const SizedBox(width: 6),
                _buildStatusChip(
                    'Busy', 'busy', Icons.delivery_dining, Colors.orange),
                const SizedBox(width: 6),
                _buildStatusChip(
                    'Offline', 'offline', Icons.cloud_off, Colors.grey),
              ],
            ),
          ),
        ]),
      ),
      content: Builder(builder: (dialogCtx) {
        final bounds = ResponsiveHelper.dialogConstraints(
          dialogCtx,
          maxWidth: 580,
          maxHeight: 540,
        );
        return SizedBox(
          width: bounds.maxWidth,
          height: bounds.maxHeight.clamp(320.0, 540.0),
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _ridersStream,
            builder: (context, snapshot) {
            if (snapshot.hasError) {
              debugPrint('Orders rider dialog failed: ${snapshot.error}');
              return _buildErrorState(
                'Refresh this dialog, then try assigning the order again.',
              );
            }
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: QoreListCardSkeleton(count: 4, padding: EdgeInsets.zero),
              );
            }
            if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
              return _buildEmptyState('No riders found in the system.\n'
                  'Add riders in Staff Management first.');
            }

            // ── CLIENT-SIDE FILTERING ──
            var riders = snapshot.data!.docs.where((doc) {
              final d = doc.data();
              if ((d['role'] ?? '').toString() == 'dev_admin') return false;
              if (d['isActive'] == false) return false;
              if (widget.currentBranchId == null ||
                  widget.currentBranchId!.trim().isEmpty) {
                return true;
              }
              return _isBranchMatch(d);
            }).toList();

            // 1. Apply search filter
            if (_searchQuery.isNotEmpty) {
              riders = riders.where((doc) {
                final d = doc.data();
                final name = (d['name'] ?? '').toString().toLowerCase();
                final phone = (d['phone'] ?? '').toString().toLowerCase();
                final email = (d['email'] ?? '').toString().toLowerCase();
                return name.contains(_searchQuery) ||
                    phone.contains(_searchQuery) ||
                    email.contains(_searchQuery);
              }).toList();
            }

            // 2. Apply status filter
            if (_statusFilter != 'all') {
              riders = riders.where((doc) {
                final d = doc.data();
                final status = _getRiderStatus(d);
                return status == _statusFilter;
              }).toList();
            }

            // 3. Sort: available first, then busy, then offline.
            //    Within each group, prioritize riders belonging to the order's branch.
            riders.sort((a, b) {
              final dA = a.data();
              final dB = b.data();
              final sA = _getRiderStatusPriority(dA);
              final sB = _getRiderStatusPriority(dB);
              if (sA != sB) return sA.compareTo(sB);

              // Within same status, prioritize branch match
              final brA = _isBranchMatch(dA);
              final brB = _isBranchMatch(dB);
              if (brA != brB) return brA ? -1 : 1;

              // Finally sort by name
              return (dA['name'] ?? '')
                  .toString()
                  .compareTo((dB['name'] ?? '').toString());
            });

            if (riders.isEmpty) {
              return _buildEmptyState(
                  'No riders match your filters.\nTry adjusting your search or filter.');
            }

            // ── Count badges ──
            final allDocs = snapshot.data!.docs;
            final availableCount = allDocs
                .where((d) =>
                    _isBranchMatchOrUnscoped(d.data()) &&
                    _getRiderStatus(d.data()) == 'available')
                .length;
            final busyCount = allDocs
                .where((d) =>
                    _isBranchMatchOrUnscoped(d.data()) &&
                    _getRiderStatus(d.data()) == 'busy')
                .length;

            return Column(children: [
              // ── Summary bar ──
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(children: [
                  Expanded(
                    child: Text('${riders.length} rider${riders.length == 1 ? '' : 's'}',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: theme.textTheme.bodySmall?.color)),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                        color: Colors.green.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8)),
                    child: Text('$availableCount available',
                        style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: Colors.green)),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                        color: Colors.orange.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8)),
                    child: Text('$busyCount busy',
                        style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: Colors.orange)),
                  ),
                ]),
              ),
              const Divider(height: 1),
              // ── Rider list ──
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: riders.length,
                  itemBuilder: (context, index) {
                    final doc = riders[index];
                    final d = doc.data();
                    final riderStatus = _getRiderStatus(d);
                    final name = d['name']?.toString() ?? 'Unnamed';
                    final phone = d['phone']?.toString() ?? '';
                    final isActive = d['isActive'] != false;
                    final vehicleMap = _safeMap(d['vehicle']);
                    final vehicleType = vehicleMap['type']?.toString() ?? '';
                    final assignedOrder =
                        d['assignedOrderId']?.toString() ?? '';
                    final branchMatch = _isBranchMatch(d);

                    // Status badge config
                    Color statusColor;
                    String statusLabel;
                    IconData statusIcon;
                    switch (riderStatus) {
                      case 'available':
                        statusColor = Colors.green;
                        statusLabel = 'Available';
                        statusIcon = Icons.check_circle;
                        break;
                      case 'busy':
                        statusColor = Colors.orange;
                        statusLabel = 'Busy';
                        statusIcon = Icons.delivery_dining;
                        break;
                      default:
                        statusColor = Colors.grey;
                        statusLabel = 'Offline';
                        statusIcon = Icons.cloud_off;
                    }

                    if (!isActive) {
                      statusColor = Colors.red;
                      statusLabel = 'Inactive';
                      statusIcon = Icons.block;
                    }

                    return Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 3),
                      child: Material(
                        color: context.appColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: !isActive
                              ? null
                              : () => _handleRiderTap(
                                  context, doc.id, name, riderStatus,
                                  assignedOrder:
                                      assignedOrder), // ✅ returns (riderId, forceAssign)
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: branchMatch
                                    ? primary.withOpacity(0.3)
                                    : theme.dividerColor,
                                width: branchMatch ? 1.5 : 1,
                              ),
                            ),
                            child: Row(children: [
                              // Avatar
                              Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: statusColor.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Center(
                                  child: Text(
                                    name.isNotEmpty
                                        ? name[0].toUpperCase()
                                        : '?',
                                    style: TextStyle(
                                        color: statusColor,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 18),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              // Info
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Flexible(
                                        child: Text(name,
                                            style: TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 13,
                                                color: theme.textTheme.bodyLarge
                                                    ?.color),
                                            overflow: TextOverflow.ellipsis),
                                      ),
                                      if (branchMatch) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 5, vertical: 1),
                                          decoration: BoxDecoration(
                                              color: primary.withOpacity(0.1),
                                              borderRadius:
                                                  BorderRadius.circular(4)),
                                          child: Text('BRANCH',
                                              style: TextStyle(
                                                  fontSize: 8,
                                                  fontWeight: FontWeight.w800,
                                                  color: primary)),
                                        ),
                                      ],
                                    ]),
                                      const SizedBox(height: 4),
                                      Wrap(
                                        spacing: 12,
                                        runSpacing: 2,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          if (phone.isNotEmpty)
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.phone,
                                                    size: 13,
                                                    color: theme.textTheme
                                                        .bodySmall?.color),
                                                const SizedBox(width: 4),
                                                Text(phone,
                                                    style: TextStyle(
                                                        fontSize: 12.5,
                                                        color: theme.textTheme
                                                            .bodySmall?.color)),
                                              ],
                                            ),
                                          if (vehicleType.isNotEmpty)
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.two_wheeler,
                                                    size: 13,
                                                    color: theme.textTheme
                                                        .bodySmall?.color),
                                                const SizedBox(width: 4),
                                                Text(vehicleType,
                                                    style: TextStyle(
                                                        fontSize: 12.5,
                                                        color: theme.textTheme
                                                            .bodySmall?.color)),
                                              ],
                                            ),
                                        ],
                                      ),
                                    if (riderStatus == 'busy' &&
                                        assignedOrder.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                            'On order: #${assignedOrder.length > 6 ? assignedOrder.substring(0, 6).toUpperCase() : assignedOrder}',
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: Colors.orange,
                                                fontWeight: FontWeight.w600)),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              // Status badge
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                    color: statusColor.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(12)),
                                child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(statusIcon,
                                          size: 12, color: statusColor),
                                      const SizedBox(width: 4),
                                      Text(statusLabel,
                                          style: TextStyle(
                                              color: statusColor,
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold)),
                                    ]),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ]);
          },
        ),
      );
    }),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel',
              style: TextStyle(color: theme.textTheme.bodySmall?.color)),
        ),
      ],
    );
  }

  Widget _buildStatusChip(
      String label, String value, IconData icon, Color color) {
    final isSelected = _statusFilter == value;
    return FilterChip(
      showCheckmark: false,
      avatar: Icon(icon, size: 14, color: isSelected ? Colors.white : color),
      label: Text(label),
      selected: isSelected,
      selectedColor: color,
      backgroundColor: color.withOpacity(0.08),
      labelStyle: TextStyle(
        color: isSelected ? Colors.white : color,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
        fontSize: 11,
      ),
      onSelected: (_) => setState(() => _statusFilter = value),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: isSelected ? color : color.withOpacity(0.3)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _buildEmptyState(String message) {
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Center(
      child: Padding(
        padding: EdgeInsets.all(compact ? 20 : 32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.person_off_outlined,
              size: 56, color: Colors.grey.shade400),
          const SizedBox(height: 16),
          Text(message,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Colors.grey.shade600, fontSize: 13, height: 1.4)),
        ]),
      ),
    );
  }

  Widget _buildErrorState(String error) {
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Center(
      child: Padding(
        padding: EdgeInsets.all(compact ? 20 : 32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.error_outline, size: 48, color: Colors.red.shade300),
          const SizedBox(height: 16),
          Text('Failed to load riders',
              style: TextStyle(
                  color: Colors.red.shade700,
                  fontSize: 14,
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(error,
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600, fontSize: 11)),
        ]),
      ),
    );
  }

  /// Determine rider status from Firestore data using client-side logic.
  /// This avoids requiring composite indexes.
  String _getRiderStatus(Map<String, dynamic> data) {
    final status = (data['status'] ?? '').toString().toLowerCase();
    final isAvailable = data['isAvailable'] == true;
    final assignedOrder = (data['assignedOrderId'] ?? '').toString();
    final isActive = data['isActive'] != false;

    if (!isActive) return 'offline';
    if (status == 'offline' || status.isEmpty) return 'offline';
    if (assignedOrder.isNotEmpty || !isAvailable || status == 'on_delivery') {
      return 'busy';
    }
    return 'available';
  }

  /// Priority sort: available=0, busy=1, offline=2
  int _getRiderStatusPriority(Map<String, dynamic> data) {
    switch (_getRiderStatus(data)) {
      case 'available':
        return 0;
      case 'busy':
        return 1;
      default:
        return 2;
    }
  }

  /// Check if rider belongs to the order's branch
  bool _isBranchMatch(Map<String, dynamic> data) {
    if (data['isActive'] == false ||
        (data['role'] ?? '').toString() == 'dev_admin') {
      return false;
    }
    if (widget.currentBranchId == null || widget.currentBranchId!.isEmpty) {
      return true;
    }
    final branchIds = data['branchIds'];
    if (branchIds is List) {
      return branchIds.contains(widget.currentBranchId);
    }
    return false;
  }

  bool _isBranchMatchOrUnscoped(Map<String, dynamic> data) {
    if (widget.currentBranchId == null || widget.currentBranchId!.isEmpty) {
      return data['isActive'] != false &&
          (data['role'] ?? '').toString() != 'dev_admin';
    }
    return data['isActive'] != false &&
        (data['role'] ?? '').toString() != 'dev_admin' &&
        _isBranchMatch(data);
  }

  /// Handle rider tap — available riders get assigned immediately,
  /// busy riders get a confirmation dialog (with forceAssign=true),
  /// offline riders are blocked.
  /// ✅ Bug #1 fix: Returns a record (riderId, forceAssign) so the caller
  /// can correctly invoke manualAssignRider(forceAssign: true) for busy riders.
  void _handleRiderTap(
      BuildContext context, String riderId, String riderName, String status,
      {String assignedOrder = ''}) {
    if (status == 'offline') {
      showAppErrorDialog(
        context,
        Exception(
          'Cannot assign an offline rider. They must come online first.',
        ),
      );
      return;
    }

    if (status == 'busy') {
      // Show confirmation dialog for busy rider
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(children: [
            const Icon(Icons.warning_amber_rounded,
                color: Colors.orange, size: 24),
            const SizedBox(width: 10),
            const Expanded(
              child: Text('Reassign Busy Rider?',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
              '$riderName is currently on another delivery'
              '${assignedOrder.isNotEmpty ? ' (#${assignedOrder.length > 6 ? assignedOrder.substring(0, 6).toUpperCase() : assignedOrder})' : ''}.\n\n'
              'Reassigning will override their current assignment. '
              'Use this only if the other order is already completed or can wait.',
              style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: Theme.of(ctx).textTheme.bodyMedium?.color),
            ),
          ]),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel',
                  style: TextStyle(
                      color: Theme.of(ctx).textTheme.bodySmall?.color)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              child: const Text('Force Assign',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ).then((confirmed) {
        if (confirmed == true && context.mounted) {
          // ✅ forceAssign = true for busy riders
          Navigator.pop(context, (riderId, true));
        }
      });
      return;
    }

    // Available rider — assign directly, no force needed
    Navigator.pop(context, (riderId, false));
  }
}
