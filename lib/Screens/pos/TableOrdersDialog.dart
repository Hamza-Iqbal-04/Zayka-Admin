// lib/Screens/pos/TableOrdersDialog.dart
// Odoo-style dialog — shows all active orders for a specific table
// Allows: Pay individual order, Pay All, Add more items

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../../../Widgets/CancellationDialog.dart';
import '../../../../Widgets/TimeUtils.dart';
import '../../../../services/pos/pos_service.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/pos_order_lifecycle.dart';
import '../../../../Widgets/PrintingService.dart';
import 'pos_payment_dialog.dart';

enum TableOrdersInitialAction { none, bill }

class TableOrdersDialog extends StatefulWidget {
  final String tableId;
  final String tableName;
  final List<String> branchIds;
  final TableOrdersInitialAction initialAction;
  final String? sourceRequestId;

  /// Called when user taps "Add Items" — caller should
  /// select this table in PosService and close the floor plan.
  final VoidCallback onAddItems;

  const TableOrdersDialog({
    super.key,
    required this.tableId,
    required this.tableName,
    required this.branchIds,
    required this.onAddItems,
    this.initialAction = TableOrdersInitialAction.none,
    this.sourceRequestId,
  });

  @override
  State<TableOrdersDialog> createState() => _TableOrdersDialogState();
}

class _TableOrdersDialogState extends State<TableOrdersDialog> {
  bool _autoBillAttempted = false;

