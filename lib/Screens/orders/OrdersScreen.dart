import 'dart:async';
import '../../utils/app_logger.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/OrderService.dart';
import '../../services/orders/order_mutation_service.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/PrintingService.dart';
import '../../Widgets/RiderAssignment.dart';
import '../../Widgets/AutoAssignmentTracker.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/CancellationDialog.dart'; // ✅ Shared cancellation dialog
import '../../main.dart';
import '../../constants.dart';
import '../../Widgets/BranchFilterService.dart'; // ✅ Added
import '../../Widgets/OrderUIComponents.dart'; // ✅ Shared UI components
import '../../utils/responsive_helper.dart'; // ✅ Responsive utility
import '../large/OrdersScreenLarge.dart'; // ✅ Large Screen Implementation
import '../../utils/currency_formatter.dart';
import '../../utils/order_address_formatter.dart';
import '../../services/core/global_search_service.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/orders/live_order_safety.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/safe_firestore_value.dart';

// Service for handling cross-screen order selection/highlighting
class OrderSelectionService {
  static Map<String, dynamic> _selectedOrder = {};

  static void setSelectedOrder({
    String? orderId,
    String? orderType,
    String? status,
  }) {
    _selectedOrder = {
      'orderId': orderId,
      'orderType': orderType,
      'status': status,
    };
  }

  static Map<String, dynamic> getSelectedOrder() {
    return _selectedOrder;
  }

  static void clearSelectedOrder() {
    _selectedOrder = {};
  }
}

AggregatorOrderCharge _safeMobileAggregatorCharge(
  Map<String, dynamic> data, {
  String source = 'OrdersScreen',
}) {
  try {
    return AggregatorService.calculateOrderCharge(data);
  } catch (error, stackTrace) {
    AppLogger.error('[$source] Aggregator charge unavailable', error: error, stackTrace: stackTrace);
    final total = SafeFirestoreValue.number(data['totalAmount']);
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

class OrdersScreen extends StatefulWidget {
  final String? initialOrderType;
  final String? initialStatus;
  final String? initialOrderId;

  const OrdersScreen({
    super.key,
    this.initialOrderType,
    this.initialStatus,
    this.initialOrderId,
  });

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late TabController _tabController;
  late ScrollController _scrollController;
  String _selectedStatus = 'all';

  final OrderService _orderService = OrderService();

  bool _shouldHighlightOrder = false;
  final Set<String> _processingOrderIds = {};

  String? _orderToScrollTo;
  String? _orderToScrollType;
  String? _orderToScrollStatus;

  final Map<String, String> _orderTypeMap = {
    'Delivery': 'delivery',
    'Takeaway': 'takeaway',
    'Pickup': 'pickup',
    'Dine-in': 'dine_in',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController = ScrollController();

    final selectedOrder = OrderSelectionService.getSelectedOrder();
    if (selectedOrder['orderId'] != null) {
      _orderToScrollTo = selectedOrder['orderId'];
      _orderToScrollType = selectedOrder['orderType'];
      _orderToScrollStatus = selectedOrder['status'];
      _shouldHighlightOrder = true;

      if (_orderToScrollStatus != null &&
          _getStatusValues().contains(_orderToScrollStatus)) {
        _selectedStatus = _orderToScrollStatus!;
      }
    }

    int initialTabIndex = 0;
    if (widget.initialOrderType != null) {
      final orderTypes = _orderTypeMap.values.toList();
      initialTabIndex = orderTypes.indexOf(widget.initialOrderType!);
      if (initialTabIndex == -1) initialTabIndex = 0;
    } else if (_orderToScrollType != null) {
      final orderTypes = _orderTypeMap.values.toList();
      initialTabIndex = orderTypes.indexOf(_orderToScrollType!);
      if (initialTabIndex == -1) initialTabIndex = 0;
    }

    // Load branch names if needed (for multi-branch users)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initBranchFilter();
    });

    _tabController = TabController(
      length: _orderTypeMap.length,
      vsync: this,
      initialIndex: initialTabIndex,
    );

    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) {
        setState(() {
          _shouldHighlightOrder =
              widget.initialOrderId != null || _orderToScrollTo != null;
        });
      }
    });

    _shouldHighlightOrder =
        widget.initialOrderId != null || _orderToScrollTo != null;
  }

  void _initBranchFilter() {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    if (userScope.branchIds.length > 1 && !branchFilter.isLoaded) {
      branchFilter.loadBranchNames(userScope.branchIds);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    OrderSelectionService.clearSelectedOrder();
    _tabController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (mounted) setState(() {});
    }
  }

  List<String> _getStatusValues() {
    return [
      'all',
      AppConstants.statusPending,
      AppConstants.statusPreparing,
      AppConstants.statusRiderAssigned,
      AppConstants.statusPickedUp,
      AppConstants.statusDelivered,
      AppConstants.statusCancelled,
      AppConstants.statusNeedsAssignment,
    ];
  }

  Future<void> updateOrderStatus(String orderId, String newStatus,
      {String? reason}) async {
    if (!mounted) return;

    // ✅ Network connectivity check
    if (!await NetworkUtils.hasConnectivity()) {
      if (mounted) {
        NetworkUtils.showNetworkError(context);
      }
      return;
    }

    if (!mounted) return;

    setState(() {
      _processingOrderIds.add(orderId);
    });

    try {
      final userScope = context.read<UserScopeService>();
      final latest = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (!latest.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
      LiveOrderReadModel.ensureCanUpdateStatus(
        latestOrder,
        newStatus,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
      );

      if (!mounted) return;
      await _orderService.updateOrderStatus(
        context,
        orderId,
        newStatus,
        reason: reason,
        currentUserEmail: userScope.userIdentifier, // ✅ Support phone users
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                'Order status updated to "${StatusUtils.getDisplayText(newStatus)}"'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } catch (e, stack) {
      AppLogger.error('OrdersScreen status update failed', error: e, stackTrace: stack, context: {'orderId': orderId});
      if (mounted) {
        // ✅ User-friendly error message
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _processingOrderIds.remove(orderId);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return OrdersScreenLarge(
        initialOrderType: widget.initialOrderType,
        initialOrderId: widget.initialOrderId,
      );
    }

    return ColoredBox(
      color: context.appColors.pageBackground,
      child: Column(
        children: [
          _buildOrderTypeTabs(),
          _buildEnhancedStatusFilterBar(),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: _orderTypeMap.values.map((orderTypeKey) {
                return _buildOrdersList(orderTypeKey);
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  // Same branch selector logic as DashboardScreen
  Widget _buildBranchSelector(
      UserScopeService userScope, BranchFilterService branchFilter) {
    return Container(
      margin: const EdgeInsets.only(right: 12),
      child: PopupMenuButton<String>(
        offset: const Offset(0, 45),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF8AB4F8).withOpacity(0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFF8AB4F8).withOpacity(0.3)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.store, size: 18, color: const Color(0xFF8AB4F8)),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 100),
                child: Text(
                  branchFilter.selectedBranchId == null
                      ? 'All Branches'
                      : branchFilter
                          .getBranchName(branchFilter.selectedBranchId!),
                  style: const TextStyle(
                    color: Color(0xFF8AB4F8),
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.arrow_drop_down,
                  color: const Color(0xFF8AB4F8), size: 20),
            ],
          ),
        ),
        itemBuilder: (context) => [
          PopupMenuItem<String>(
            value: BranchFilterService.allBranchesValue,
            child: Row(children: [
              Icon(
                  branchFilter.selectedBranchId == null
                      ? Icons.check_circle
                      : Icons.circle_outlined,
                  size: 18,
                  color: branchFilter.selectedBranchId == null
                      ? const Color(0xFF8AB4F8)
                      : Colors.grey),
              const SizedBox(width: 10),
              const Text('All Branches'),
            ]),
          ),
          const PopupMenuDivider(),
          ...userScope.branchIds.map((branchId) => PopupMenuItem<String>(
                value: branchId,
                child: Row(children: [
                  Icon(
                      branchFilter.selectedBranchId == branchId
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      size: 18,
                      color: branchFilter.selectedBranchId == branchId
                          ? const Color(0xFF8AB4F8)
                          : Colors.grey),
                  const SizedBox(width: 10),
                  Flexible(
                      child: Text(branchFilter.getBranchName(branchId),
                          overflow: TextOverflow.ellipsis)),
                ]),
              )),
        ],
        onSelected: (value) => branchFilter.selectBranch(value),
      ),
    );
  }

  Widget _buildOrderTypeTabs() {
    return QoreMobileTabBar(
      controller: _tabController,
      isScrollable: true,
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      tabs: _orderTypeMap.keys.map((tabName) {
        return Tab(text: tabName);
      }).toList(),
    );
  }

  Widget _buildEnhancedStatusFilterBar() {
    final colors = context.appColors;
    return QoreMobileCard(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.filter_list_rounded,
                    color: colors.primary,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Filter by Status',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Row(
              children: [
                _buildEnhancedStatusChip('All', 'all', Icons.apps_rounded),
                _buildEnhancedStatusChip('Placed', AppConstants.statusPending,
                    Icons.schedule_rounded),
                _buildEnhancedStatusChip('Preparing',
                    AppConstants.statusPreparing, Icons.restaurant_rounded),
                _buildEnhancedStatusChip(
                    'Prepared',
                    AppConstants.statusPrepared,
                    Icons.check_circle_outline_rounded),
                _buildEnhancedStatusChip('Served', AppConstants.statusServed,
                    Icons.restaurant_menu_rounded),
                _buildEnhancedStatusChip(
                    'Needs Assign',
                    AppConstants.statusNeedsAssignment,
                    Icons.person_pin_circle_outlined),
                _buildEnhancedStatusChip(
                    'Rider Assigned',
                    AppConstants.statusRiderAssigned,
                    Icons.delivery_dining_rounded),
                _buildEnhancedStatusChip('Picked Up',
                    AppConstants.statusPickedUp, Icons.local_shipping_rounded),
                _buildEnhancedStatusChip('Delivered',
                    AppConstants.statusDelivered, Icons.check_circle_rounded),
                _buildEnhancedStatusChip(
                    'Paid', AppConstants.statusPaid, Icons.payments_rounded),
                _buildEnhancedStatusChip('Collected',
                    AppConstants.statusCollected, Icons.shopping_bag_rounded),
                _buildEnhancedStatusChip('Cancelled',
                    AppConstants.statusCancelled, Icons.cancel_rounded),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEnhancedStatusChip(String label, String value, IconData icon) {
    final bool isSelected = _selectedStatus == value;
    Color chipColor;
    switch (value) {
      case AppConstants.statusPending:
      case AppConstants.statusNeedsAssignment:
        chipColor = Colors.orange;
        break;
      case AppConstants.statusPreparing:
        chipColor = Colors.teal;
        break;
      case AppConstants.statusRiderAssigned:
        chipColor = Colors.purple;
        break;
      case AppConstants.statusPickedUp:
        chipColor = Theme.of(context).colorScheme.primary;
        break;
      case AppConstants.statusDelivered:
        chipColor = Colors.green;
        break;
      case AppConstants.statusCancelled:
        chipColor = Colors.red;
        break;
      default:
        chipColor = Theme.of(context).colorScheme.primary;
    }

    return Container(
      margin: const EdgeInsets.only(right: 12),
      child: QoreMobileFilterChip(
        label: label,
        icon: icon,
        color: chipColor,
        selected: isSelected,
        onSelected: (selected) {
          setState(() {
            _selectedStatus = selected ? value : 'all';
            _shouldHighlightOrder =
                widget.initialOrderId != null || _orderToScrollTo != null;
          });
        },
      ),
    );
  }

  Widget _buildOrdersList(String orderType) {
    // ✅ FIX: Use watch for both so screen reacts to branch changes from backend
    final userScope = context.watch<UserScopeService>();
    final branchFilter =
        context.watch<BranchFilterService>(); // Watch for filter changes

    // Get branches to filter by (respects branch selector)
    // When "All Branches" is selected (null), getFilterBranchIds returns userScope.branchIds
    final effectiveFilterIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;

    // ✅ IMPROVED: Add RefreshIndicator for pull-to-refresh
    return RefreshIndicator(
      onRefresh: () async {
        // Force rebuild by triggering setState
        if (mounted) setState(() {});
        // Small delay to show refresh indicator
        await Future.delayed(const Duration(milliseconds: 300));
      },
      color: context.appColors.primary,
      // ✅ FIX: Use getOrdersStreamMerged to handle both branchId and branchIds fields
      child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
        stream: _orderService.getOrdersStreamMerged(
          orderType: orderType,
          status: _selectedStatus,
          userScope: userScope,
          filterBranchIds: effectiveFilterIds,
        ),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const QoreMobileAsyncState(
              title: 'Loading orders',
              message: 'Fetching the latest branch orders.',
              icon: Icons.receipt_long_outlined,
              isLoading: true,
            );
          }

          if (snapshot.hasError) {
            // ✅ IMPROVED: User-friendly error display
            debugPrint('❌ OrdersScreen StreamBuilder error: ${snapshot.error}');
            return QoreMobileAsyncState(
              title: 'Unable to load orders',
              message: 'Pull down to refresh, or check branch access.',
              icon: Icons.error_outline_rounded,
              onRetry: () => setState(() {}),
            );
          }

          var docs = snapshot.data ?? [];

          // Apply global search filter if present
          if (currentSearchQuery.isNotEmpty) {
            docs = docs.where((doc) {
              final d = doc.data();
              final orderNum = SafeFirestoreValue.text(
                d['dailyOrderNumber'],
                fallback: doc.id,
              ).toLowerCase();
              final customer =
                  SafeFirestoreValue.text(d['customerName']).toLowerCase();
              final phone =
                  SafeFirestoreValue.text(d['customerPhone']).toLowerCase();
              final table =
                  SafeFirestoreValue.text(d['tableNumber']).toLowerCase();

              return orderNum.contains(currentSearchQuery) ||
                  customer.contains(currentSearchQuery) ||
                  phone.contains(currentSearchQuery) ||
                  table.contains(currentSearchQuery);
            }).toList();
          }

          if (docs.isEmpty) {
            // ✅ IMPROVED: Wrap in ListView for pull-to-refresh to work on empty state
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: MediaQuery.of(context).size.height * 0.5,
                  child: Center(
                    child: const QoreMobileAsyncState(
                      title: 'No orders found',
                      message: 'Pull down to refresh.',
                      icon: Icons.receipt_long_outlined,
                    ),
                  ),
                ),
              ],
            );
          }

          // ✅ RESPONSIVE UPDATE: Use GridView for larger screens
          if (ResponsiveHelper.isTablet(context) ||
              ResponsiveHelper.isDesktop(context)) {
            return GridView.builder(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(20),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: ResponsiveHelper.isDesktop(context) ? 3 : 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 1.5, // Adjust based on content density
              ),
              itemCount: docs.length,
              itemBuilder: (context, index) {
                final orderDoc = docs[index];
                final isHighlighted = _shouldHighlightOrder &&
                    (orderDoc.id == widget.initialOrderId ||
                        orderDoc.id == _orderToScrollTo);

                return _OrderCard(
                  key: ValueKey(orderDoc.id),
                  order: orderDoc,
                  orderType: orderType,
                  onStatusChange: updateOrderStatus,
                  isHighlighted: isHighlighted,
                  isProcessing: _processingOrderIds.contains(orderDoc.id),
                );
              },
            );
          }

          return ListView.separated(
            controller: _scrollController,
            physics:
                const AlwaysScrollableScrollPhysics(), // ✅ Enable pull-down even with items
            padding:
                const EdgeInsets.fromLTRB(16, 10, 16, qoreMobileNavHeight + 24),
            itemCount: docs.length,
            separatorBuilder: (_, __) => const SizedBox(height: 16),
            itemBuilder: (context, index) {
              final orderDoc = docs[index];
              final isHighlighted = _shouldHighlightOrder &&
                  (orderDoc.id == widget.initialOrderId ||
                      orderDoc.id == _orderToScrollTo);

              return _OrderCard(
                key: ValueKey(orderDoc.id),
                order: orderDoc,
                orderType: orderType,
                onStatusChange: updateOrderStatus,
                isHighlighted: isHighlighted,
                isProcessing: _processingOrderIds.contains(orderDoc.id),
              );
            },
          );
        },
      ),
    );
  }
}

