import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/LargeScreenErrorState.dart';
import '../../../Widgets/qore_shimmer.dart';
import '../../../services/inventory/purchase_order_service.dart';
import '../../../Models/inventory/purchase_order.dart';
import '../../../main.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../utils/currency_formatter.dart';

class SupplierPurchaseOrdersList extends StatefulWidget {
  final String supplierId;
  final List<String> branchIds;

  const SupplierPurchaseOrdersList({
    super.key,
    required this.supplierId,
    required this.branchIds,
  });

  @override
  State<SupplierPurchaseOrdersList> createState() =>
      _SupplierPurchaseOrdersListState();
}

class _SupplierPurchaseOrdersListState
    extends State<SupplierPurchaseOrdersList> {
  final ScrollController _scrollController = ScrollController();
  Stream<List<PurchaseOrder>>? _ordersStream;
  String _ordersStreamKey = '';

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Stream<List<PurchaseOrder>> _getOrdersStream(PurchaseOrderService service) {
    final key = '${widget.supplierId}|${_branchScopeKey(widget.branchIds)}';
    if (_ordersStream == null || _ordersStreamKey != key) {
      _ordersStreamKey = key;
      _ordersStream = service.streamPurchaseOrders(
        widget.branchIds,
        supplierId: widget.supplierId,
      );
    }
    return _ordersStream!;
  }

  String _branchScopeKey(List<String> branchIds) {
    final sorted = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return sorted.join('|');
  }

  @override
  Widget build(BuildContext context) {
    final poService = Provider.of<PurchaseOrderService>(context, listen: false);
    final colors = context.appColors;
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final isAllBranches =
        widget.branchIds.length >= userScope.branchIds.length &&
            widget.branchIds.length > 1;

    return StreamBuilder<List<PurchaseOrder>>(
      stream: _getOrdersStream(poService),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Padding(
            padding: EdgeInsets.all(14.0),
            child: QoreShimmer(
              child: Column(
                children: [
                  QoreSkeletonBox(height: 44, radius: 10),
                  SizedBox(height: 8),
                  QoreSkeletonBox(height: 44, radius: 10),
                ],
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Order history could not load',
            message:
                'Refresh this supplier history. If it keeps failing, contact an admin.',
            source: 'SupplierPurchaseOrdersList.ordersStream',
            error: snapshot.error,
            compact: true,
          );
        }
        final orders = snapshot.data ?? [];
        if (orders.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.receipt_long_outlined,
                      size: 32, color: colors.textMuted),
                  const SizedBox(height: 8),
                  Text('No purchase orders found',
                      style: TextStyle(color: colors.textMuted, fontSize: 13)),
                ],
              ),
            ),
          );
        }

        return Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          child: ListView.separated(
            controller: _scrollController,
            primary: false,
            padding: const EdgeInsets.all(12),
            itemCount: orders.length,
            shrinkWrap: true,
            separatorBuilder: (_, __) =>
                Divider(height: 16, color: colors.border),
            itemBuilder: (context, index) {
              final order = orders[index];
              final poNumber = order.poNumber;
              final status = order.status;
              final amount = order.totalAmount;
              final date = order.createdAt;
              final orderBranchIds = order.branchIds;
              final statusColor = order.statusColor;

              return Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.description_outlined,
                        size: 16, color: statusColor),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          poNumber,
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                              color: colors.textPrimary),
                        ),
                        Text(
                          DateFormat('MMM dd, yyyy • hh:mm a').format(date),
                          style:
                              TextStyle(fontSize: 10, color: colors.textMuted),
                        ),
                        if (isAllBranches && orderBranchIds.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 4,
                            children: orderBranchIds
                                .take(2)
                                .map((b) => Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 4, vertical: 1),
                                      decoration: BoxDecoration(
                                        color:
                                            colors.info.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        branchFilter.getBranchName(b),
                                        style: TextStyle(
                                            fontSize: 8,
                                            color: colors.info,
                                            fontWeight: FontWeight.bold),
                                      ),
                                    ))
                                .toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        CurrencyFormatter.format(amount),
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: colors.textPrimary),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                              color: statusColor.withValues(alpha: 0.3)),
                        ),
                        child: Text(
                          status.toUpperCase(),
                          style: TextStyle(
                            fontSize: 8,
                            fontWeight: FontWeight.bold,
                            color: statusColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
