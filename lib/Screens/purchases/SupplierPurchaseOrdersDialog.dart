import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';

class SupplierPurchaseOrdersDialog extends StatefulWidget {
  final Map<String, dynamic> supplier;
  final List<String> currentBranchIds;

  const SupplierPurchaseOrdersDialog({
    super.key,
    required this.supplier,
    required this.currentBranchIds,
  });

  @override
  State<SupplierPurchaseOrdersDialog> createState() =>
      _SupplierPurchaseOrdersDialogState();
}

class _SupplierPurchaseOrdersDialogState
    extends State<SupplierPurchaseOrdersDialog> {
  Stream<List<PurchaseOrder>>? _ordersStream;
  String _ordersStreamKey = '';

  Stream<List<PurchaseOrder>> _ordersStreamFor(PurchaseOrderService service) {
    final sorted = widget.currentBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final key = '${widget.supplier['id']}|${sorted.join('|')}';
    if (_ordersStream == null || _ordersStreamKey != key) {
      _ordersStreamKey = key;
      _ordersStream = service.streamPurchaseOrders(
        widget.currentBranchIds,
        supplierId: widget.supplier['id']?.toString(),
      );
    }
    return _ordersStream!;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final isAllBranches =
        widget.currentBranchIds.length == userScope.branchIds.length;
    final poService = Provider.of<PurchaseOrderService>(context, listen: false);
    final screenSize = MediaQuery.sizeOf(context);

    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 820,
          maxHeight: screenSize.height * 0.85,
        ),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Purchase Orders: ${widget.supplier['companyName'] ?? 'Supplier'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: colors.primary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Transaction history for this supplier',
                          style: TextStyle(color: colors.textMuted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Expanded(
                child: StreamBuilder<List<PurchaseOrder>>(
                  stream: _ordersStreamFor(poService),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const QoreShimmer(
                        child: Column(
                          children: [
                            QoreSkeletonBox(height: 76, radius: 12),
                            SizedBox(height: 12),
                            QoreSkeletonBox(height: 76, radius: 12),
                            SizedBox(height: 12),
                            QoreSkeletonBox(height: 76, radius: 12),
                          ],
                        ),
                      );
                    }
                    if (snapshot.hasError) {
                      return LargeScreenErrorState(
                        title: 'Purchase orders could not load',
                        message:
                            'Refresh this supplier, then try opening purchase orders again.',
                        source: 'SupplierPurchaseOrdersDialog.ordersStream',
                        error: snapshot.error,
                        compact: true,
                      );
                    }
                    final orders = snapshot.data ?? [];
                    if (orders.isEmpty) {
                      return Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.receipt_long_outlined,
                                size: 64, color: colors.textMuted),
                            const SizedBox(height: 16),
                            Text(
                              'No purchase orders found',
                              style: TextStyle(
                                  fontSize: 16, color: colors.textSecondary),
                            ),
                          ],
                        ),
                      );
                    }

                    return ListView.separated(
                      itemCount: orders.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final order = orders[index];
                        final poNumber = order.poNumber;
                        final status = order.status;
                        final totalAmount = order.totalAmount;
                        final createdAt = order.createdAt;
                        final branchIds = order.branchIds;
                        final statusColor = order.statusColor;

                        return Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: colors.border),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: statusColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(Icons.receipt, color: statusColor),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          poNumber,
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 16,
                                            color: colors.textPrimary,
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: statusColor.withValues(
                                                alpha: 0.12),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                                color: statusColor.withValues(
                                                    alpha: 0.45)),
                                          ),
                                          child: Text(
                                            status.toUpperCase(),
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                              color: statusColor,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      DateFormat('MMM dd, yyyy • hh:mm a')
                                          .format(createdAt),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: colors.textMuted),
                                    ),
                                    if (isAllBranches &&
                                        branchIds.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        children: branchIds
                                            .take(3)
                                            .map((b) => Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: colors.info
                                                        .withValues(alpha: 0.12),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            4),
                                                  ),
                                                  child: Text(
                                                    branchFilter
                                                        .getBranchName(b),
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      color: colors.info,
                                                    ),
                                                  ),
                                                ))
                                            .toList(),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    CurrencyFormatter.format(totalAmount),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Total',
                                    style: TextStyle(
                                        fontSize: 12, color: colors.textMuted),
                                  ),
                                ],
                              ),
                            ],
                          ),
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
    );
  }
}