class _OrderCard extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> order;
  final String orderType;
  final Function(String, String, {String? reason}) onStatusChange;
  final bool isHighlighted;
  final bool isProcessing;

  const _OrderCard({
    super.key,
    required this.order,
    required this.orderType,
    required this.onStatusChange,
    this.isHighlighted = false,
    this.isProcessing = false,
  });

  @override
  State<_OrderCard> createState() => _OrderCardState();
}

class _OrderCardState extends State<_OrderCard> {
  bool _isAssigning = false;
  bool _isProcessingRefund = false;

  // ✅ IMPROVED: Use shared StatusUtils (removed duplicate code)
  Color _getStatusColor(String status) => StatusUtils.getColor(status);

  Color _getStatusColorForOrderType(String status, String orderType) =>
      StatusUtils.getColorForOrderType(status, orderType);

  Future<void> _showRefundConfirmationDialog(
      BuildContext context, bool isApprove, String? imageUrl) async {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(
                isApprove ? Icons.check_circle_outline : Icons.highlight_off,
                color: isApprove ? Colors.green : Colors.red,
                size: 28,
              ),
              const SizedBox(width: 10),
              Text(
                isApprove ? 'Approve Refund' : 'Reject Refund',
                style: TextStyle(
                  color: isApprove ? Colors.green[800] : Colors.red[800],
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: ListBody(
              children: <Widget>[
                Text(
                  isApprove
                      ? 'Are you sure you want to APPROVE this refund request?'
                      : 'Are you sure you want to REJECT this refund request?',
                  style: const TextStyle(fontSize: 16),
                ),
                const SizedBox(height: 10),
                Text(
                  isApprove
                      ? 'This will mark the order as "Refunded" and update the timestamps.'
                      : 'The refund request will be marked as "Rejected".',
                  style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
              onPressed: () {
                Navigator.of(context).pop();
              },
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: isApprove ? Colors.green : Colors.red,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              child:
                  const Text('Confirm', style: TextStyle(color: Colors.white)),
              onPressed: () {
                Navigator.of(context).pop();
                _handleRefundAction(isApprove, imageUrl);
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> _handleRefundAction(bool approved, String? proofImageUrl) async {
    if (_isProcessingRefund) return;
    setState(() => _isProcessingRefund = true);
    try {
      final userScope = context.read<UserScopeService>();
      final latest = await widget.order.reference.get();
      if (!latest.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
      LiveOrderReadModel.ensureCanHandleRefund(
        latestOrder,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
      );

      await OrderMutationService().handleRefund(
        orderId: widget.order.id,
        approved: approved,
      );

      if (mounted) {
        final refundStatus = approved ? 'accepted' : 'rejected';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Refund request $refundStatus'),
            backgroundColor: approved ? Colors.green : Colors.grey,
          ),
        );
      }
    } catch (e, stack) {
      AppLogger.error('OrdersScreen refund action failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessingRefund = false);
      }
    }
  }

  Widget _buildRefundManagementSection(Map<String, dynamic> data) {
    final refund = LiveOrderReadModel.mapFrom(data['refundRequest']);
    if (refund.isEmpty ||
        SafeFirestoreValue.text(refund['status']).toLowerCase() != 'pending') {
      return const SizedBox.shrink();
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.money_off, color: Colors.red.shade700),
              const SizedBox(width: 8),
              Text(
                'Refund Request',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Colors.red.shade900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Reason:',
            style: TextStyle(
                fontWeight: FontWeight.bold, color: Colors.red.shade900),
          ),
          Text(
            refund['reason'] ?? 'No reason provided',
            style: TextStyle(color: Colors.red.shade800),
          ),
          const SizedBox(height: 12),
          if (refund['imageUrl'] != null &&
              refund['imageUrl'].toString().isNotEmpty) ...[
            Text(
              'Proof Image:',
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: Colors.red.shade900),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                refund['imageUrl'],
                height: 200,
                width: double.infinity,
                fit: BoxFit.cover,
                // ✅ IMPROVED: Add loading indicator
                loadingBuilder: (context, child, loadingProgress) {
                  if (loadingProgress == null) return child;
                  return Container(
                    height: 200,
                    color: Colors.grey.shade200,
                    child: Center(
                      child: CircularProgressIndicator(
                        value: loadingProgress.expectedTotalBytes != null
                            ? loadingProgress.cumulativeBytesLoaded /
                                loadingProgress.expectedTotalBytes!
                            : null,
                        strokeWidth: 2,
                        color: Colors.red.shade400,
                      ),
                    ),
                  );
                },
                // ✅ IMPROVED: Better error display
                errorBuilder: (context, error, stackTrace) => Container(
                  height: 100,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.broken_image, color: Colors.grey, size: 32),
                      SizedBox(height: 4),
                      Text('Image unavailable',
                          style: TextStyle(color: Colors.grey, fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (_isProcessingRefund)
            const Center(
                child: Padding(
                    padding: EdgeInsets.all(8),
                    child: CircularProgressIndicator()))
          else
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.close, size: 16),
                    label: const Text('Reject'),
                    onPressed: () => _showRefundConfirmationDialog(
                        context, false, refund['imageUrl']),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.grey.shade700,
                      side: BorderSide(color: Colors.grey.shade400),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.check, size: 16),
                    label: const Text('Approve'),
                    onPressed: () => _showRefundConfirmationDialog(
                        context, true, refund['imageUrl']),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  bool _isCancelling = false;

  Future<void> _handleCancelPress(BuildContext context) async {
    if (_isCancelling) return;
    setState(() => _isCancelling = true);
    try {
    // ✅ Use NetworkUtils which handles web platform properly
    if (!await NetworkUtils.hasConnectivity()) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception('Internet connection required to cancel orders.'),
        );
      }
      return;
    }

    if (!context.mounted) return;
    final String? reason = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const CancellationReasonDialog(),
    );

      if (reason != null && reason.isNotEmpty) {
        widget.onStatusChange(widget.order.id, AppConstants.statusCancelled,
            reason: reason);
      }
    } finally {
      if (mounted) setState(() => _isCancelling = false);
    }
  }

  Future<void> _assignRiderManually(BuildContext parentContext) async {
    if (_isAssigning) return;
    setState(() => _isAssigning = true);
    try {
    // Capture the ScaffoldMessengerState BEFORE async operations
    // This ensures we have a valid reference even if the dialog dismisses
    final scaffoldMessenger = ScaffoldMessenger.of(parentContext);

    // data is not available here, accessing widget.order.data()
    final data = widget.order.data();
    final userScope =
        Provider.of<UserScopeService>(parentContext, listen: false);
    try {
      final latest = await widget.order.reference.get();
      if (!latest.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
      final charge = _safeMobileAggregatorCharge(
        latestOrder.data,
        source: 'OrdersScreen.assign.precheck.${widget.order.id}',
      );
      LiveOrderReadModel.ensureCanAssignRider(
        latestOrder,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
        isThirdPartyRiderFlow: charge.isThirdPartyRiderFlow,
      );
    } catch (e, stack) {
      AppLogger.error('OrdersScreen rider pre-check failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
      if (parentContext.mounted) {
        showAppErrorDialog(
          parentContext,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
      return;
    }
    
    if (!parentContext.mounted) return;
    
    // Orders must carry canonical branchIds.
    String? orderBranchId;

    if (data['branchIds'] is List && (data['branchIds'] as List).isNotEmpty) {
      orderBranchId = data['branchIds'][0].toString();
    }

    // Final Fallback for SuperAdmin or malformed data: Use current user's first branch
    if (orderBranchId == null) {
      if (userScope.branchIds.isNotEmpty) {
        orderBranchId = userScope.branchIds.first;
      }
    }

    final riderId = await showDialog<String>(
      context: parentContext,
      builder: (dialogContext) =>
          _RiderSelectionDialog(currentBranchId: orderBranchId),
    );

    if (riderId != null && riderId.isNotEmpty) {
      try {
        final latest = await widget.order.reference.get();
        final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
        final charge = _safeMobileAggregatorCharge(
          latestOrder.data,
          source: 'OrdersScreen.assign.latest.${widget.order.id}',
        );
        LiveOrderReadModel.ensureCanAssignRider(
          latestOrder,
          userScope.branchIds,
          hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
          isThirdPartyRiderFlow: charge.isThirdPartyRiderFlow,
        );
        final result = await RiderAssignmentService.manualAssignRider(
          orderId: widget.order.id,
          riderId: riderId,
        );

        if (mounted) {
          // Use the pre-captured ScaffoldMessengerState (always valid)
          scaffoldMessenger.showSnackBar(
            SnackBar(
              content: Text(result.message),
              backgroundColor: result.backgroundColor,
            ),
          );
        }
      } catch (e, stack) {
        AppLogger.error('OrdersScreen rider assignment failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
        if (parentContext.mounted) {
          showAppErrorDialog(
            parentContext,
            Exception(LiveOrderReadModel.friendlyError(e)),
          );
        }
      }
    }
    } finally {
      if (mounted) setState(() => _isAssigning = false);
    }
  }

  Widget _buildActionButtons(BuildContext context, String status) {
    if (widget.isProcessing || _isAssigning) {
      return const SizedBox(
        width: double.infinity,
        height: 50,
        child: Center(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Color(0xFF8AB4F8))),
              SizedBox(width: 10),
              Text("Updating...",
                  style: TextStyle(
                      color: Color(0xFF8AB4F8), fontWeight: FontWeight.bold)),
            ],
          ),
        ),
      );
    }

    final List<Widget> buttons = [];
    final data = widget.order.data();
    final String orderType = widget.orderType;
    final String? riderId = data['riderId'];
    final aggregatorCharge = _safeMobileAggregatorCharge(
      data,
      source: 'OrdersScreen.card.actions.${widget.order.id}',
    );
    final bool isAggregatorOrder = aggregatorCharge.isAggregator;
    final bool requiresOwnRider = aggregatorCharge.requiresOwnRider;
    final bool usesAggregatorRider = aggregatorCharge.isThirdPartyRiderFlow;

    // Get branch info (Moved here for access in buttons)

    // Use normalized order type for consistent comparison
    final bool isDelivery = AppConstants.isDeliveryOrder(orderType);
    final bool isDineIn = AppConstants.isDineInOrder(orderType);
    // Note: Pickup/Takeaway handled via !isDelivery && !isDineIn check

    final bool isAutoAssigning =
        data.containsKey('autoAssignStarted') && isDelivery && requiresOwnRider;
    final bool needsManualAssignment =
        status == AppConstants.statusNeedsAssignment;

    const EdgeInsets btnPadding =
        EdgeInsets.symmetric(horizontal: 14, vertical: 10);
    const Size btnMinSize = Size(0, 40);

    // 1. Accept Order (Moves to Preparing)
    if (status == AppConstants.statusPending) {
      buttons.add(
        ElevatedButton.icon(
          icon: const Icon(Icons.check, size: 16),
          label: const Text('Accept Order'),
          onPressed: () async {
            await widget.onStatusChange(
                widget.order.id, AppConstants.statusPreparing);

            // ✅ FIX: Explicitly start auto-assignment for delivery orders
            // This ensures the workflow is triggered immediately
            if (isDelivery && requiresOwnRider) {
              await RiderAssignmentService.autoAssignRider(
                orderId: widget.order.id,
              );
            }
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    // 2. Order-type-specific flow logic
    // ========================================

    // DELIVERY: preparing → needs_rider_assignment → rider_assigned → pickedUp → delivered
    // PICKUP (prepaid): preparing → prepared → collected
    // TAKEAWAY (pay at counter): preparing → prepared → paid
    // DINE-IN: preparing → prepared → served → paid

    final bool isPickup = AppConstants.normalizeOrderType(orderType) ==
        AppConstants.orderTypePickup;
    final bool isTakeaway = AppConstants.normalizeOrderType(orderType) ==
        AppConstants.orderTypeTakeaway;

    if (!isDelivery) {
      // ===== NON-DELIVERY ORDER FLOWS =====

      // Step A: Mark as Prepared (Preparing → Prepared)
      if (status == AppConstants.statusPreparing) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.check_circle_outlined, size: 16),
            label: const Text('Mark Prepared'),
            onPressed: () => widget.onStatusChange(
                widget.order.id, AppConstants.statusPrepared),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.teal.shade600,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      // Step B: Order-type-specific next action after Prepared
      if (status == AppConstants.statusPrepared) {
        if (isDineIn) {
          // DINE-IN: Prepared → Served
          buttons.add(
            ElevatedButton.icon(
              icon: const Icon(Icons.restaurant_menu, size: 16),
              label: const Text('Mark Served'),
              onPressed: () => widget.onStatusChange(
                  widget.order.id, AppConstants.statusServed),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade600,
                foregroundColor: Colors.white,
                padding: btnPadding,
                minimumSize: btnMinSize,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          );
        } else if (isPickup) {
          // PICKUP: Check payment method
          // - Prepaid (online payment): Prepared → Collected
          // - Cash on pickup: Prepared → Paid
          final String paymentMethod =
              (data['payment_method'] ?? data['paymentMethod'] ?? '')
                  .toString()
                  .toLowerCase();
          final bool isPrepaid = paymentMethod == 'online' ||
              paymentMethod == 'card' ||
              paymentMethod == 'prepaid' ||
              paymentMethod == 'apple_pay' ||
              paymentMethod == 'google_pay';

          if (isPrepaid) {
            // Prepaid pickup: Just mark as collected
            buttons.add(
              ElevatedButton.icon(
                icon: const Icon(Icons.shopping_bag_outlined, size: 16),
                label: const Text('Collected'),
                onPressed: () => widget.onStatusChange(
                    widget.order.id, AppConstants.statusCollected),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  foregroundColor: Colors.white,
                  padding: btnPadding,
                  minimumSize: btnMinSize,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            );
          } else {
            // Cash on pickup: Need to collect payment
            buttons.add(
              ElevatedButton.icon(
                icon: const Icon(Icons.payments, size: 16),
                label: const Text('Paid & Collected'),
                onPressed: () => widget.onStatusChange(
                    widget.order.id, AppConstants.statusPaid),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue.shade700,
                  foregroundColor: Colors.white,
                  padding: btnPadding,
                  minimumSize: btnMinSize,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            );
          }
        } else if (isTakeaway) {
          // TAKEAWAY: Prepared → Paid
          buttons.add(
            ElevatedButton.icon(
              icon: const Icon(Icons.payments, size: 16),
              label: const Text('Mark Paid'),
              onPressed: () => widget.onStatusChange(
                  widget.order.id, AppConstants.statusPaid),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue.shade700,
                foregroundColor: Colors.white,
                padding: btnPadding,
                minimumSize: btnMinSize,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          );
        }
      }

      // Step C: Dine-in Served → Paid
      if (status == AppConstants.statusServed && isDineIn) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.payments, size: 16),
            label: const Text('Mark Paid'),
            onPressed: () =>
                widget.onStatusChange(widget.order.id, AppConstants.statusPaid),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      // LEGACY SUPPORT: Handle old orders stuck on needs_rider_assignment
      // This ensures backward compatibility with orders created before this update
      if (status == AppConstants.statusNeedsAssignment) {
        buttons.add(
          ElevatedButton.icon(
            icon: Icon(isDineIn ? Icons.restaurant_menu : Icons.local_mall,
                size: 16),
            label: Text(isDineIn
                ? 'Mark Served'
                : (isPickup ? 'Collected' : 'Mark Paid')),
            onPressed: () => widget.onStatusChange(
                widget.order.id,
                isDineIn
                    ? AppConstants.statusServed
                    : (isPickup
                        ? AppConstants.statusCollected
                        : AppConstants.statusPaid)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }
    }

    // 3. Reprint Receipt (Not for Cancelled/Refunded)
    if (!const {'cancelled', 'refunded', 'voided', 'rejected'}
        .contains(status.toLowerCase())) {
      buttons.add(
        OutlinedButton.icon(
          icon: const Icon(Icons.print, size: 16),
          label: const Text('Reprint Receipt'),
          onPressed: () async {
            await PrintingService.printReceipt(context, widget.order);
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFF8AB4F8),
            side: BorderSide(color: Colors.deepPurple.shade300),
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    // 4. Order Completion and Assignment Logic (ONLY for delivery orders)
    if (isDelivery && usesAggregatorRider) {
      if (status == AppConstants.statusPreparing || needsManualAssignment) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.handshake_outlined, size: 16),
            label: Text('Handed to ${aggregatorCharge.displayName}'),
            onPressed: () => widget.onStatusChange(
                widget.order.id, AppConstants.statusPrepared),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.teal.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      if (status == AppConstants.statusPrepared ||
          status == AppConstants.statusRiderAssigned ||
          status == AppConstants.statusPickedUp) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.done_all, size: 16),
            label: const Text('Mark Delivered'),
            onPressed: () => widget.onStatusChange(
                widget.order.id, AppConstants.statusDelivered),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }
    } else if (isDelivery) {
      final bool canAssign =
          (status == AppConstants.statusPreparing || needsManualAssignment);

      // Only show assignment buttons if no rider is currently assigned
      if (canAssign &&
          !isAutoAssigning &&
          (riderId == null || riderId.isEmpty) &&
          requiresOwnRider) {
        buttons.add(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 1. Auto Assign Button (New)
              if (requiresOwnRider) ...[
                ElevatedButton.icon(
                  icon: const Icon(Icons.autorenew, size: 16),
                  label: const Text('Auto Assign'),
                  onPressed: () async {
                    // Trigger auto-assignment
                    final success =
                        await RiderAssignmentService.autoAssignRider(
                      orderId: widget.order.id,
                    );

                    if (context.mounted) {
                      if (success) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                                'Auto-assignment started! Finding nearest rider...'),
                            backgroundColor: Colors.blue,
                          ),
                        );
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                                'Could not start auto-assignment. Check conditions.'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.purple.shade600,
                    foregroundColor: Colors.white,
                    padding: btnPadding,
                    minimumSize: btnMinSize,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(width: 8),
              ],

              // 2. Manual Assignment Button
              ElevatedButton.icon(
                icon: const Icon(Icons.person_add, size: 16),
                label: Text(needsManualAssignment
                    ? 'Assign Own Rider'
                    : (isAggregatorOrder
                        ? 'Assign Own Rider'
                        : 'Manual Assign')),
                onPressed: () => _assignRiderManually(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: needsManualAssignment
                      ? Colors.orange
                      : Colors.grey.shade700,
                  foregroundColor: Colors.white,
                  padding: btnPadding,
                  minimumSize: btnMinSize,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
        );
      }

      if (status == AppConstants.statusPickedUp ||
          status == AppConstants.statusRiderAssigned ||
          status == AppConstants.statusPrepared ||
          status == AppConstants.statusPreparing ||
          status == AppConstants.statusNeedsAssignment) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.task_alt, size: 16),
            label: const Text('Mark as Delivered'),
            onPressed: () => widget.onStatusChange(
                widget.order.id, AppConstants.statusDelivered),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      if (isAutoAssigning) {
        // Expand the tracker to full width container instead of inline row
        return SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AutoAssignmentTracker(
                orderId: widget.order.id,
                compact: true, // Use compact mode in list view
                onManualAssign: () => _assignRiderManually(context),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8.0,
                runSpacing: 8.0,
                alignment: WrapAlignment.end,
                children: buttons,
              ),
            ],
          ),
        );
      }
    }

    // 5. Return Logic (For Pickup/Dine-in ONLY) - Post-Completion
    if (!isDelivery && status == AppConstants.statusDelivered) {
      buttons.add(
        ElevatedButton.icon(
          icon: const Icon(Icons.assignment_return, size: 16),
          label: const Text('Return / Exchange'),
          onPressed: () async {
            final result = await showDialog<Map<String, dynamic>>(
              context: context,
              builder: (context) => const _ReturnOptionsDialog(),
            );

            if (result != null) {
              final type = result['type'];
              final reason = result['reason'];

              if (type == 'exchange') {
                await OrderService().processExchange(
                  widget.order.id,
                  reason?.toString() ?? '',
                  'Admin',
                );
              } else {
                // Refund
                widget.onStatusChange(
                    widget.order.id, AppConstants.statusRefunded,
                    reason: reason);
              }
            }
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.pink,
            foregroundColor: Colors.white,
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    // 5. Cancel Order Logic (hide for terminal statuses)
    if (!LiveOrderReadModel.isTerminalStatus(status)) {
      buttons.add(
        ElevatedButton.icon(
          icon: const Icon(Icons.cancel, size: 16),
          label: const Text('Cancel Order'),
          onPressed: () => _handleCancelPress(context),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    return SizedBox(
      width: double.infinity,
      child: Wrap(
        spacing: 8.0,
        runSpacing: 8.0,
        alignment: WrapAlignment.end,
        children: buttons,
      ),
    );
  }

  // ✅ IMPROVED: Use shared StatusUtils (removed duplicate code)
  String _getStatusDisplayText(String status, {String? orderType}) =>
      StatusUtils.getDisplayText(status, orderType: orderType);

  double _getStatusFontSize(String status, {String? orderType}) =>
      StatusUtils.getFontSize(status, orderType: orderType);

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, color: const Color(0xFF8AB4F8), size: 18),
        const SizedBox(width: 8),
        Text(title,
            style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: Color(0xFF8AB4F8))),
      ],
    );
  }

  Widget _buildDetailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: Colors.deepPurple.shade400),
          const SizedBox(width: 10),
          Expanded(
              flex: 2,
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w500))),
          Expanded(
              flex: 3,
              child: Text(value,
                  style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).textTheme.bodyLarge?.color))),
        ],
      ),
    );
  }

  Widget _buildItemRow(Map<String, dynamic> item) {
    final String name =
        SafeFirestoreValue.text(item['name'], fallback: 'Unnamed Item');
    final int qty = SafeFirestoreValue.number(item['quantity'], fallback: 1)
        .round()
        .clamp(1, 999)
        .toInt();
    final double price = SafeFirestoreValue.number(item['price']);
    final discountedRaw = item['discountedPrice'];
    final double? discountedPrice =
        discountedRaw == null ? null : SafeFirestoreValue.number(discountedRaw);
    final double finalPrice = item['finalPrice'] == null
        ? (discountedPrice ?? price)
        : SafeFirestoreValue.number(item['finalPrice']);

    final bool isCombo = item['isCombo'] == true;
    final bool hasDiscount = discountedPrice != null && discountedPrice < price;

    // Sub-items for combos
    final List<Map<String, dynamic>> subItems = [];
    if (isCombo && item['comboSubItems'] is List) {
      for (final sub in (item['comboSubItems'] as List)) {
        if (sub is Map<String, dynamic>) subItems.add(sub);
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Name + badges
              Expanded(
                flex: 5,
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    // Combo badge
                    if (isCombo)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                              color: Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withOpacity(0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.restaurant_menu,
                                size: 10,
                                color: Theme.of(context).colorScheme.primary),
                            const SizedBox(width: 3),
                            Text('COMBO',
                                style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color:
                                        Theme.of(context).colorScheme.primary)),
                          ],
                        ),
                      ),
                    // Promo / sale badge
                    if (hasDiscount)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.green.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                          border:
                              Border.all(color: Colors.green.withOpacity(0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.local_offer,
                                size: 10, color: Colors.green),
                            const SizedBox(width: 3),
                            const Text('PROMO',
                                style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.green)),
                          ],
                        ),
                      ),
                    Text.rich(
                      TextSpan(
                        text: name,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w500),
                        children: [
                          TextSpan(
                            text: ' (x$qty)',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.normal,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.color),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // Price column
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (hasDiscount)
                      Text(
                        CurrencyFormatter.format((price * qty)),
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).textTheme.bodySmall?.color,
                          decoration: TextDecoration.lineThrough,
                        ),
                      ),
                    Text(
                      CurrencyFormatter.format((finalPrice * qty)),
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: hasDiscount
                            ? Colors.green.shade700
                            : Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          // Combo sub-items
          if (subItems.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: subItems.map((sub) {
                  final subName = sub['name']?.toString() ?? 'Item';
                  final subQty = (sub['quantity'] as num? ?? 1).toInt();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        const Icon(Icons.subdirectory_arrow_right,
                            size: 14, color: Color(0xFF8AB4F8)),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            subQty > 1 ? '$subName (x$subQty)' : subName,
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.color),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryRow(String label, double amount, {bool isTotal = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: isTotal ? 15 : 13,
                  fontWeight: isTotal ? FontWeight.bold : FontWeight.normal,
                  color: isTotal
                      ? Theme.of(context).textTheme.bodyLarge?.color
                      : Theme.of(context).textTheme.bodySmall?.color)),
          Text(CurrencyFormatter.format(amount),
              style: TextStyle(
                  fontSize: isTotal ? 15 : 13,
                  fontWeight: isTotal ? FontWeight.bold : FontWeight.normal,
                  color: isTotal
                      ? Theme.of(context).textTheme.bodyLarge?.color
                      : Theme.of(context).textTheme.bodySmall?.color)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = LiveOrderReadModel.mapFrom(widget.order.data());
    final orderModel = LiveOrderReadModel(id: widget.order.id, data: data);
    final items = LiveOrderReadModel.mapListFrom(data['items']);
    final status = orderModel.status;
    final String orderTypeLower = widget.orderType.toLowerCase();

    final DateTime? rawTimestamp = orderModel.timestamp;
    final DateTime? timestamp =
        rawTimestamp != null ? TimeUtils.getRestaurantTime(rawTimestamp) : null;

    final orderNumber =
        OrderNumberHelper.getDisplayNumber(data, orderId: widget.order.id);
    final double subtotal = SafeFirestoreValue.number(data['subtotal']);
    final double deliveryFee = SafeFirestoreValue.number(
      data['riderPaymentAmount'] ??
          data['deliveryFee'] ??
          data['deliveryCharge'],
    );
    final double totalAmount = orderModel.totalAmount;
    final aggregatorCharge = _safeMobileAggregatorCharge(
      data,
      source: 'OrdersScreen.card.${widget.order.id}',
    );

    final bool isAutoAssigning = data.containsKey('autoAssignStarted') &&
        orderTypeLower == 'delivery' &&
        aggregatorCharge.requiresOwnRider;
    final bool isDineIn = AppConstants.isDineInOrder(orderTypeLower);
    final bool isTakeaway = AppConstants.isTakeawayOrder(orderTypeLower);
    final bool needsManualAssignment =
        status == AppConstants.statusNeedsAssignment;

    final refundRequest = LiveOrderReadModel.mapFrom(data['refundRequest']);
    final bool hasPendingRefund = refundRequest.isNotEmpty &&
        SafeFirestoreValue.text(refundRequest['status']).toLowerCase() ==
            'pending';

    // Get branch info for badge
    // Get branch info for badge
    final branchId =
        (data['branchIds'] is List && (data['branchIds'] as List).isNotEmpty)
            ? data['branchIds'][0].toString()
            : null;
    final userScope = context.read<UserScopeService>();
    // Only show branch badge if user has access to multiple branches
    final showBranchBadge = branchId != null && userScope.branchIds.length > 1;

    // --- PAYMENT METHOD DETECTION ---
    final String paymentMethod =
        (data['payment_method'] ?? data['paymentMethod'] ?? '')
            .toString()
            .toLowerCase();
    final bool isCashPayment = paymentMethod == 'cash' ||
        paymentMethod == 'cod' ||
        paymentMethod == 'cash_on_delivery' ||
        paymentMethod.isEmpty; // Treat empty as cash for safety
    final bool isPrepaid = paymentMethod == 'online' ||
        paymentMethod == 'card' ||
        paymentMethod == 'prepaid' ||
        paymentMethod == 'apple_pay' ||
        paymentMethod == 'google_pay';

    // --- BANNER LOGIC ---
    Color? bannerColor;
    String? bannerText;
    IconData? bannerIcon;
    bool showBanner = false;

    final bool hasPricingReview = data['pricingIntegrityFailed'] == true ||
        data['requiresReview'] == true ||
        data['fraudFlag'] == true;

    // Priority 0: Pricing Review Required (highest priority)
    if (hasPricingReview) {
      bannerColor = Colors.deepOrange;
      bannerText = '⚠️ PRICING REVIEW REQUIRED';
      bannerIcon = Icons.price_check_rounded;
      showBanner = true;
    }
    // Priority 1: Pending refund
    else if (hasPendingRefund) {
      bannerColor = Colors.red;
      bannerText = 'RETURN REQUEST';
      bannerIcon = Icons.report_problem_outlined;
      showBanner = true;
    }
    // Priority 2: Refunded order
    else if (status == AppConstants.statusRefunded || status == 'refunded') {
      bannerColor = Colors.pink;
      bannerText = 'RETURNED ORDER';
      bannerIcon = Icons.assignment_return_outlined;
      showBanner = true;
    }
    // Priority 3: Exchange order
    else if (data['isExchange'] == true) {
      bannerColor = Colors.teal;
      bannerText = 'EXCHANGE ORDER';
      bannerIcon = Icons.swap_horiz_outlined;
      showBanner = true;
    }
    // Priority 4: Ongoing Dine-in/Takeaway (New Requirement)
    else if ((isDineIn || isTakeaway) &&
        !LiveOrderReadModel.isTerminalStatus(status)) {
      bannerColor = Colors.blue.shade700;
      bannerText = 'ON-GOING';
      bannerIcon = Icons.hourglass_top_rounded;
      showBanner = true;
    }
    // Priority 4: Cash payment (only for active orders that need payment collection)
    else if (isCashPayment &&
        !LiveOrderReadModel.isTerminalStatus(status) &&
        status != AppConstants.statusCancelled) {
      bannerColor = Colors.orange.shade700;
      bannerText = '💵 CASH PAYMENT';
      bannerIcon = Icons.attach_money;
      showBanner = true;
    }
    // Priority 5: Auto-assigning rider (delivery orders searching for riders)
    else if (isAutoAssigning) {
      bannerColor = Colors.blue.shade600;
      bannerText = '🔍 FINDING RIDER...';
      bannerIcon = Icons.delivery_dining;
      showBanner = true;
    }
    // Priority 6: Needs manual assignment (auto-assignment failed)
    else if (needsManualAssignment) {
      bannerColor = Colors.deepOrange.shade600;
      bannerText = '⚠️ NEEDS RIDER ASSIGNMENT';
      bannerIcon = Icons.person_pin_circle_outlined;
      showBanner = true;
    }

    // ✅ On larger screens (tablet/desktop), show popup dialog instead of ExpansionTile
    final bool isLargeScreen = ResponsiveHelper.isTablet(context) ||
        ResponsiveHelper.isDesktop(context);

    Widget orderCard = Container(
      clipBehavior:
          Clip.antiAlias, // Ensure banner doesn't overflow rounded corners
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
          if (widget.isHighlighted)
            BoxShadow(
              color: Colors.blue.withOpacity(0.3),
              blurRadius: 15,
              spreadRadius: 2,
              offset: const Offset(0, 0),
            ),
          if (showBanner) // ✅ Dynamic highlight
            BoxShadow(
              color: bannerColor!.withOpacity(0.2),
              blurRadius: 15,
              spreadRadius: 1,
              offset: const Offset(0, 0),
            ),
        ],
        border: showBanner
            ? Border.all(color: bannerColor!, width: 2) // ✅ Dynamic border
            : widget.isHighlighted
                ? Border.all(color: Colors.blue, width: 2)
                : null,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showBanner) // ✅ DYNAMIC BANNER
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 6),
              color: bannerColor,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(bannerIcon, color: Colors.white, size: 16),
                  const SizedBox(width: 8),
                  Text(
                    bannerText!,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              title: Row(
                children: [
                  if (widget.isHighlighted)
                    Container(
                      margin: const EdgeInsets.only(right: 8),
                      padding: const EdgeInsets.all(4),
                      decoration: const BoxDecoration(
                          color: Colors.blue, shape: BoxShape.circle),
                      child: const Icon(Icons.arrow_forward,
                          color: Colors.white, size: 12),
                    ),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: _getStatusColor(status).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Stack(
                      children: [
                        Icon(Icons.receipt_long_outlined,
                            color: _getStatusColor(status), size: 20),
                        if (isAutoAssigning)
                          Positioned(
                            right: -2,
                            top: -2,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                  color: Colors.blue,
                                  borderRadius: BorderRadius.circular(6)),
                              child: const Icon(Icons.autorenew,
                                  color: Colors.white, size: 8),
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
                        Text('Order #$orderNumber',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: widget.isHighlighted
                                    ? Colors.blue.shade800
                                    : Theme.of(context)
                                        .textTheme
                                        .bodyLarge
                                        ?.color)),
                        const SizedBox(height: 4),
                        Text(
                            timestamp != null
                                ? DateFormat('MMM dd, yyyy hh:mm a')
                                    .format(timestamp)
                                : 'No date',
                            style: TextStyle(
                                color: widget.isHighlighted
                                    ? Colors.blue.shade600
                                    : Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.color,
                                fontSize: 12)),
                        if (showBranchBadge) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              // Branch badge
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.grey.withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                      color: Colors.grey.withOpacity(0.3)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.store,
                                        size: 10, color: Colors.grey[700]),
                                    const SizedBox(width: 4),
                                    Builder(builder: (context) {
                                      final branchFilter =
                                          context.watch<BranchFilterService>();
                                      return Text(
                                        branchFilter.getBranchName(branchId),
                                        style: TextStyle(
                                          color: Colors.grey[800],
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      );
                                    }),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              // Payment method badge
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: isCashPayment
                                      ? Colors.orange.withOpacity(0.15)
                                      : Colors.green.withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                    color: isCashPayment
                                        ? Colors.orange.withOpacity(0.5)
                                        : Colors.green.withOpacity(0.5),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isCashPayment
                                          ? Icons.attach_money
                                          : Icons.credit_card,
                                      size: 10,
                                      color: isCashPayment
                                          ? Colors.orange[800]
                                          : Colors.green[800],
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      AppConstants.getPaymentDisplayText(
                                          paymentMethod),
                                      style: TextStyle(
                                        color: isCashPayment
                                            ? Colors.orange[900]
                                            : Colors.green[900],
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                        // Show payment badge even without branch badge
                        if (!showBranchBadge) ...[
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isCashPayment
                                  ? Colors.orange.withOpacity(0.15)
                                  : Colors.green.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: isCashPayment
                                    ? Colors.orange.withOpacity(0.5)
                                    : Colors.green.withOpacity(0.5),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isCashPayment
                                      ? Icons.attach_money
                                      : Icons.credit_card,
                                  size: 10,
                                  color: isCashPayment
                                      ? Colors.orange[800]
                                      : Colors.green[800],
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  AppConstants.getPaymentDisplayText(
                                      paymentMethod),
                                  style: TextStyle(
                                    color: isCashPayment
                                        ? Colors.orange[900]
                                        : Colors.green[900],
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (isAutoAssigning) ...[
                          const SizedBox(height: 4),
                          const Text('Auto-assigning rider...',
                              style: TextStyle(
                                  color: Colors.blue,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500)),
                        ],
                        // Only show "needs manual assignment" badge for delivery orders
                        if (needsManualAssignment &&
                            orderTypeLower == 'delivery' &&
                            aggregatorCharge.requiresOwnRider) ...[
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.orange.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                  color: Colors.orange.withOpacity(0.3)),
                            ),
                            child: const Text('Needs manual assignment',
                                style: TextStyle(
                                    color: Colors.orange,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w500)),
                          ),
                        ],
                        if (hasPendingRefund) ...[
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.red.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                  color: Colors.red.withOpacity(0.3)),
                            ),
                            child: const Text(
                              'REFUND REQUESTED',
                              style: TextStyle(
                                color: Colors.red,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              trailing: ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.3),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: _getStatusColor(status).withOpacity(0.1),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: _getStatusColor(status).withOpacity(0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _getStatusColorForOrderType(
                                  status, orderTypeLower))),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                            _getStatusDisplayText(status,
                                orderType: orderTypeLower),
                            style: TextStyle(
                                color: _getStatusColorForOrderType(
                                    status, orderTypeLower),
                                fontWeight: FontWeight.bold,
                                fontSize: _getStatusFontSize(status,
                                    orderType: orderTypeLower),
                                overflow: TextOverflow.ellipsis),
                            maxLines: 1),
                      ),
                    ],
                  ),
                ),
              ),
              children: [
                _buildRefundManagementSection(data),
                _buildSectionHeader('Customer Details', Icons.person_outline),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                  child: Column(
                    children: [
                      if (widget.orderType == 'delivery') ...[
                        _buildDetailRow(Icons.person, 'Customer:',
                            data['customerName'] ?? 'N/A'),
                        _buildDetailRow(Icons.phone, 'Phone:',
                            data['customerPhone'] ?? 'N/A'),
                        _buildDetailRow(
                            Icons.location_on,
                            'Address:',
                            OrderAddressFormatter.fromOrder(data,
                                emptyFallback: 'N/A')),
                        if (aggregatorCharge.isAggregator ||
                            (OrderSourceUtils.sourceFromOrder(data)
                                    .isNotEmpty &&
                                OrderSourceUtils.sourceFromOrder(data) !=
                                    AppConstants.orderSourcePos))
                          _buildDetailRow(
                            Icons.info_outline,
                            'Source:',
                            aggregatorCharge.isAggregator
                                ? aggregatorCharge.displayName
                                : OrderSourceUtils.labelForOrder(data),
                          ),
                        if (aggregatorCharge.isAggregator) ...[
                          _buildDetailRow(
                            Icons.receipt_long_outlined,
                            'Aggregator Fee:',
                            CurrencyFormatter.format(
                                aggregatorCharge.totalAggregatorDeduction),
                          ),
                          _buildDetailRow(
                            Icons.delivery_dining,
                            'Rider Mode:',
                            aggregatorCharge.usesAggregatorRider
                                ? 'Aggregator rider'
                                : 'Own rider',
                          ),
                        ],
                        if (data['riderId']?.isNotEmpty == true)
                          _buildDetailRow(
                              Icons.delivery_dining, 'Rider:', data['riderId']),
                      ],
                      if (widget.orderType == 'pickup') ...[
                        _buildDetailRow(Icons.store, 'Pickup Branch',
                            data['branchIds']?.join(', ') ?? 'N/A'),
                      ],
                      if (widget.orderType == 'takeaway') ...[
                        _buildDetailRow(
                            Icons.directions_car,
                            'Car Plate:',
                            (data['carPlateNumber']?.toString().isNotEmpty ??
                                    false)
                                ? data['carPlateNumber']
                                : 'N/A'),
                        if ((data['specialInstructions']
                                ?.toString()
                                .isNotEmpty ??
                            false))
                          _buildDetailRow(Icons.note, 'Instructions:',
                              data['specialInstructions']),
                      ] else if (widget.orderType == 'dine_in') ...[
                        _buildDetailRow(
                            Icons.table_restaurant,
                            'Table(s):',
                            data['tableNumber'] != null
                                ? (data['tableNumber'] as String)
                                : 'N/A'),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                _buildSectionHeader('Ordered Items', Icons.list_alt),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                  child: Column(
                      children:
                          items.map((item) => _buildItemRow(item)).toList()),
                ),
                const SizedBox(height: 20),
                _buildSectionHeader('Order Summary', Icons.summarize),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                  child: Column(
                    children: [
                      _buildSummaryRow('Subtotal', subtotal),
                      if (deliveryFee > 0)
                        _buildSummaryRow('Delivery Fee', deliveryFee),
                      const Divider(height: 20),
                      _buildSummaryRow('Total Amount', totalAmount,
                          isTotal: true),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                _buildSectionHeader('Actions', Icons.touch_app),
                const SizedBox(height: 16),
                _buildActionButtons(context, status),
              ],
            ),
          ),
        ],
      ),
    );