  String get tableId => widget.tableId;
  String get tableName => widget.tableName;
  List<String> get branchIds => widget.branchIds;
  String get _primaryBranchId => branchIds
      .map((id) => id.trim())
      .firstWhere((id) => id.isNotEmpty, orElse: () => '');
  VoidCallback get onAddItems => widget.onAddItems;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Container(
        width: 620,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
          maxWidth: MediaQuery.sizeOf(context).width * 0.96,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(context),
            const Divider(height: 1),
            Flexible(child: _buildOrdersList(context)),
          ],
        ),
      ),
    );
  }

  // ── Header ─────────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF8AB4F8).withValues(alpha: 0.04),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF8AB4F8).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child:
                const Icon(Icons.table_bar, color: Color(0xFF8AB4F8), size: 22),
          ),
          const SizedBox(width: 12),
          // Table name + status — constrained so buttons can't push it off
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tableName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context)
                        .textTheme
                        .bodyLarge
                        ?.color
                        ?.withOpacity(0.87),
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'OCCUPIED',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: Colors.red,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Guest Count display
                    Consumer<PosService>(
                      builder: (context, pos, _) {
                        final count = pos.guestCount;
                        if (count == null) return const SizedBox.shrink();
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.blue.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.people_alt,
                                  size: 10, color: Colors.blue),
                              const SizedBox(width: 4),
                              Text(
                                '$count Guests',
                                style: const TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.blue,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Active orders',
                        style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // ── Compact action buttons that won't overflow ──
          // Transfer (icon + label on wider screens)
          Tooltip(
            message: 'Transfer Table',
            child: OutlinedButton.icon(
              onPressed: () => _showTransferDialog(context),
              icon: const Icon(Icons.swap_horiz,
                  size: 18, color: Colors.blueGrey),
              label: const Text('Transfer',
                  style: TextStyle(
                      color: Colors.blueGrey,
                      fontSize: 14,
                      fontWeight: FontWeight.bold)),
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                side: BorderSide(color: Colors.blueGrey.shade200),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          const SizedBox(width: 12),
          // Add Items
          Tooltip(
            message: 'Add Items to table',
            child: ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(context); // close this dialog
                onAddItems();
              },
              icon: const Icon(Icons.add_circle_outline, size: 18),
              label: const Text('Add Items',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF8AB4F8),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                elevation: 0,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          const SizedBox(width: 4),
          // Force Clear (SuperAdmin only)
          if (context.read<UserScopeService>().isSuperAdmin)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton(
                onPressed: () => _forceClearTable(context),
                icon: const Icon(Icons.delete_forever_rounded,
                    color: Colors.redAccent, size: 22),
                tooltip: 'Force Clear Table & Session',
                constraints: const BoxConstraints(),
                padding: const EdgeInsets.all(8),
              ),
            ),
          // Close
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close, color: Colors.grey, size: 20),
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }

  Future<void> _forceClearTable(BuildContext context) async {
    if (_primaryBranchId.isEmpty || tableId.trim().isEmpty) {
      showAppErrorDialog(
        context,
        Exception(
            'Cannot clear this table because branch or table data is missing.'),
      );
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Force Clear Table?'),
        content: const Text(
          'This will close any stuck orders, terminate active QR sessions, resolve table requests, and make the table available again.\n\n'
          'Use this ONLY if the table is stuck or customers have left without payment.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Force Clear'),
          ),
        ],
      ),
    );

    if (confirm == true && context.mounted) {
      try {
        final pos = context.read<PosService>();
        final userScope = context.read<UserScopeService>();
        final result = await pos.forceClearTable(
          branchId: _primaryBranchId,
          tableId: tableId,
          tableName: tableName,
          userScope: userScope,
        );

        if (context.mounted) {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Table cleared. Closed ${result.ordersClosed} order(s), ${result.qrSessionsClosed} QR session(s).',
              ),
              backgroundColor: Colors.red,
            ),
          );
        }
      } catch (e) {
        if (context.mounted) {
          showAppErrorDialog(
            context,
            Exception('Could not force clear table: $e'),
          );
        }
      }
    }
  }

  // ── Orders List (real-time) ────────────────────────────────────
  Widget _buildOrdersList(BuildContext context) {
    if (_primaryBranchId.isEmpty || tableId.trim().isEmpty) {
      return _buildTableOrdersNotice(
        context,
        icon: Icons.warning_amber_rounded,
        title: 'Table details unavailable',
        message:
            'This table request is missing branch or table details. Please refresh the floor plan and try again.',
      );
    }

    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: _primaryBranchId)
          .where('tableId', isEqualTo: tableId)
          .where('Order_type', isEqualTo: 'dine_in')
          .where('status', whereIn: [
        AppConstants.statusPending,
        AppConstants.statusPreparing,
        AppConstants.statusPrepared,
        AppConstants.statusServed,
      ]).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Padding(
            padding: EdgeInsets.all(40),
            child: Center(
                child: CircularProgressIndicator(color: Color(0xFF8AB4F8))),
          );
        }

        if (snapshot.hasError) {
          return _buildTableOrdersNotice(
            context,
            icon: Icons.error_outline_rounded,
            title: 'Could not load table orders',
            message:
                'Please try again. If Firestore reports an index requirement, create the index from the console link and reopen this table.',
          );
        }

        final orders = (snapshot.data?.docs ?? []).where((doc) {
          final raw = doc.data();
          if (raw is! Map) return false;
          final data = raw.cast<String, dynamic>();
          return PosService.isActiveTableOccupyingOrderData(
            data,
            tableId: tableId,
            tableName: tableName,
          );
        }).toList(growable: false)
          ..sort((a, b) {
            final aData = (a.data() as Map).cast<String, dynamic>();
            final bData = (b.data() as Map).cast<String, dynamic>();
            final byTime = _orderTimestampMs(aData).compareTo(
              _orderTimestampMs(bData),
            );
            if (byTime != 0) return byTime;
            return a.id.compareTo(b.id);
          });

        if (orders.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(40),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle_outline,
                      size: 48, color: Colors.green[300]),
                  const SizedBox(height: 12),
                  Text(
                    'No active orders',
                    style: TextStyle(fontSize: 15, color: Colors.grey[500]),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Table is clear',
                    style: TextStyle(fontSize: 12, color: Colors.grey[400]),
                  ),
                ],
              ),
            ),
          );
        }

        double outstandingTotal = 0;
        bool allServedAndPaid = orders.isNotEmpty;
        final payableOrders = <DocumentSnapshot>[];
        for (final doc in orders) {
          final raw = doc.data();
          final data = raw is Map<String, dynamic>
              ? PosService.normalizeOrderDataForPos(raw,
                  fallbackOrderId: doc.id)
              : raw is Map
                  ? PosService.normalizeOrderDataForPos(
                      Map<String, dynamic>.from(raw),
                      fallbackOrderId: doc.id,
                    )
                  : PosService.normalizeOrderDataForPos(
                      <String, dynamic>{},
                      fallbackOrderId: doc.id,
                    );
          final outstanding = PosService.getOutstandingAmount(data);
          outstandingTotal += outstanding;
          if (outstanding > 0.001) {
            payableOrders.add(doc);
          }
          if (PosService.getOrderStatus(data) != AppConstants.statusServed ||
              PosService.getPaymentStatus(data) != 'paid') {
            allServedAndPaid = false;
          }
        }
        outstandingTotal = double.parse(outstandingTotal.toStringAsFixed(2));
        _maybeAutoOpenBill(context, payableOrders, outstandingTotal);

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Orders
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.all(16),
                itemCount: orders.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final doc = orders[index];
                  final raw = doc.data();
                  final data = raw is Map<String, dynamic>
                      ? PosService.normalizeOrderDataForPos(
                          raw,
                          fallbackOrderId: doc.id,
                        )
                      : raw is Map
                          ? PosService.normalizeOrderDataForPos(
                              Map<String, dynamic>.from(raw),
                              fallbackOrderId: doc.id,
                            )
                          : PosService.normalizeOrderDataForPos(
                              <String, dynamic>{},
                              fallbackOrderId: doc.id,
                            );
                  return _TableOrderCard(
                    orderId: doc.id,
                    data: data,
                    branchIds: branchIds,
                    tableId: tableId,
                    orderIndex: index + 1,
                    totalOrders: orders.length,
                  );
                },
              ),
            ),
            _buildPayAllFooter(
              context,
              orders,
              payableOrders,
              outstandingTotal,
              allServedAndPaid,
              outstandingTotal <= 0.001, // allPaid
            ),
          ],
        );
      },
    );
  }

  Widget _buildTableOrdersNotice(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: colors.primary),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  int _orderTimestampMs(Map<String, dynamic> data) {
    final timestamp =
        data['timestamp'] ?? data['createdAt'] ?? data['createdAtMs'];
    if (timestamp is Timestamp) return timestamp.millisecondsSinceEpoch;
    if (timestamp is DateTime) return timestamp.millisecondsSinceEpoch;
    if (timestamp is num) return timestamp.toInt();
    return 0;
  }

  void _maybeAutoOpenBill(
    BuildContext context,
    List<DocumentSnapshot> payableOrders,
    double outstandingTotal,
  ) {
    if (widget.initialAction != TableOrdersInitialAction.bill ||
        _autoBillAttempted) {
      return;
    }
    _autoBillAttempted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !context.mounted) return;
      if (payableOrders.length == 1) {
        _payAllOrders(context, payableOrders, outstandingTotal);
        return;
      }

      final messenger = ScaffoldMessenger.maybeOf(context);
      if (payableOrders.isEmpty) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content:
                  Text('No payable order is currently open for this table.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      } else {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                '${payableOrders.length} payable orders found. Choose Collect Payment to settle the table.',
              ),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
    });
  }

  // ── Pay All Footer ─────────────────────────────────────────────
  Widget _buildPayAllFooter(
    BuildContext context,
    List<DocumentSnapshot> orders,
    List<DocumentSnapshot> payableOrders,
    double outstandingTotal,
    bool allServedAndPaid,
    bool allPaid,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 520;
          final summary = SizedBox(
            width: narrow ? double.infinity : 170,
            child: Column(
              crossAxisAlignment:
                  narrow ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              children: [
                Text(
                  '${orders.length} orders',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Text(
                  '${AppConstants.currencySymbol}${outstandingTotal.toStringAsFixed(2)}',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w900,
                      ),
                ),
                Text(
                  outstandingTotal > 0.001
                      ? 'Outstanding balance'
                      : 'No payment due',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          );

          final actions = <Widget>[
            if (orders.isNotEmpty)
              SizedBox(
                height: 46,
                child: OutlinedButton.icon(
                  onPressed: () =>
                      PrintingService.printReceipt(context, orders.first),
                  icon: const Icon(Icons.print, size: 20),
                  label: const Text('Print',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF8AB4F8),
                    side: const BorderSide(color: Color(0xFF8AB4F8)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                ),
              ),
            if (payableOrders.isNotEmpty)
              SizedBox(
                height: 46,
                child: ElevatedButton.icon(
                  onPressed: () =>
                      _payAllOrders(context, payableOrders, outstandingTotal),
                  icon: const Icon(Icons.payments, size: 20),
                  label: const Text(
                    'Collect Payment',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green[600],
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                  ),
                ),
              ),
            SizedBox(
              height: 46,
              child: ElevatedButton.icon(
                onPressed: !allPaid
                    ? null
                    : () async {
                        if (!allServedAndPaid) {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Orders Not Served'),
                              content: const Text(
                                'Some orders on this table are not yet marked as SERVED by the kitchen.\n\n'
                                'Since the bill is fully paid, do you want to force complete the orders and clear the table?',
                              ),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('Cancel')),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF8AB4F8),
                                      foregroundColor: Colors.white),
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('Force Complete'),
                                ),
                              ],
                            ),
                          );
                          if (confirm != true) return;

                          // Force complete the orders first
                          final batch = FirebaseFirestore.instance.batch();
                          for (final doc in orders) {
                            batch.update(doc.reference, {
                              'status': AppConstants.statusPaid,
                              'orderStatus': PosOrderLifecycle.stageCompleted,
                              'completedAt': FieldValue.serverTimestamp(),
                            });
                          }
                          await batch.commit();
                        }

                        if (!context.mounted) return;
                        final pos = context.read<PosService>();

                        // This method handles the dual-check internally
                        final success = await pos.completeOrderWithDualCheck(
                          tableId: tableId,
                          branchIds: branchIds,
                        );

                        if (!success && context.mounted) {
                          _showCompletionErrorDialog(context);
                        } else if (context.mounted) {
                          Navigator.pop(context); // Close dialog on success
                        }
                      },
                icon: const Icon(Icons.check_circle, size: 20),
                label: const Text(
                  'Complete Table',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF8AB4F8),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                ),
              ),
            ),
          ];

          if (narrow) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                summary,
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 10,
                  children: actions,
                ),
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              summary,
              const SizedBox(width: 16),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  runSpacing: 10,
                  children: actions,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showCompletionErrorDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cannot Complete Order'),
        content: const Text(
          'A table can only be freed when ALL orders are PAID.\n\n'
          'Please ensure payment is collected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _payAllOrders(
    BuildContext context,
    List<DocumentSnapshot> orders,
    double _grandTotal,
  ) async {
    final posService = context.read<PosService>();

    if (posService.cartItems.isNotEmpty) {
      showAppErrorDialog(
        context,
        Exception(
          'Cannot proceed with Pay All. Please clear your current POS cart first to avoid mixing items.',
        ),
      );
      return;
    }

    final List<DocumentSnapshot> ordersToPay;
    double totalDue;
    try {
      final freshOrders = await posService.fetchActiveDineInOrdersForTable(
        tableId: tableId,
        branchIds: branchIds,
      );
      final payableFreshOrders = freshOrders.where((doc) {
        final data = doc.data();
        return PosService.getOutstandingAmount(data) > 0.001;
      }).toList(growable: false);
      ordersToPay = List<DocumentSnapshot>.from(payableFreshOrders);
      totalDue = double.parse(payableFreshOrders.fold<double>(0, (sum, doc) {
        final data = doc.data();
        return sum + PosService.getOutstandingAmount(data);
      }).toStringAsFixed(2));
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception('Could not refresh table bill before payment: $e'),
        );
      }
      return;
    }

    if (ordersToPay.isEmpty || totalDue <= 0.001) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception('No payable order is currently open for this table.'),
        );
      }
      return;
    }

    final result = await showDialog<PosPayment>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ChangeNotifierProvider.value(
        value: posService,
        child: PosPaymentDialog(
          totalAmount: totalDue,
          branchIds: branchIds,
          onPaymentComplete: (_) {},
          returnPaymentOnly: true,
        ),
      ),
    );

    if (result == null || !context.mounted) {
      return; // User cancelled or unmounted
    }

    late final OverlayEntry loadingOverlay;
    loadingOverlay = OverlayEntry(
      builder: (_) => Container(
        color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.54),
        child: const Center(
            child: CircularProgressIndicator(color: Color(0xFF8AB4F8))),
      ),
    );
    Overlay.of(context).insert(loadingOverlay);

    try {
      final userScope = context.read<UserScopeService>();

      await posService.submitOrderWithPayment(
        userScope: userScope,
        branchIds: branchIds,
        payment: result,
        existingOrders: ordersToPay,
      );

      // ✅ FIX: Explicitly trigger table cleanup after Pay All.
      // submitOrderWithPayment may not fire cleanup if orders aren't in 'served'
      // state yet. This guarantees the dirty state is always set.
      try {
        await PosService.cleanupTableIfEmpty(
          branchIds: branchIds,
          tableId: tableId,
        );
      } catch (cleanupError) {
        debugPrint(
            '⚠️ TableOrdersDialog: Cleanup after Pay All failed: $cleanupError');
      }

      if (context.mounted) {
        Navigator.pop(context); // close table orders dialog
      }
    } catch (e) {
      final errorMessage = PosService.displayPaymentError(e);
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception('Payment failed: $errorMessage'),
        );
      }
    } finally {
      if (loadingOverlay.mounted) {
        loadingOverlay.remove();
      }
    }
  }

  Future<void> _showTransferDialog(BuildContext context) async {
    if (_primaryBranchId.isEmpty || tableId.trim().isEmpty) {
      showAppErrorDialog(
        context,
        Exception(
            'Cannot transfer this table because branch or table data is missing.'),
      );
      return;
    }

    final snap = await FirebaseFirestore.instance
        .collection('Branch')
        .doc(_primaryBranchId)
        .get();
    final rawTables = snap.data()?['Tables'] ?? snap.data()?['tables'];
    final tableRootKey =
        snap.data()?.containsKey('Tables') == true ? 'Tables' : 'tables';
    final tablesMap = rawTables is Map
        ? rawTables.map((key, value) => MapEntry(key.toString(), value))
        : <String, dynamic>{};
    final availableTables = tablesMap.entries.where((e) {
      final data = e.value is Map
          ? Map<String, dynamic>.from(e.value as Map)
          : <String, dynamic>{};
      final status = (data['status'] ?? 'available').toString().toLowerCase();
      return status == 'available' && e.key != tableId;
    }).toList();

    if (availableTables.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('No available tables to transfer to.'),
              backgroundColor: Colors.orange),
        );
      }
      return;
    }

    if (!context.mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Transfer to Table'),
        content: SizedBox(
          width: 300,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: availableTables.length,
            separatorBuilder: (_, __) => const Divider(),
            itemBuilder: (ctx, i) {
              final t = availableTables[i];
              final tableData = t.value is Map
                  ? Map<String, dynamic>.from(t.value as Map)
                  : <String, dynamic>{};
              final targetTableName =
                  tableData['name']?.toString() ?? 'Table ${t.key}';
              return ListTile(
                title: Text(targetTableName),
                onTap: () async {
                  final targetTableId = t.key.toString();
                  try {
                    final ordersSnap = await FirebaseFirestore.instance
                        .collection(AppConstants.collectionOrders)
                        .where('branchIds', arrayContains: _primaryBranchId)
                        .where('tableId', isEqualTo: tableId)
                        .where('Order_type', isEqualTo: 'dine_in')
                        .where('status', whereIn: [
                      AppConstants.statusPending,
                      AppConstants.statusPreparing,
                      AppConstants.statusPrepared,
                      AppConstants.statusServed,
                    ]).get();

                    final orderRefs = ordersSnap.docs
                        .map((doc) => doc.reference)
                        .toList(growable: false);
                    if (orderRefs.isEmpty) {
                      throw Exception(
                          'No active orders to transfer. Refresh the table.');
                    }

                    await FirebaseFirestore.instance
                        .runTransaction<void>((transaction) async {
                      final branchRef = FirebaseFirestore.instance
                          .collection('Branch')
                          .doc(_primaryBranchId);
                      final freshBranchSnap = await transaction.get(branchRef);
                      if (!freshBranchSnap.exists) {
                        throw Exception('Branch table data was not found.');
                      }
                      final freshBranchData =
                          freshBranchSnap.data() ?? <String, dynamic>{};
                      final freshTableRootKey =
                          freshBranchData.containsKey('Tables')
                              ? 'Tables'
                              : freshBranchData.containsKey('tables')
                                  ? 'tables'
                                  : tableRootKey;
                      final freshTablesRaw = freshBranchData[freshTableRootKey];
                      final freshTables = freshTablesRaw is Map
                          ? freshTablesRaw.map(
                              (key, value) => MapEntry(key.toString(), value))
                          : <String, dynamic>{};
                      final targetDataRaw = freshTables[targetTableId];
                      if (!freshTables.containsKey(targetTableId)) {
                        throw Exception(
                            'Target table was removed. Refresh floor plan.');
                      }
                      final targetData = targetDataRaw is Map
                          ? Map<String, dynamic>.from(targetDataRaw)
                          : <String, dynamic>{};
                      final targetStatus = (targetData['status'] ?? 'available')
                          .toString()
                          .toLowerCase();
                      if (targetStatus != 'available') {
                        throw Exception(
                            'Target table is no longer available. Refresh floor plan.');
                      }

                      final activeOrderSnaps =
                          <DocumentSnapshot<Map<String, dynamic>>>[];
                      for (final ref in orderRefs) {
                        final freshOrder = await transaction.get(ref);
                        if (!freshOrder.exists) continue;
                        final data = PosService.normalizeOrderDataForPos(
                          freshOrder.data() ?? <String, dynamic>{},
                          fallbackOrderId: freshOrder.id,
                        );
                        if (PosService.isActiveTableOccupyingOrderData(
                          data,
                          tableId: tableId,
                          tableName: tableName,
                        )) {
                          activeOrderSnaps.add(freshOrder);
                        }
                      }
                      if (activeOrderSnaps.isEmpty) {
                        throw Exception(
                            'No active orders to transfer. Mark the table clean if it is already finished.');
                      }

                      for (final doc in activeOrderSnaps) {
                        transaction.update(doc.reference, {
                          'tableId': targetTableId,
                          'tableName': targetTableName,
                          'tableNumber': targetTableName,
                          'previousTableId': tableId,
                          'previousTableName': tableName,
                          'tableTransferredAt': FieldValue.serverTimestamp(),
                        });
                      }

                      final sourceDataRaw = freshTables[tableId];
                      final sourceData = sourceDataRaw is Map
                          ? Map<String, dynamic>.from(sourceDataRaw)
                          : <String, dynamic>{};
                      final updates = <String, dynamic>{
                        '$freshTableRootKey.$targetTableId.status': 'occupied',
                        '$freshTableRootKey.$targetTableId.currentOrderId':
                            activeOrderSnaps.first.id,
                        '$freshTableRootKey.$targetTableId.qrSessionActive':
                            sourceData['qrSessionActive'] == true,
                        '$freshTableRootKey.$tableId.status': 'dirty',
                        '$freshTableRootKey.$tableId.dirtyAt':
                            FieldValue.serverTimestamp(),
                        '$freshTableRootKey.$tableId.currentOrderId':
                            FieldValue.delete(),
                        '$freshTableRootKey.$tableId.occupiedAt':
                            FieldValue.delete(),
                        '$freshTableRootKey.$tableId.qrSessionActive': false,
                        '$freshTableRootKey.$tableId.qrSessionId':
                            FieldValue.delete(),
                      };
                      if (targetData['occupiedAt'] == null) {
                        updates['$freshTableRootKey.$targetTableId.occupiedAt'] =
                            FieldValue.serverTimestamp();
                      }
                      transaction.update(branchRef, updates);
                    }).timeout(const Duration(seconds: 30));
                  } catch (e) {
                    if (context.mounted) {
                      showAppErrorDialog(
                        context,
                        Exception(PosService.displayTableActionError(e)),
                      );
                    }
                    return;
                  }

                  // H4 FIX: Migrate active QR sessions to the new table so the
                  // customer's QR app continues working after transfer.
                  try {
                    final sessions = await FirebaseFirestore.instance
                        .collection('qr_sessions')
                        .where('branchIds', arrayContains: _primaryBranchId)
                        .where('tableId', isEqualTo: tableId)
                        .where('status', whereIn: [
                      'open',
                      'ordering',
                      'waiting_payment'
                    ]).get();
                    if (sessions.docs.isNotEmpty) {
                      final sessionBatch = FirebaseFirestore.instance.batch();
                      for (final doc in sessions.docs) {
                        sessionBatch.update(doc.reference, {
                          'tableId': targetTableId,
                          'tableName': targetTableName,
                          'previousTableId': tableId,
                          'tableTransferredAt': FieldValue.serverTimestamp(),
                        });
                      }
                      await sessionBatch.commit();
                    }
                  } catch (e) {
                    debugPrint(
                        '⚠️ TableTransfer: QR session migration failed: $e');
                  }

                  // H4 FIX: Migrate pending service requests so staff
                  // notifications route to the correct (new) table.
                  try {
                    final requests = await FirebaseFirestore.instance
                        .collection('qr_service_requests')
                        .where('branchIds', arrayContains: _primaryBranchId)
                        .where('tableId', isEqualTo: tableId)
                        .where('status',
                            whereIn: ['pending', 'acknowledged']).get();
                    if (requests.docs.isNotEmpty) {
                      final requestBatch = FirebaseFirestore.instance.batch();
                      for (final doc in requests.docs) {
                        requestBatch.update(doc.reference, {
                          'tableId': targetTableId,
                          'tableName': targetTableName,
                          'previousTableId': tableId,
                          'tableTransferredAt': FieldValue.serverTimestamp(),
                        });
                      }
                      await requestBatch.commit();
                    }
                  } catch (e) {
                    debugPrint(
                        '⚠️ TableTransfer: Service request migration failed: $e');
                  }

                  if (ctx.mounted) {
                    // Pop the transfer picker dialog
                    Navigator.pop(ctx);
                    // Use microtask so the Navigator is fully unlocked before
                    // popping the parent TableOrdersDialog — prevents
                    // the `!_debugLocked` assertion crash on web/desktop.
                    if (context.mounted) {
                      Future.microtask(() {
                        if (context.mounted) Navigator.pop(context);
                      });
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Transferred to $targetTableName'),
                          backgroundColor: Colors.green,
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    }
                  }
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// Individual Table Order Card
// ═══════════════════════════════════════════════════════════════════
class _TableOrderCard extends StatefulWidget {
  final String orderId;
  final Map<String, dynamic> data;
  final List<String> branchIds;
  final String tableId;
  final int orderIndex;
  final int totalOrders;

  const _TableOrderCard({
    required this.orderId,
    required this.data,
    required this.branchIds,
    required this.tableId,
    required this.orderIndex,
    required this.totalOrders,
  });

  @override
  State<_TableOrderCard> createState() => _TableOrderCardState();
}

class _TableOrderCardState extends State<_TableOrderCard> {
  bool _isDeleting = false;

  String get _status => AppConstants.normalizeStatus(
      widget.data['status']?.toString() ?? AppConstants.statusPending);

  @override
  Widget build(BuildContext context) {
    final orderNumber = OrderNumberHelper.getDisplayNumber(
      widget.data,
      orderId: widget.orderId,
    );
    final items = widget.data['items'] as List<dynamic>? ?? [];
    final totalAmount = _asDouble(widget.data['totalAmount']);
    final timestamp = widget.data['timestamp'];

    return Stack(
      children: [
        Container(
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.grey.withValues(alpha: 0.12)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Card Header ──
              _buildCardHeader(orderNumber, timestamp),
              // ── Items ──
              _buildItems(items),
              // ── Footer ──
              _buildCardFooter(context, totalAmount),
            ],
          ),
        ),
        if (_isDeleting)
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Center(
                child: CircularProgressIndicator(color: Colors.red),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCardHeader(String orderNumber, dynamic timestamp) {
    final userScope = context.watch<UserScopeService>();
    final canApproveCancellation = PosService.canApproveCancellation(userScope);
    final hasPendingCancellation =
        PosService.hasPendingCancellationRequest(widget.data);
    final canCancel = PosService.canCreateCancellationRequest(widget.data);
    Color statusColor;
    switch (_status) {
      case AppConstants.statusPending:
        statusColor = Colors.orange;
        break;
      case AppConstants.statusPreparing:
        statusColor = Colors.blue;
        break;
      case AppConstants.statusPrepared:
        statusColor = Colors.green;
        break;
      case AppConstants.statusServed:
        statusColor = Colors.teal;
        break;
      case AppConstants.statusCancelled:
        statusColor = Colors.red;
        break;
      default:
        statusColor = Colors.grey;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.04),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
      ),
      child: Row(
        children: [
          // Order number
          Text(
            'Order #$orderNumber',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Theme.of(context)
                  .textTheme
                  .bodyLarge
                  ?.color
                  ?.withOpacity(0.87),
            ),
          ),
          const Spacer(),
          // ── DUAL STATUS BADGES ──
          _buildStatusBadge(PosService.getOrderStatus(widget.data)),
          const SizedBox(width: 8),
          _buildPaymentBadge(PosService.getPaymentStatus(widget.data)),
          const SizedBox(width: 8),
          if (hasPendingCancellation && canApproveCancellation) ...[
            IconButton(
              onPressed: () =>
                  _reviewCancellationRequest(context, approve: false),
              icon: const Icon(Icons.close_rounded,
                  color: Colors.orange, size: 20),
              tooltip: 'Reject cancellation request',
              constraints: const BoxConstraints(),
              padding: EdgeInsets.zero,
            ),
            const SizedBox(width: 8),
            IconButton(
              onPressed: () =>
                  _reviewCancellationRequest(context, approve: true),
              icon: const Icon(Icons.check_rounded,
                  color: Colors.redAccent, size: 20),
              tooltip: 'Approve cancellation request',
              constraints: const BoxConstraints(),
              padding: EdgeInsets.zero,
            ),
          ] else if (hasPendingCancellation) ...[
            const Tooltip(
              message: 'Cancellation pending manager approval',
              child: Icon(Icons.pending_actions_rounded,
                  color: Colors.orange, size: 20),
            ),
          ] else if (canCancel) ...[
            IconButton(
              onPressed: () => _confirmCancelOrder(context),
              icon: const Icon(Icons.cancel_outlined,
                  color: Colors.redAccent, size: 20),
              tooltip: canApproveCancellation
                  ? 'Cancel Order'
                  : 'Request cancellation',
              constraints: const BoxConstraints(),
              padding: EdgeInsets.zero,
            ),
          ],
          // Time
          if (timestamp != null) ...[
            const SizedBox(width: 8),
            _buildTimeBadge(timestamp),
          ],
        ],
      ),
    );
  }

  Widget _buildTimeBadge(dynamic timestamp) {
    try {
      final orderTime = (timestamp as Timestamp).toDate();
      final elapsed = TimeUtils.nowQatar().difference(orderTime);
      final minutes = elapsed.inMinutes;
      final color = minutes < 10
          ? Colors.green
          : minutes < 30
              ? Colors.orange
              : Colors.red;

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.timer_outlined, size: 11, color: color),
            const SizedBox(width: 3),
            Text(
              '${minutes}m',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      );
    } catch (_) {
      return const SizedBox.shrink();
    }
  }

  Widget _buildItems(List<dynamic> items) {
    if (items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Text('No items',
            style: TextStyle(color: Colors.grey, fontSize: 12)),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: items.asMap().entries.take(6).map((entry) {
          final index = entry.key;
          final item = entry.value;
          if (item is! Map) {
            return const SizedBox.shrink();
          }
          final itemMap = item.cast<String, dynamic>();
          final name = itemMap['name']?.toString() ?? 'Item';
          final qty = itemMap['quantity'] ?? 1;
          final qtyNumber = _asDouble(qty, fallback: 1);
          final price = _asDouble(itemMap['price']);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Center(
                    child: Text(
                      '${qty}x',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey[700],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w500),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '${AppConstants.currencySymbol}${(price * qtyNumber).toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey[600],
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  onPressed: () => _confirmRemoveItem(context, index),
                  icon: const Icon(Icons.delete_outline,
                      size: 16, color: Colors.redAccent),
                  tooltip: 'Remove Item',
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  double _asDouble(dynamic value, {double fallback = 0}) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? fallback;
  }

  Widget _buildStatusBadge(String status) {
    Color statusColor;
    final s = AppConstants.normalizeStatus(status);
    switch (s) {
      case AppConstants.statusPending:
        statusColor = Colors.blue;
        break;
      case AppConstants.statusPreparing:
        statusColor = Colors.orange;
        break;
      case AppConstants.statusPrepared:
        statusColor = Colors.green;
        break;
      case AppConstants.statusServed:
        statusColor = const Color(0xFF8AB4F8);
        break;
      case AppConstants.statusCancelled:
        statusColor = Colors.red;
        break;
      default:
        statusColor = Colors.grey;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: statusColor, width: 0.5),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
            fontSize: 9, fontWeight: FontWeight.w800, color: statusColor),
      ),
    );
  }

  Widget _buildPaymentBadge(String status) {
    final isPaid = status == 'paid';
    final color = isPaid ? Colors.green : Colors.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color, width: 0.5),
      ),
      child: Text(
        isPaid ? 'PAID' : 'UNPAID',
        style:
            TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: color),
      ),
    );
  }

  Widget _buildCardFooter(BuildContext context, double totalAmount) {
    final normalized =
        AppConstants.normalizeStatus(widget.data['status']?.toString() ?? '');
    final statusColors = {
      AppConstants.statusPending: Colors.orange,
      AppConstants.statusPreparing: Colors.blue,
      AppConstants.statusPrepared: Colors.teal,
      AppConstants.statusServed: Colors.green,
      AppConstants.statusCancelled: Colors.red,
    };
    final statusColor = statusColors[normalized] ?? Colors.grey;
    final statusLabel = AppConstants.getStatusDisplayText(normalized);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(14)),
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Row(
        children: [
          Text(
            '${AppConstants.currencySymbol}${totalAmount.toStringAsFixed(2)}',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Theme.of(context)
                  .textTheme
                  .bodyLarge
                  ?.color
                  ?.withOpacity(0.87),
            ),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: statusColor.withValues(alpha: 0.3)),
            ),
            child: Text(
              statusLabel,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: statusColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmCancelOrder(BuildContext context) async {
    final userScope = context.read<UserScopeService>();
    final canCancelDirectly = PosService.canApproveCancellation(userScope);
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => CancellationReasonDialog(
        title: canCancelDirectly ? 'Cancel Order?' : 'Request Cancellation?',
        confirmText: canCancelDirectly ? 'Cancel Order' : 'Send Request',
        cancelText: 'Keep Order',
        reasons: CancellationReasons.orderReasons,
        themeColor: Colors.red,
      ),
    );

    if (reason != null && reason.trim().isNotEmpty && mounted) {
      setState(() => _isDeleting = true);
      try {
        final posService = context.read<PosService>();
        final result = await posService.requestOrCancelOrder(
          orderId: widget.orderId,
          userScope: userScope,
          reason: reason.trim(),
          tableId: widget.tableId,
          branchIds: widget.branchIds,
          source: 'table_orders',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message),
              backgroundColor:
                  result.isCancelled ? Colors.green : Colors.orange,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(
              canCancelDirectly
                  ? 'Failed to cancel order: $e'
                  : 'Failed to request cancellation: $e',
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _isDeleting = false);
      }
    }
  }

  Future<void> _reviewCancellationRequest(
    BuildContext context, {
    required bool approve,
  }) async {
    String? rejectionReason;
    if (!approve) {
      rejectionReason = await showDialog<String>(
        context: context,
        builder: (_) => CancellationReasonDialog(
          title: 'Reject Cancellation Request?',
          confirmText: 'Reject Request',
          cancelText: 'Back',
          reasons: const [
            'Order can still be fulfilled',
            'Customer changed mind',
            'Order already handed over',
            'Manager override',
            'Other',
          ],
          themeColor: Colors.orange,
        ),
      );
      if (rejectionReason == null || rejectionReason.trim().isEmpty) return;
    }

    if (!mounted) return;
    setState(() => _isDeleting = true);
    try {
      final posService = context.read<PosService>();
      final userScope = context.read<UserScopeService>();
      if (approve) {
        await posService.approveCancellationRequest(
          orderId: widget.orderId,
          userScope: userScope,
          tableId: widget.tableId,
          branchIds: widget.branchIds,
        );
      } else {
        await posService.rejectCancellationRequest(
          orderId: widget.orderId,
          userScope: userScope,
          reason: rejectionReason!.trim(),
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            approve
                ? 'Cancellation approved and order cancelled.'
                : 'Cancellation request rejected.',
          ),
          backgroundColor: approve ? Colors.green : Colors.orange,
        ),
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(
            approve
                ? 'Failed to approve cancellation: $e'
                : 'Failed to reject cancellation: $e',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  Future<void> _confirmRemoveItem(BuildContext context, int index) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Item?'),
        content: const Text(
            'Are you sure you want to remove this item from the order?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Item')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      // Local status check to avoid masked exception issues on Web
      if (_status == AppConstants.statusPrepared ||
          _status == AppConstants.statusServed) {
        _showRestrictedActionDialog(
          context,
          "Cannot remove items from an order that is already ${_status.toUpperCase()}.",
        );
        return;
      }

      setState(() => _isDeleting = true);
      try {
        final posService = context.read<PosService>();
        final userScope = context.read<UserScopeService>();
        await posService.removeItemFromOrder(
          orderId: widget.orderId,
          itemIndex: index,
          userScope: userScope,
          branchIds: widget.branchIds,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Item removed successfully'),
                backgroundColor: Colors.green),
          );
        }
      } catch (e) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception('Failed to remove item: $e'),
          );
        }
      } finally {
        if (mounted) setState(() => _isDeleting = false);
      }
    }
  }

  void _showRestrictedActionDialog(BuildContext context, String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.warning_amber_rounded, color: Colors.red),
            ),
            const SizedBox(width: 12),
            const Text('Action Blocked'),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8AB4F8),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('OK',
                style: TextStyle(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white)),
          ),
        ],
      ),
    );
  }
}
