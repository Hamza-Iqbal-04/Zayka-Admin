import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../../services/inventory/PurchaseOrderService.dart';
import '../../../Models/inventory/purchase_order.dart';
import '../../../main.dart';

class SupplierPurchaseOrdersList extends StatelessWidget {
  final String supplierId;
  final List<String> branchIds;

  const SupplierPurchaseOrdersList({
    super.key,
    required this.supplierId,
    required this.branchIds,
  });

  @override
  Widget build(BuildContext context) {
    final poService = Provider.of<PurchaseOrderService>(context, listen: false);
    final userScope = context.watch<UserScopeService>();
    final isAllBranches = branchIds.length >= userScope.branchIds.length && branchIds.length > 1;

    return StreamBuilder<List<PurchaseOrder>>(
      stream: poService.streamPurchaseOrders(
        branchIds,
        supplierId: supplierId,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24.0),
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.deepPurple),
            ),
          );
        }
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text('Error loading history: ${snapshot.error}',
                  style: const TextStyle(color: Colors.red, fontSize: 12)),
            ),
          );
        }
        final orders = snapshot.data ?? [];
        if (orders.isEmpty) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(32.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.receipt_long_outlined, size: 32, color: Colors.grey),
                  SizedBox(height: 8),
                  Text('No purchase orders found',
                      style: TextStyle(color: Colors.grey, fontSize: 13)),
                ],
              ),
            ),
          );
        }

        return Scrollbar(
          thumbVisibility: true,
          child: ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: orders.length,
            shrinkWrap: true,
            separatorBuilder: (_, __) => const Divider(height: 16, color: Color(0xFFEEEEEE)),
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
                      color: statusColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.description_outlined, size: 16, color: statusColor),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          poNumber,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.black87),
                        ),
                        Text(
                          DateFormat('MMM dd, yyyy • hh:mm a').format(date),
                          style: TextStyle(fontSize: 10, color: Colors.grey.shade600),
                        ),
                        if (isAllBranches && orderBranchIds.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 4,
                            children: orderBranchIds.take(2).map((b) => Container(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                'Branch $b',
                                style: TextStyle(fontSize: 8, color: Colors.blue.shade700, fontWeight: FontWeight.bold),
                              ),
                            )).toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '\$${amount.toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.black87),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: statusColor.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: statusColor.withOpacity(0.3)),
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
