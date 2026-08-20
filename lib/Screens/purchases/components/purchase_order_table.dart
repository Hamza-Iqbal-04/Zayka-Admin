import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../Models/inventory/purchase_order.dart';
import '../../../utils/currency_formatter.dart';

class PurchaseOrderTable extends StatelessWidget {
  final List<PurchaseOrder> orders;
  final Function(PurchaseOrder) onEdit;
  final Function(PurchaseOrder) onReceive;
  final Function(PurchaseOrder) onDuplicate;
  final Function(PurchaseOrder) onDelete;
  final Function(PurchaseOrder) onDownload;
  final Function(PurchaseOrder) onEmail;
  final Set<String> emailedOrderIds;

  const PurchaseOrderTable({
    super.key,
    required this.orders,
    required this.onEdit,
    required this.onReceive,
    required this.onDuplicate,
    required this.onDelete,
    required this.onDownload,
    required this.onEmail,
    this.emailedOrderIds = const {},
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    if (orders.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(48),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? Colors.black.withOpacity(0.25)
                  : Colors.black.withOpacity(0.05),
              blurRadius: 24,
              spreadRadius: -4,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          children: [
            Icon(Icons.inventory_2_outlined,
                size: 64, color: theme.dividerColor),
            const SizedBox(height: 16),
            Text(
              'No Procurement Orders Found',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Try adjusting your filters or create a new request/order.',
              style: TextStyle(
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6)),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: glassBorder),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? Colors.black.withOpacity(0.25)
                    : Colors.black.withOpacity(0.05),
                blurRadius: 24,
                spreadRadius: -4,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Theme(
            data: theme.copyWith(
              dividerColor: theme.dividerColor,
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: DataTable(
                  headingRowColor: WidgetStateProperty.all(
                      theme.brightness == Brightness.dark
                          ? theme.colorScheme.primary.withOpacity(0.05)
                          : Colors.grey.shade50),
                  dataRowHeight: 70,
                  horizontalMargin: 24,
                  columnSpacing: 24,
                  columns: [
                    DataColumn(
                        label: Text('PO NUMBER',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: theme.colorScheme.primary))),
                    DataColumn(
                        label: Text('DATE',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: theme.colorScheme.primary))),
                    DataColumn(
                        label: Text('SUPPLIER',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: theme.colorScheme.primary))),
                    DataColumn(
                        label: Text('STATUS',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: theme.colorScheme.primary))),
                    DataColumn(
                        label: Text('AMOUNT',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: theme.colorScheme.primary))),
                    DataColumn(
                        label: Text('ACTIONS',
                            style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: theme.colorScheme.primary))),
                  ],
                  rows: orders
                      .map((order) => _buildDataRow(order, theme))
                      .toList(),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  DataRow _buildDataRow(PurchaseOrder order, ThemeData theme) {
    final hasEmail = emailedOrderIds.contains(order.id);
    return DataRow(
      cells: [
        DataCell(
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                order.poNumber,
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.primary),
              ),
              if (order.sourceRequestNumber.isNotEmpty)
                Text(
                  'Created from ${order.sourceRequestNumber}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.primary.withOpacity(0.75),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              if (order.notes.isNotEmpty)
                Text(
                  order.notes,
                  style: TextStyle(
                      fontSize: 11,
                      color:
                          theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
        DataCell(
          Text(DateFormat('MMM dd, yyyy').format(order.orderDate),
              style: TextStyle(color: theme.textTheme.bodyLarge?.color)),
        ),
        DataCell(
          Text(order.supplierName,
              style: TextStyle(
                  fontWeight: FontWeight.w500,
                  color: theme.textTheme.bodyLarge?.color)),
        ),
        DataCell(
          _StatusBadge(status: order.status, color: order.statusColor),
        ),
        DataCell(
          Text(
            CurrencyFormatter.format(order.totalAmount),
            style: TextStyle(
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color),
          ),
        ),
        DataCell(
          Row(
            spacing: 8,
            children: [
              if (order.isEditable)
                _ActionButton(
                  icon: Icons.edit_outlined,
                  tooltip: 'Edit',
                  onTap: () => onEdit(order),
                  color: Colors.blue,
                ),
              if (order.isReceivable)
                _ActionButton(
                  icon: Icons.call_received_outlined,
                  tooltip: 'Receive',
                  onTap: () => onReceive(order),
                  color: theme.brightness == Brightness.dark
                      ? Colors.greenAccent
                      : Colors.green,
                ),
              _ActionButton(
                icon: hasEmail
                    ? Icons.mark_email_read_outlined
                    : Icons.email_outlined,
                tooltip: hasEmail ? 'Email history' : 'Email supplier',
                onTap: () => onEmail(order),
                color: hasEmail ? theme.colorScheme.primary : Colors.blueGrey,
              ),
              _ActionButton(
                icon: Icons.copy_outlined,
                tooltip: 'Duplicate',
                onTap: () => onDuplicate(order),
                color: Colors.deepPurple,
              ),
              _ActionButton(
                icon: Icons.download_outlined,
                tooltip: 'Download PDF',
                onTap: () => onDownload(order),
                color: Colors.orange,
              ),
              _ActionButton(
                icon: Icons.delete_outline,
                tooltip: 'Delete',
                onTap: () => onDelete(order),
                color: Colors.red,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final String status;
  final Color color;

  const _StatusBadge({required this.status, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color color;

  const _ActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: 20),
      tooltip: tooltip,
      onPressed: onTap,
      color: color,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        backgroundColor: color.withOpacity(0.05),
        padding: const EdgeInsets.all(8),
      ),
    );
  }
}