    // ✅ On large screens, wrap with GestureDetector to show popup dialog on tap
    if (isLargeScreen) {
      return GestureDetector(
        onTap: () {
          showDialog(
            context: context,
            builder: (context) => _OrderPopupDialog(order: widget.order),
          );
        },
        child: AbsorbPointer(
          absorbing:
              true, // Prevent ExpansionTile from expanding on large screens
          child: orderCard,
        ),
      );
    }

    return orderCard;
  }
}

class _OrderPopupDialog extends StatefulWidget {
  final DocumentSnapshot order;

  const _OrderPopupDialog({required this.order});

  @override
  State<_OrderPopupDialog> createState() => _OrderPopupDialogState();
}

class _OrderPopupDialogState extends State<_OrderPopupDialog> {
  bool _isLoading = false;

  Future<void> _handleRefundAction(bool approved, String? proofImageUrl) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final userScope = context.read<UserScopeService>();
      final latest = await widget.order.reference.get();
      if (!latest.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
      LiveOrderReadModel.ensureCanHandleRefund(
        latestOrder,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
      );
      final status = approved ? 'accepted' : 'rejected';
      await OrderMutationService().handleRefund(
        orderId: widget.order.id,
        approved: approved,
      );

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Refund request $status'),
            backgroundColor: approved ? Colors.green : Colors.grey,
          ),
        );
      }
    } catch (e, stack) {
      AppLogger.error('Orders popup refund failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(LiveOrderReadModel.friendlyError(e)),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Widget _buildRefundManagementSection(Map<String, dynamic> data) {
    final refund = LiveOrderReadModel.mapFrom(data['refundRequest']);
    if (refund.isEmpty ||
        SafeFirestoreValue.text(refund['status']).toLowerCase() != 'pending') {
      return const SizedBox.shrink();
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.money_off, color: Colors.red.shade700),
              const SizedBox(width: 8),
              Text(
                'Refund Request',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.red.shade900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Reason:',
            style: TextStyle(
                fontWeight: FontWeight.bold, color: Colors.red.shade900),
          ),
          Text(
            refund['reason'] ?? 'No reason provided',
            style: TextStyle(color: Colors.red.shade900),
          ),
          const SizedBox(height: 12),
          if (refund['imageUrl'] != null &&
              refund['imageUrl'].toString().isNotEmpty) ...[
            Text(
              'Proof Image:',
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: Colors.red.shade900),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                refund['imageUrl'],
                height: 200,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) => Container(
                    height: 100,
                    color: Colors.grey.shade300,
                    child: const Icon(Icons.broken_image)),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () =>
                      _handleRefundAction(false, refund['imageUrl']),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.grey.shade700,
                    side: BorderSide(color: Colors.grey.shade400),
                  ),
                  child: const Text('Reject Refund'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: () =>
                      _handleRefundAction(true, refund['imageUrl']),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                  child: const Text('Approve Refund'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ✅ UPDATED: Now uses centralized OrderService for Atomic Updates
  Future<void> updateOrderStatus(String orderId, String newStatus,
      {String? cancellationReason}) async {
    setState(() {
      _isLoading = true;
    });

    try {
      final userScope = context.read<UserScopeService>();
      final latest = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (!latest.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
      LiveOrderReadModel.ensureCanUpdateStatus(
        latestOrder,
        newStatus,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
      );

      if (!mounted) return;
      // ✅ FIX: Use the OrderService which handles Batches correctly
      // This ensures Driver and Order are updated at the exact same time.
      await OrderService().updateOrderStatus(
        context,
        orderId,
        newStatus,
        reason: cancellationReason,
        currentUserEmail: userScope.userIdentifier, // ✅ Support phone users
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Order status updated to "$newStatus"!'),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.of(context).pop();
      }
    } catch (e, stack) {
      AppLogger.error('Orders popup status update failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // ✅ UPDATED: Now uses robust RiderAssignmentService
  Future<void> _assignRider(String orderId) async {
    // Capture references BEFORE async operations
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final userScope = context.read<UserScopeService>();

    try {
      final latest = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (!latest.exists) {
        throw const LiveOrderSafetyException(
          'This order is no longer available. Refresh the order list.',
        );
      }
      final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
      final charge = _safeMobileAggregatorCharge(
        latestOrder.data,
        source: 'OrdersScreen.popup.assign.precheck.$orderId',
      );
      LiveOrderReadModel.ensureCanAssignRider(
        latestOrder,
        userScope.branchIds,
        hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
        isThirdPartyRiderFlow: charge.isThirdPartyRiderFlow,
      );
    } catch (e, stack) {
      AppLogger.error('Orders popup rider pre-check failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(LiveOrderReadModel.friendlyError(e)),
        );
      }
      return;
    }
    if (!mounted) return;

    // ✅ Bug #3 fix: Use the order's own branchId, not user's first branch.
    // This ensures the dialog prioritises riders assigned to the correct branch.
    final data = LiveOrderReadModel.mapFrom(widget.order.data());
    final String orderBranchId;
    if (data['branchIds'] is List && (data['branchIds'] as List).isNotEmpty) {
      orderBranchId = data['branchIds'][0].toString();
    } else {
      orderBranchId =
          userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '';
    }

    // ✅ Bug #1 (mobile): dialog returns (riderId, forceAssign) record
    final result = await showDialog<(String, bool)>(
      context: context,
      builder: (dialogContext) =>
          _RiderSelectionDialog(currentBranchId: orderBranchId),
    );

    if (result != null && result.$1.isNotEmpty) {
      final riderId = result.$1;
      final forceAssign = result.$2;
      // ✅ Bug #4 fix: guard against disposed widget after async gap
      if (!mounted) return;
      setState(() => _isLoading = true);

      try {
        final latest = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .get();
        if (!latest.exists) {
          throw const LiveOrderSafetyException(
            'This order is no longer available. Refresh the order list.',
          );
        }
        final latestOrder = LiveOrderReadModel.fromSnapshot(latest);
        final charge = _safeMobileAggregatorCharge(
          latestOrder.data,
          source: 'OrdersScreen.popup.assign.latest.$orderId',
        );
        LiveOrderReadModel.ensureCanAssignRider(
          latestOrder,
          userScope.branchIds,
          hasAllBranchAccess: userScope.isSuperAdmin || userScope.isDevAdmin,
          isThirdPartyRiderFlow: charge.isThirdPartyRiderFlow,
        );
        final assignResult = await RiderAssignmentService.manualAssignRider(
          orderId: orderId,
          riderId: riderId,
          forceAssign: forceAssign,
        );

        if (mounted) {
          scaffoldMessenger.showSnackBar(
            SnackBar(
              content: Text(assignResult.message),
              backgroundColor: assignResult.backgroundColor,
            ),
          );
          if (assignResult.isSuccess) {
            navigator.pop();
          }
        }
      } catch (e, stack) {
        AppLogger.error('Orders popup rider assignment failed', error: e, stackTrace: stack, context: {'orderId': widget.order.id});
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(LiveOrderReadModel.friendlyError(e)),
          );
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  Widget _buildActionButtons(String status, String orderType, String orderId) {
    if (_isLoading) {
      return const Padding(
        padding: EdgeInsets.all(16.0),
        child: Center(
          child: CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation(Color(0xFF8AB4F8)),
          ),
        ),
      );
    }

    final List<Widget> buttons = [];
    final data = LiveOrderReadModel.mapFrom(widget.order.data());
    final String riderId = data['riderId']?.toString() ?? '';
    final aggregatorCharge = _safeMobileAggregatorCharge(
      data,
      source: 'OrdersScreen.popup.actions.$orderId',
    );
    final bool isAggregatorOrder = aggregatorCharge.isAggregator;
    final bool requiresOwnRider = aggregatorCharge.requiresOwnRider;
    final bool usesAggregatorRider = aggregatorCharge.isThirdPartyRiderFlow;

    // Use normalized order type for consistent comparison
    final bool isDelivery = AppConstants.isDeliveryOrder(orderType);
    final bool isDineIn = AppConstants.isDineInOrder(orderType);

    final bool isAutoAssigning =
        data.containsKey('autoAssignStarted') && isDelivery && requiresOwnRider;
    final bool needsManualAssignment =
        status == AppConstants.statusNeedsAssignment;

    const EdgeInsets btnPadding =
        EdgeInsets.symmetric(horizontal: 14, vertical: 10);
    const Size btnMinSize = Size(0, 40);

    final statusLower = status.toLowerCase();

    // ✅ Updated to check for refunded
    if (statusLower != 'pending' &&
        statusLower != 'cancelled' &&
        statusLower != 'refunded') {
      buttons.add(
        OutlinedButton.icon(
          icon: const Icon(Icons.print, size: 16),
          label: const Text('Reprint Receipt'),
          onPressed: () {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Printer service not connected.')),
            );
          },
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFF8AB4F8),
            side: BorderSide(color: Colors.deepPurple.shade300),
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    if (status == AppConstants.statusPending) {
      buttons.add(
        ElevatedButton.icon(
          icon: const Icon(Icons.check, size: 16),
          label: const Text('Accept Order'),
          onPressed: () async {
            // ✅ Bug #13 fix: trigger auto-assignment after accepting delivery orders
            await updateOrderStatus(orderId, AppConstants.statusPreparing);
            if (isDelivery && requiresOwnRider && mounted) {
              await RiderAssignmentService.autoAssignRider(orderId: orderId);
            }
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    // Show completion buttons for non-delivery orders when preparing OR needs_rider_assignment
    if (!isDelivery &&
        (status == AppConstants.statusPreparing || needsManualAssignment)) {
      buttons.add(
        ElevatedButton.icon(
          icon: Icon(isDineIn ? Icons.restaurant_menu : Icons.local_mall,
              size: 16),
          label: Text(AppConstants.getCompletionButtonText(orderType)),
          onPressed: () =>
              updateOrderStatus(orderId, AppConstants.statusDelivered),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green.shade700,
            foregroundColor: Colors.white,
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    // Rider assignment logic (ONLY for delivery orders)
    if (isDelivery &&
        usesAggregatorRider &&
        !ResponsiveHelper.isMobile(context)) {
      if (status == AppConstants.statusPreparing || needsManualAssignment) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.handshake_outlined, size: 16),
            label: Text('Handed to ${aggregatorCharge.displayName}'),
            onPressed: () =>
                updateOrderStatus(orderId, AppConstants.statusPrepared),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.teal.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      if (status == AppConstants.statusPrepared ||
          status == AppConstants.statusRiderAssigned ||
          status == AppConstants.statusPickedUp) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.done_all, size: 16),
            label: const Text('Mark Delivered'),
            onPressed: () =>
                updateOrderStatus(orderId, AppConstants.statusDelivered),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }
    } else if (isDelivery && !ResponsiveHelper.isMobile(context)) {
      if ((status == AppConstants.statusPreparing || needsManualAssignment) &&
          !isAutoAssigning &&
          requiresOwnRider) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.delivery_dining, size: 16),
            label: Text(isAggregatorOrder
                ? 'Assign Own Rider'
                : (needsManualAssignment ? 'Assign Manually' : 'Assign Rider')),
            onPressed: () => _assignRider(orderId),
            style: ElevatedButton.styleFrom(
              backgroundColor:
                  needsManualAssignment ? Colors.orange : Colors.blue,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      // ✅ NEW: Admin Override - Allow marking as Picked Up if Rider fails to do so
      if (status == AppConstants.statusRiderAssigned) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.local_shipping, size: 16),
            label: const Text('Mark as Picked Up'),
            onPressed: () =>
                updateOrderStatus(orderId, AppConstants.statusPickedUp),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.indigo,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      if (status == AppConstants.statusPickedUp ||
          status == AppConstants.statusRiderAssigned ||
          status == AppConstants.statusPrepared ||
          status == AppConstants.statusPreparing ||
          status == AppConstants.statusNeedsAssignment) {
        buttons.add(
          ElevatedButton.icon(
            icon: const Icon(Icons.task_alt, size: 16),
            label: const Text('Mark as Delivered'),
            onPressed: () =>
                updateOrderStatus(orderId, AppConstants.statusDelivered),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green.shade700,
              foregroundColor: Colors.white,
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }

      if (isAutoAssigning) {
        // Show indicator with Stop button
        buttons.add(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.blue.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.blue.withOpacity(0.3)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation(Colors.blue),
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  'Auto-assigning...',
                  style: TextStyle(
                    color: Colors.blue,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () async {
                    await RiderAssignmentService.cancelAutoAssignment(orderId);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Auto-assignment stopped')),
                      );
                    }
                  },
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'Stop',
                      style: TextStyle(
                        color: Colors.red,
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }

      // Show "Restart Auto-Assignment" for orders that need assignment but aren't auto-assigning
      if (needsManualAssignment &&
          requiresOwnRider &&
          !isAutoAssigning &&
          riderId.isEmpty) {
        buttons.add(
          OutlinedButton.icon(
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('Restart Auto-Assignment'),
            onPressed: () async {
              final success = await RiderAssignmentService.autoAssignRider(
                  orderId: orderId);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(success
                        ? 'Auto-assignment restarted'
                        : 'Failed to restart auto-assignment'),
                    backgroundColor: success ? Colors.green : Colors.red,
                  ),
                );
              }
            },
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.blue,
              side: const BorderSide(color: Colors.blue),
              padding: btnPadding,
              minimumSize: btnMinSize,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        );
      }
    }

    if (!LiveOrderReadModel.isTerminalStatus(status)) {
      buttons.add(
        ElevatedButton.icon(
          icon: const Icon(Icons.cancel, size: 16),
          label: const Text('Cancel Order'),
          onPressed: () async {
            final reason = await showDialog<String>(
              context: context,
              builder: (context) => const CancellationReasonDialog(),
            );
            if (reason != null && reason.trim().isNotEmpty) {
              updateOrderStatus(orderId, AppConstants.statusCancelled,
                  cancellationReason: reason);
            }
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
            padding: btnPadding,
            minimumSize: btnMinSize,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    return SizedBox(
      width: double.infinity,
      child: Wrap(
        spacing: 8.0,
        runSpacing: 8.0,
        alignment: WrapAlignment.end,
        children: buttons,
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, color: const Color(0xFF8AB4F8), size: 20),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 16,
            color: Color(0xFF8AB4F8),
          ),
        ),
      ],
    );
  }

  Widget _buildDetailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.deepPurple.shade400),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: Text(label,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
          ),
          Expanded(
            flex: 3,
            child: Text(value,
                style: const TextStyle(fontSize: 14, color: Colors.black87)),
          ),
        ],
      ),
    );
  }

  Widget _buildItemRow(Map<String, dynamic> item) {
    final String name =
        SafeFirestoreValue.text(item['name'], fallback: 'Unnamed Item');
    final int qty = SafeFirestoreValue.number(item['quantity'], fallback: 1)
        .round()
        .clamp(1, 999)
        .toInt();
    final double price = SafeFirestoreValue.number(item['price']);
    final discountedRaw = item['discountedPrice'];
    final double? discountedPrice =
        discountedRaw == null ? null : SafeFirestoreValue.number(discountedRaw);
    final double finalPrice = item['finalPrice'] == null
        ? (discountedPrice ?? price)
        : SafeFirestoreValue.number(item['finalPrice']);

    final bool isCombo = item['isCombo'] == true;
    final bool hasDiscount = discountedPrice != null && discountedPrice < price;

    final List<Map<String, dynamic>> subItems = [];
    if (isCombo && item['comboSubItems'] is List) {
      for (final sub in (item['comboSubItems'] as List)) {
        if (sub is Map<String, dynamic>) subItems.add(sub);
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 5,
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    if (isCombo)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                              color: Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withOpacity(0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.restaurant_menu,
                                size: 10,
                                color: Theme.of(context).colorScheme.primary),
                            SizedBox(width: 3),
                            Text('COMBO',
                                style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color:
                                        Theme.of(context).colorScheme.primary)),
                          ],
                        ),
                      ),
                    if (hasDiscount)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.green.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                          border:
                              Border.all(color: Colors.green.withOpacity(0.3)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.local_offer,
                                size: 10, color: Colors.green),
                            SizedBox(width: 3),
                            Text('PROMO',
                                style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.green)),
                          ],
                        ),
                      ),
                    Text.rich(
                      TextSpan(
                        text: name,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w500),
                        children: [
                          TextSpan(
                            text: ' (x$qty)',
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.normal,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.color),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (hasDiscount)
                      Text(
                        CurrencyFormatter.format((price * qty)),
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).textTheme.bodySmall?.color,
                          decoration: TextDecoration.lineThrough,
                        ),
                      ),
                    Text(
                      CurrencyFormatter.format((finalPrice * qty)),
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: hasDiscount
                            ? Colors.green.shade700
                            : Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (subItems.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: subItems.map((sub) {
                  final subName = sub['name']?.toString() ?? 'Item';
                  final subQty = (sub['quantity'] as num? ?? 1).toInt();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        const Icon(Icons.subdirectory_arrow_right,
                            size: 14, color: Color(0xFF8AB4F8)),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            subQty > 1 ? '$subName (x$subQty)' : subName,
                            style: TextStyle(
                                fontSize: 13,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.color),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryRow(String label, double amount, {bool isTotal = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: isTotal ? 16 : 14,
              fontWeight: isTotal ? FontWeight.bold : FontWeight.normal,
              color: isTotal
                  ? Theme.of(context).textTheme.bodyLarge?.color
                  : Theme.of(context).textTheme.bodySmall?.color,
            ),
          ),
          Text(
            CurrencyFormatter.format(amount),
            style: TextStyle(
              fontSize: isTotal ? 16 : 14,
              fontWeight: isTotal ? FontWeight.bold : FontWeight.normal,
              color: isTotal
                  ? Theme.of(context).textTheme.bodyLarge?.color
                  : Theme.of(context).textTheme.bodySmall?.color,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = LiveOrderReadModel.mapFrom(widget.order.data());
    final orderModel = LiveOrderReadModel(id: widget.order.id, data: data);
    final items = LiveOrderReadModel.mapListFrom(data['items']);
    final status = orderModel.status;
    final timestamp = orderModel.timestamp;
    final orderNumber =
        OrderNumberHelper.getDisplayNumber(data, orderId: widget.order.id);
    final double subtotal = SafeFirestoreValue.number(data['subtotal']);
    final double deliveryFee = SafeFirestoreValue.number(
      data['riderPaymentAmount'] ??
          data['deliveryFee'] ??
          data['deliveryCharge'],
    );
    final double totalAmount = orderModel.totalAmount;
    final String orderType =
        SafeFirestoreValue.text(data['Order_type'], fallback: 'delivery');
    final aggregatorCharge = _safeMobileAggregatorCharge(
      data,
      source: 'OrdersScreen.popup.${widget.order.id}',
    );

    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
              borderRadius: BorderRadius.circular(20)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Order #$orderNumber',
                            style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary)),
                        const SizedBox(height: 4),
                        Text(
                            timestamp != null
                                ? DateFormat('MMM dd, yyyy hh:mm a')
                                    .format(timestamp)
                                : 'No date',
                            style: TextStyle(
                                color: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.color,
                                fontSize: 14)),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: _getStatusColor(status).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: _getStatusColor(status).withOpacity(0.3)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _getStatusColor(status))),
                        const SizedBox(width: 6),
                        Text(status.toUpperCase(),
                            style: TextStyle(
                                color: _getStatusColor(status),
                                fontWeight: FontWeight.bold,
                                fontSize: 12)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              _buildRefundManagementSection(data),
              _buildSectionHeader('Customer Details', Icons.person_outline),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor)),
                child: Column(
                  children: [
                    if (orderType.toLowerCase() == 'delivery') ...[
                      _buildDetailRow(Icons.person, 'Customer:',
                          data['customerName'] ?? 'N/A'),
                      _buildDetailRow(Icons.phone, 'Phone:',
                          data['customerPhone'] ?? 'N/A'),
                      _buildDetailRow(
                          Icons.location_on,
                          'Address:',
                          OrderAddressFormatter.fromOrder(data,
                              emptyFallback: 'N/A')),
                      if (aggregatorCharge.isAggregator ||
                          (OrderSourceUtils.sourceFromOrder(data).isNotEmpty &&
                              OrderSourceUtils.sourceFromOrder(data) !=
                                  AppConstants.orderSourcePos))
                        _buildDetailRow(
                          Icons.info_outline,
                          'Source:',
                          aggregatorCharge.isAggregator
                              ? aggregatorCharge.displayName
                              : OrderSourceUtils.labelForOrder(data),
                        ),
                      if (aggregatorCharge.isAggregator) ...[
                        _buildDetailRow(
                          Icons.receipt_long_outlined,
                          'Aggregator Fee:',
                          CurrencyFormatter.format(
                              aggregatorCharge.totalAggregatorDeduction),
                        ),
                        _buildDetailRow(
                          Icons.delivery_dining,
                          'Rider Mode:',
                          aggregatorCharge.usesAggregatorRider
                              ? 'Aggregator rider'
                              : 'Own rider',
                        ),
                      ],
                      if (data['riderId']?.isNotEmpty == true)
                        _buildDetailRow(
                            Icons.delivery_dining, 'Rider:', data['riderId']),
                    ] else ...[
                      _buildDetailRow(Icons.person, 'Customer:',
                          data['customerName'] ?? 'N/A'),
                      _buildDetailRow(Icons.phone, 'Phone:',
                          data['customerPhone'] ?? 'N/A'),
                    ]
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _buildSectionHeader('Ordered Items', Icons.list_alt),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor)),
                child: Column(
                    children:
                        items.map((item) => _buildItemRow(item)).toList()),
              ),
              const SizedBox(height: 20),
              _buildSectionHeader('Order Summary', Icons.summarize),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor)),
                child: Column(
                  children: [
                    _buildSummaryRow('Subtotal', subtotal),
                    if (deliveryFee > 0)
                      _buildSummaryRow('Delivery Fee', deliveryFee),
                    if (aggregatorCharge.isAggregator &&
                        aggregatorCharge.totalAggregatorDeduction > 0)
                      _buildSummaryRow(
                        'Aggregator Deduction',
                        aggregatorCharge.totalAggregatorDeduction,
                      ),
                    if (aggregatorCharge.isAggregator &&
                        aggregatorCharge.ownRiderCost > 0)
                      _buildSummaryRow(
                        'Own Rider Cost',
                        aggregatorCharge.ownRiderCost,
                      ),
                    const Divider(height: 20),
                    _buildSummaryRow('Total Amount', totalAmount,
                        isTotal: true),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _buildSectionHeader('Actions', Icons.touch_app),
              const SizedBox(height: 16),
              _buildActionButtons(status, orderType, widget.order.id),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed:
                      _isLoading ? null : () => Navigator.of(context).pop(),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: Theme.of(context).unselectedWidgetColor,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child: const Text('Close'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ✅ IMPROVED: Use shared StatusUtils
  Color _getStatusColor(String status) => StatusUtils.getColor(status);
}

// CancellationReasonDialog is now imported from '../Widgets/CancellationDialog.dart'

// ✅ Edge #9 fix: Robust rider dialog for mobile — shows ALL riders with real
// status badges, blocks offline riders, and shows busy-rider override dialog.
// Returns a (riderId, forceAssign) record so caller knows when to force-assign.
class _RiderSelectionDialog extends StatefulWidget {
  final String? currentBranchId;
  const _RiderSelectionDialog({required this.currentBranchId});
  @override
  State<_RiderSelectionDialog> createState() => _RiderSelectionDialogState();
}

class _RiderSelectionDialogState extends State<_RiderSelectionDialog> {
  String _searchQuery = '';

  String _getRiderStatus(Map<String, dynamic> d) {
    final status = (d['status'] ?? '').toString().toLowerCase();
    final isActive = d['isActive'] != false;
    final isAvailable = d['isAvailable'] == true;
    final assignedOrder = (d['assignedOrderId'] ?? '').toString();
    if (!isActive || status == 'offline' || status.isEmpty) return 'offline';
    if (assignedOrder.isNotEmpty || !isAvailable || status == 'on_delivery')
      return 'busy';
    return 'available';
  }

  void _handleTap(
      BuildContext ctx, String riderId, String name, String riderStatus,
      {String assignedOrder = ''}) {
    if (riderStatus == 'offline') {
      ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
        content: Text('Cannot assign an offline rider.'),
        backgroundColor: Colors.red,
      ));
      return;
    }
    if (riderStatus == 'busy') {
      showDialog<bool>(
        context: ctx,
        builder: (c) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(
                child: Text('Reassign Busy Rider?',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
          ]),
          content: Text(
            '$name is on another delivery. Reassigning will override it.\nContinue?',
            style: const TextStyle(fontSize: 13, height: 1.5),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Force Assign',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ).then((confirmed) {
        if (confirmed == true && ctx.mounted)
          Navigator.pop(ctx, (riderId, true));
      });
      return;
    }
    Navigator.pop(ctx, (riderId, false));
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Single-index query to avoid composite-index requirement
    final query = FirebaseFirestore.instance
        .collection(AppConstants.collectionStaff)
        .where('staffType', isEqualTo: 'driver')
        .orderBy('name');

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titlePadding: EdgeInsets.zero,
      contentPadding: EdgeInsets.zero,
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      title: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        decoration: BoxDecoration(
            border: Border(
                bottom: BorderSide(color: Theme.of(context).dividerColor))),
        child: Column(children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                  color: primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(Icons.delivery_dining, color: primary, size: 22),
            ),
            const SizedBox(width: 12),
            const Expanded(
                child: Text('Assign Rider',
                    style:
                        TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: Icon(Icons.close,
                  size: 20, color: Theme.of(context).disabledColor),
            ),
          ]),
          const SizedBox(height: 10),
          TextField(
            onChanged: (v) =>
                setState(() => _searchQuery = v.trim().toLowerCase()),
            decoration: InputDecoration(
              hintText: 'Search by name or phone...',
              prefixIcon: Icon(Icons.search,
                  size: 18, color: Theme.of(context).hintColor),
              filled: true,
              fillColor: isDark
                  ? Colors.white.withOpacity(0.05)
                  : const Color(0xFFF1F5F9),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none),
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
              isDense: true,
            ),
          ),
        ]),
      ),
      content: SizedBox(
        width: double.maxFinite,
        height: 360,
        child: StreamBuilder<QuerySnapshot>(
          stream: query.snapshots(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return Center(child: CircularProgressIndicator(color: primary));
            }
            if (snapshot.hasError) {
              return LargeScreenErrorState(
                title: 'Riders could not load',
                message:
                    'Refresh this dialog, then try assigning the order again.',
                source: 'OrdersScreen.riderDialog',
                error: snapshot.error,
                compact: true,
              );
            }

            var riders = snapshot.data?.docs ?? [];

            // Client-side branch filter (prioritise, not exclude)
            // Client-side search
            if (_searchQuery.isNotEmpty) {
              riders = riders.where((doc) {
                final d = doc.data() as Map<String, dynamic>;
                final n = (d['name'] ?? '').toString().toLowerCase();
                final p = (d['phone'] ?? '').toString().toLowerCase();
                return n.contains(_searchQuery) || p.contains(_searchQuery);
              }).toList();
            }

            // Sort: available first, then busy, then offline
            riders.sort((a, b) {
              final dA = a.data() as Map<String, dynamic>;
              final dB = b.data() as Map<String, dynamic>;
              const order = {'available': 0, 'busy': 1, 'offline': 2};
              final sA = order[_getRiderStatus(dA)] ?? 2;
              final sB = order[_getRiderStatus(dB)] ?? 2;
              if (sA != sB) return sA.compareTo(sB);
              // Branch match first within same status
              final brId = widget.currentBranchId ?? '';
              bool brA = false, brB = false;
              if (brId.isNotEmpty) {
                final bidsA = dA['branchIds'];
                final bidsB = dB['branchIds'];
                if (bidsA is List) brA = bidsA.contains(brId);
                if (bidsB is List) brB = bidsB.contains(brId);
              }
              if (brA != brB) return brA ? -1 : 1;
              return (dA['name'] ?? '')
                  .toString()
                  .compareTo((dB['name'] ?? '').toString());
            });

            if (riders.isEmpty) {
              return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.person_off_outlined,
                      size: 48, color: Colors.grey.shade400),
                  const SizedBox(height: 12),
                  Text(
                      _searchQuery.isEmpty
                          ? 'No riders in system.'
                          : 'No riders match search.',
                      style: TextStyle(color: Colors.grey.shade600)),
                ]),
              );
            }

            return ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: riders.length,
              itemBuilder: (context, index) {
                final doc = riders[index];
                final d = doc.data() as Map<String, dynamic>;
                final name = d['name']?.toString() ?? 'Unnamed';
                final phone = d['phone']?.toString() ?? '';
                final riderStatus = _getRiderStatus(d);
                final assignedOrder = d['assignedOrderId']?.toString() ?? '';
                final isActive = d['isActive'] != false;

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
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
                  child: Material(
                    color:
                        isDark ? Colors.white.withOpacity(0.03) : Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: !isActive
                          ? null
                          : () => _handleTap(context, doc.id, name, riderStatus,
                              assignedOrder: assignedOrder),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: Theme.of(context).dividerColor),
                        ),
                        child: Row(children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: statusColor.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Center(
                              child: Text(
                                name.isNotEmpty ? name[0].toUpperCase() : '?',
                                style: TextStyle(
                                    color: statusColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name,
                                    style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyLarge
                                            ?.color),
                                    overflow: TextOverflow.ellipsis),
                                if (phone.isNotEmpty)
                                  Text(phone,
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.color)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: statusColor.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(statusIcon, size: 11, color: statusColor),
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
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel',
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodySmall?.color)),
        ),
      ],
    );
  }
}

class _ReturnOptionsDialog extends StatefulWidget {
  const _ReturnOptionsDialog();

  @override
  State<_ReturnOptionsDialog> createState() => _ReturnOptionsDialogState();
}

class _ReturnOptionsDialogState extends State<_ReturnOptionsDialog> {
  final TextEditingController _reasonController = TextEditingController();
  final List<String> _commonReasons = [
    'Quality Issue',
    'Wrong Item(s)',
    'Missing Item(s)',
    'Customer Complaint',
    'Packaging Issue',
    'Other'
  ];
  String? _selectedReason;
  String _returnType = 'refund'; // 'refund' or 'exchange'

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.assignment_return, color: Colors.pink),
          SizedBox(width: 8),
          Text('Return Order'),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Return Type Selector
            Row(
              children: [
                Expanded(
                  child: RadioListTile<String>(
                    title: const Text('Refund', style: TextStyle(fontSize: 14)),
                    value: 'refund',
                    groupValue: _returnType,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.pink,
                    onChanged: (value) => setState(() => _returnType = value!),
                  ),
                ),
                Expanded(
                  child: RadioListTile<String>(
                    title:
                        const Text('Exchange', style: TextStyle(fontSize: 14)),
                    value: 'exchange',
                    groupValue: _returnType,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Colors.teal,
                    onChanged: (value) => setState(() => _returnType = value!),
                  ),
                ),
              ],
            ),
            const Divider(),
            const SizedBox(height: 8),

            const Text(
              'Select a reason:',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _commonReasons.map((reason) {
                final isSelected = _selectedReason == reason;
                return ChoiceChip(
                  label: Text(reason),
                  selected: isSelected,
                  selectedColor: _returnType == 'exchange'
                      ? Colors.teal.shade100
                      : Colors.pink.shade100,
                  labelStyle: TextStyle(
                    color: isSelected
                        ? (_returnType == 'exchange'
                            ? Colors.teal.shade900
                            : Colors.pink.shade900)
                        : Colors.black87,
                  ),
                  onSelected: (selected) {
                    setState(() {
                      if (selected) {
                        _selectedReason = reason;
                        if (reason != 'Other') {
                          _reasonController.text = reason;
                        } else {
                          _reasonController.clear();
                        }
                      } else {
                        _selectedReason = null;
                        _reasonController.clear();
                      }
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _reasonController,
              decoration: const InputDecoration(
                labelText: 'Details (Optional)',
                border: OutlineInputBorder(),
                hintText: 'Add more specific details...',
              ),
              maxLines: 2,
            ),
            if (_returnType == 'exchange') ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.teal.shade200),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.info_outline, color: Colors.teal, size: 16),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Exchange will reset order status to "Preparing". Revenue will NOT be deducted.',
                        style: TextStyle(fontSize: 12, color: Colors.teal),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor:
                _returnType == 'exchange' ? Colors.teal : Colors.pink,
            foregroundColor: Colors.white,
          ),
          onPressed: _selectedReason == null
              ? null
              : () {
                  Navigator.pop(context,
                      {'type': _returnType, 'reason': _reasonController.text});
                },
          child: Text(_returnType == 'exchange'
              ? 'Confirm Exchange'
              : 'Confirm Refund'),
        ),
      ],
    );
  }
}
