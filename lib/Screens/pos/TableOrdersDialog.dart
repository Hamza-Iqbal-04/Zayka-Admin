// lib/Screens/pos/TableOrdersDialog.dart
// Robust, production-grade dialog — shows all active orders for a specific table.
// Allows: Pay individual order, Pay All, Add more items, Transfer table,
//         Cancel order, Remove item, Complete table.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../../../services/pos/pos_service.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/pos_order_query_service.dart';
import '../../../../services/pos/pos_order_lifecycle.dart';
import '../../../../Widgets/PrintingService.dart';
import '../../../../services/print/printer_config_service.dart';
import '../../../../Widgets/CancellationDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../services/core/app_feature_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/pos/reservation_service.dart';
import '../../services/pos/pos_firestore_mutation_service.dart';
import '../../services/qr/qr_token_service.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import 'force_clear_pin_dialog.dart';
import 'pos_payment_dialog.dart';

/// Controls whether the dialog should auto-trigger a bill flow on open.
enum TableOrdersInitialAction { none, bill }

class TableOrdersDialog extends StatefulWidget {
  final String tableId;
  final String tableName;
  final List<String> branchIds;

  /// Called when user taps "Add Items" — caller should
  /// select this table in PosService and close the floor plan.
  final VoidCallback onAddItems;

  /// Optional: auto-trigger bill on open (unused currently, reserved for future).
  final TableOrdersInitialAction initialAction;

  /// Optional: the QR service request ID that opened this dialog.
  final String? sourceRequestId;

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
  // ── Global busy state ──────────────────────────────────────────
  // Prevents double-taps on ANY action while a network call is in-flight.
  bool _isBusy = false;
  bool _isPromptingAction = false;
  bool _sourceRequestResolved = false;
  String? _busyAction; // e.g. 'pay_all', 'transfer', 'complete', 'cancel_<id>'

  // Bug 5 fix: changed stream type to List<QueryDocumentSnapshot> to allow
  // using mergeQueryStreams for chunked whereIn queries across all active
  // operational statuses. QuerySnapshot type limited to single whereIn chunks.
  late final Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _ordersStream;

  @override
  void initState() {
    super.initState();
    // Bug 5 fix: query ALL active operational statuses, not just the original
    // 4 (pending/preparing/prepared/served). Stale orders can end up in
    // extended states like 'waiting_payment', 'open', 'placed', etc. which
    // would otherwise be invisible in this dialog while keeping the table locked.
    //
    // Firestore limits whereIn to 10 values, so we chunk the statuses and
    // merge the streams client-side (deduplicating by doc ID).
    _ordersStream = _buildOrdersStream();
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _buildOrdersStream() {
    // Guard: if no branch is available, return an empty stream.
    if (widget.branchIds.isEmpty) {
      return Stream.value(const []);
    }

    final ordersRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (s, _) => s.data() ?? {},
          toFirestore: (v, _) => v,
        );

    final allActiveStatuses = PosOrderQueryService.activeOperationalStatuses;
    final chunks = PosOrderQueryService.chunks(allActiveStatuses, 10);

    final queries = <Query<Map<String, dynamic>>>[];
    for (final typeVariant in const [AppConstants.orderTypeDineIn, 'Dine-In']) {
      for (final chunk in chunks) {
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: widget.branchIds.first)
              .where('tableId', isEqualTo: widget.tableId)
              .where('Order_type', isEqualTo: typeVariant)
              .where('status', whereIn: chunk)
              .orderBy('timestamp', descending: false),
        );
      }
    }

    return PosOrderQueryService.mergeQueryStreams(
      queries,
      debugLabel: 'TableOrdersDialog active orders',
    );
  }

  // ── Helpers ────────────────────────────────────────────────────

  /// Execute [task] with busy-guard. Shows loading state for [action].
  Future<void> _runGuarded(String action, Future<void> Function() task) async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _busyAction = action;
    });
    try {
      await task();
    } catch (e) {
      if (mounted) {
        _showError(PosService.displayError(e));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _busyAction = null;
        });
      }
    }
  }

  void _showError(String message) {
    debugPrint('⚠️ TableOrdersDialog: $message');
  }

  void _showSuccess(String message) {
    debugPrint('ℹ️ TableOrdersDialog: $message');
  }

  double _safeOutstanding(Map<String, dynamic> data) {
    final total = PosOrderLifecycle.totalAmountFromData(data);
    final paid = PosOrderLifecycle.paidAmountFromData(data);
    final computedDue =
        total > paid + 0.01 ? double.parse((total - paid).toStringAsFixed(2)) : 0.0;

    // Never trust isPaid == true if paid amount is still below total
    if (total > 0 && paid < total - 0.01) {
      final lifecycleDue = PosOrderLifecycle.outstandingAmount(data);
      return lifecycleDue > computedDue ? lifecycleDue : computedDue;
    }

    double outstanding = PosService.getOutstandingAmount(data);

    final explicitPaymentStatus =
        data['paymentStatus']?.toString().toLowerCase();
    final bool isExplicitlyPaid =
        explicitPaymentStatus == 'paid' || data['isPaid'] == true;

    final normalizedStatus =
        AppConstants.normalizeStatus(data['status']?.toString());
    final bool isImplicitlyPaid =
        normalizedStatus == AppConstants.statusPaid ||
            normalizedStatus == AppConstants.statusCollected ||
            normalizedStatus == AppConstants.statusDelivered;

    if ((isExplicitlyPaid || isImplicitlyPaid) &&
        !(total > 0 && paid < total - 0.01)) {
      outstanding = 0.0;
    }
    return outstanding;
  }

  bool get _hasUnresolvedSourceRequest {
    final reqId = widget.sourceRequestId?.trim() ?? '';
    return reqId.isNotEmpty && !_sourceRequestResolved;
  }

  Future<void> _resolveSourceRequest(BuildContext context) async {
    final reqId = widget.sourceRequestId?.trim() ?? '';
    if (reqId.isEmpty || _sourceRequestResolved) return;
    final userScope = context.read<UserScopeService>();
    await _runGuarded('resolve_request', () async {
      await QrTokenService().resolveServiceRequest(
        requestId: reqId,
        staffEmail: userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : userScope.userIdentifier,
        resolution: 'resolved_from_table_orders',
      );
      if (mounted) {
        setState(() => _sourceRequestResolved = true);
        _showSuccess('Service request marked resolved.');
      }
    });
  }

  Future<void> _maybeOfferResolveSourceRequest(BuildContext context) async {
    if (!_hasUnresolvedSourceRequest || !context.mounted) return;
    final reqId = widget.sourceRequestId!.trim();
    final userScope = context.read<UserScopeService>();
    final shouldResolve = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Resolve Service Request?'),
        content: const Text(
          'This table was opened from a QR service request. Mark the request as resolved now?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep Open'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Mark Resolved'),
          ),
        ],
      ),
    );
    if (shouldResolve == true) {
      try {
        await QrTokenService().resolveServiceRequest(
          requestId: reqId,
          staffEmail: userScope.userEmail.isNotEmpty
              ? userScope.userEmail
              : userScope.userIdentifier,
          resolution: 'resolved_from_table_orders',
        );
        if (mounted) {
          setState(() => _sourceRequestResolved = true);
        }
      } catch (e) {
        if (mounted) {
          _showError('Could not resolve service request: ${PosService.displayError(e)}');
        }
      }
    }
  }

  // ── Build ──────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.border),
      ),
      child: Container(
        width: (MediaQuery.sizeOf(context).width - 32).clamp(320.0, 720.0),
        constraints: BoxConstraints(
          maxHeight:
              (MediaQuery.sizeOf(context).height * 0.9).clamp(400.0, 640.0),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(context),
            const Divider(height: 1),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.sizeOf(context).height * 0.7)
                    .clamp(300.0, 500.0),
              ),
              child: _buildOrdersList(context),
            ),
          ],
        ),
      ),
    );
  }

  // ── Header ─────────────────────────────────────────────────────

  Widget _buildHeader(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.table_bar, color: colors.primary, size: 22),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.tableName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.red.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'OCCUPIED',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: colors.danger,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                          Text(
                            'Active orders',
                            style: TextStyle(
                                fontSize: 11, color: colors.textMuted),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_hasUnresolvedSourceRequest)
                  OutlinedButton.icon(
                    onPressed:
                        _isBusy ? null : () => _resolveSourceRequest(context),
                    icon: _busyAction == 'resolve_request'
                        ? const _MiniSpinner(color: Colors.green)
                        : const Icon(Icons.check_circle_outline,
                            size: 16, color: Colors.green),
                    label: const Text(
                      'Mark Request Resolved',
                      style: TextStyle(
                        color: Colors.green,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      side: BorderSide(color: Colors.green.shade300),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                // Transfer
                Tooltip(
                  message: 'Transfer Table',
                  child: OutlinedButton.icon(
                    onPressed: _isBusy ? null : () => _handleShiftTable(context),
                    icon: _busyAction == 'shift_table'
                        ? const _MiniSpinner()
                        : const Icon(Icons.swap_horiz,
                            size: 18, color: Colors.blueGrey),
                    label: const Text('Transfer / Shift',
                        style: TextStyle(
                            color: Colors.blueGrey,
                            fontSize: 13,
                            fontWeight: FontWeight.bold)),
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      side: BorderSide(color: Colors.blueGrey.shade200),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ),
                // Add Items
                Tooltip(
                  message: 'Add Items to table',
                  child: ElevatedButton.icon(
                    onPressed: _isBusy
                        ? null
                        : () {
                            Navigator.pop(context);
                            widget.onAddItems();
                          },
                    icon: const Icon(Icons.add_circle_outline, size: 18),
                    label: const Text('Add Items',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ),
                // Force Clear
                Tooltip(
                  message: 'Force clear table',
                  child: IconButton(
                    onPressed: _isBusy ? null : () => _handleForceClear(context),
                    icon: Icon(Icons.delete_sweep_rounded,
                        color: _isBusy ? Colors.grey : Colors.red, size: 20),
                    padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(),
                  ),
                ),
                // Close
                IconButton(
                  onPressed: _isBusy ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Orders List (real-time) ────────────────────────────────────

  Widget _buildOrdersList(BuildContext context) {
    final colors = context.appColors;
    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: _ordersStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return Center(
            child: CircularProgressIndicator(color: colors.primary),
          );
        }

        // Swallow transient Firestore errors silently — the stream will recover.
        if (snapshot.hasError && !snapshot.hasData) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_off_rounded,
                    size: 40, color: Colors.grey[400]),
                const SizedBox(height: 12),
                const Text('Error loading orders',
                    style: TextStyle(color: Colors.grey, fontSize: 13)),
              ],
            ),
          );
        }

        final orders = snapshot.data ?? [];

        if (orders.isEmpty) {
          return Center(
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
          );
        }

        // Compute aggregates
        double outstandingTotal = 0;
        final payableOrders = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
        final nonCancelledOrders = orders.where((doc) {
          final data = doc.data();
          return !PosOrderLifecycle.isCancelled(data);
        }).toList(growable: false);

        if (nonCancelledOrders.isEmpty) {
          return Center(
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
          );
        }

        bool allServedAndPaid = nonCancelledOrders.isNotEmpty;

        for (final doc in nonCancelledOrders) {
          final data = doc.data();
          final outstanding = _safeOutstanding(data);
          outstandingTotal += outstanding;
          if (outstanding > 0.001) {
            payableOrders.add(doc);
          }
          final orderStatus = PosService.getOrderStatus(data);
          final isServedOrCompleted =
              orderStatus == AppConstants.statusServed ||
              orderStatus == PosOrderLifecycle.stageCompleted ||
              orderStatus == 'completed' ||
              orderStatus == 'served';
          final isPaid = (PosService.getPaymentStatus(data) == 'paid' &&
                  outstanding <= 0.001) ||
              outstanding <= 0.001;
          if (!isServedOrCompleted || !isPaid) {
            allServedAndPaid = false;
          }
        }
        outstandingTotal = double.parse(outstandingTotal.toStringAsFixed(2));

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.all(16),
                itemCount: nonCancelledOrders.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final doc = nonCancelledOrders[index];
                  final data = doc.data();
                  return _OrderCard(
                    orderId: doc.id,
                    data: data,
                    isBusy: _isBusy,
                    busyAction: _busyAction,
                    onCancel: () => _handleCancelOrder(context, doc.id, data),
                    onPrint: () => PrintingService.printReceipt(context, doc),
                    onRemoveItem: (idx, lineId) =>
                        _handleRemoveItem(context, doc.id, idx, data,
                            lineId: lineId),
                  );
                },
              ),
            ),
            _buildFooter(
              context,
              nonCancelledOrders,
              payableOrders,
              outstandingTotal,
              allServedAndPaid,
            ),
          ],
        );
      },
    );
  }

  // ── Footer ─────────────────────────────────────────────────────

  Widget _buildFooter(
    BuildContext context,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> orders,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> payableOrders,
    double outstandingTotal,
    bool allServedAndPaid,
  ) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
      ),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${orders.length} order${orders.length == 1 ? '' : 's'}',
                  style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                ),
                Text(
                  '${AppConstants.currencySymbol}${outstandingTotal.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                Text(
                  outstandingTotal > 0.001
                      ? 'Outstanding balance'
                      : 'No payment due',
                  style: TextStyle(fontSize: 11, color: Colors.grey[500]),
                ),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // Print
                if (orders.isNotEmpty)
                  SizedBox(
                    height: 46,
                    child: OutlinedButton.icon(
                      onPressed: _isBusy
                          ? null
                          : () async {
                              if (orders.length == 1) {
                                await PrintingService.printReceipt(
                                    context, orders.first);
                              } else {
                                final toPrint = orders
                                    .where((d) =>
                                        !PosOrderLifecycle.isCancelled(
                                            d.data()))
                                    .toList();
                                for (final doc
                                    in (toPrint.isNotEmpty ? toPrint : orders)) {
                                  if (!context.mounted) break;
                                  await PrintingService.printReceipt(
                                      context, doc);
                                }
                              }
                            },
                      icon: const Icon(Icons.print, size: 20),
                      label: Text(
                        orders.length > 1
                            ? 'Print All (${orders.length})'
                            : 'Print',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.primary,
                        side: BorderSide(color: colors.primary),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                      ),
                    ),
                  ),
                // Pay
                if (payableOrders.isNotEmpty)
                  SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: _isBusy
                          ? null
                          : () => _handlePayAll(
                              context, payableOrders, outstandingTotal),
                      icon: _busyAction == 'pay_all'
                          ? const _MiniSpinner(color: Colors.white)
                          : const Icon(Icons.payments, size: 20),
                      label: const Text(
                        'Collect Payment',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.bold),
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
                // Complete Table
                SizedBox(
                  height: 46,
                  child: ElevatedButton.icon(
                    onPressed: (!allServedAndPaid || _isBusy)
                        ? null
                        : () => _handleCompleteTable(context),
                    icon: _busyAction == 'complete'
                        ? const _MiniSpinner(color: Colors.white)
                        : const Icon(Icons.check_circle, size: 20),
                    label: Text(
                      _busyAction == 'complete'
                          ? 'Completing...'
                          : 'Complete Table',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // ACTION HANDLERS
  // ═══════════════════════════════════════════════════════════════

  // ── Pay All ────────────────────────────────────────────────────

  Future<void> _handlePayAll(
    BuildContext context,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> orders,
    double grandTotal,
  ) async {
    if (_isBusy || _isPromptingAction) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();

    if (posService.cartItems.isNotEmpty) {
      _showError(
          'Clear the current POS cart first before collecting payment.');
      return;
    }

    PosPayment? result;
    _isPromptingAction = true;
    try {
      // Open payment dialog (NOT guarded — dialog is user-interactive)
      result = await showDialog<PosPayment>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: posService),
            ChangeNotifierProvider.value(value: userScope),
            ChangeNotifierProvider.value(
              value: context.read<AppFeatureService>(),
            ),
            ChangeNotifierProvider.value(
              value: context.read<BranchFilterService>(),
            ),
          ],
          child: PosPaymentDialog(
            totalAmount: 0.0,
            existingTableTotal: grandTotal,
            existingOrders: orders,
            branchIds: widget.branchIds,
            useExplicitOrdersOnly: true,
            onPaymentComplete: (_) {},
            returnPaymentOnly: true,
          ),
        ),
      );
    } finally {
      _isPromptingAction = false;
    }

    if (result == null || !mounted) return;
    final settledPayment = result;
    final branchId = widget.branchIds.isNotEmpty ? widget.branchIds.first : '';

    if (!mounted) return;
    final rootNavContext = Navigator.of(context, rootNavigator: true).context;
    await _runGuarded('pay_all', () async {
      bool paymentPersisted = false;
      String completedOrderId = '';
      try {
        completedOrderId = await posService.submitOrderWithPayment(
          userScope: userScope,
          branchIds: widget.branchIds,
          payment: settledPayment,
          existingOrders: orders,
          useExplicitOrdersOnly: true,
        );
        paymentPersisted = true;
        if (settledPayment.walletHoldIds.isNotEmpty && orders.isNotEmpty) {
          WalletPosPaymentSettlement().capturePaymentEventually(
            payment: settledPayment,
            branchId: branchId,
            orderId:
                completedOrderId.isNotEmpty ? completedOrderId : orders.first.id,
            source: 'pos_table_orders',
          );
        }
      } catch (e) {
        if (!paymentPersisted && settledPayment.walletHoldIds.isNotEmpty) {
          WalletPosPaymentSettlement().releasePaymentEventually(
            payment: settledPayment,
            branchId: branchId,
            reason: 'pos_table_orders_payment_failed',
          );
        }
        rethrow;
      }

      // Best-effort table cleanup
      try {
        await PosService.cleanupTableIfEmpty(
          branchIds: widget.branchIds,
          tableId: widget.tableId,
        );
      } catch (_) {}

      final receiptOrderId = completedOrderId.isNotEmpty
          ? completedOrderId
          : (orders.isNotEmpty ? orders.first.id : '');
      if (receiptOrderId.isNotEmpty && rootNavContext.mounted) {
        unawaited(PrintingService.autoPrintReceiptAfterPayment(
          rootNavContext,
          orderId: receiptOrderId,
          showFeedback: false,
        ));
      }

      if (context.mounted) {
        _showSuccess('Payment collected successfully.');
        Navigator.pop(context);
      }
    });
  }

  Future<void> _recordPosAuditEvent({
    required String action,
    required String operationPrefix,
    required String branchId,
    required String authorizedBy,
    List<String> orderIds = const <String>[],
    Map<String, dynamic> extra = const <String, dynamic>{},
  }) async {
    try {
      final cleanBranch = branchId.trim();
      final opId =
          '${operationPrefix}_${DateTime.now().microsecondsSinceEpoch}';
      await FirebaseFirestore.instance.collection('pos_audit_events').add({
        'operationId': opId,
        'action': action,
        if (orderIds.isNotEmpty) 'orderIds': orderIds,
        if (orderIds.length == 1) 'orderId': orderIds.first,
        if (cleanBranch.isNotEmpty) 'branchId': cleanBranch,
        'branchIds': cleanBranch.isNotEmpty ? [cleanBranch] : <String>[],
        'authorizedBy': authorizedBy,
        'timestamp': FieldValue.serverTimestamp(),
        ...extra,
      });
    } catch (e) {
      debugPrint('⚠️ Failed to write POS audit event ($action): $e');
    }
  }

  // ── Complete Table ─────────────────────────────────────────────

  Future<void> _handleCompleteTable(BuildContext context) async {
    await _runGuarded('complete', () async {
      final posService = context.read<PosService>();

      final success = await posService.completeOrderWithDualCheck(
        tableId: widget.tableId,
        branchIds: widget.branchIds,
      );

      if (!success && context.mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20)),
            title: const Text('Cannot Complete'),
            content: const Text(
              'A table can only be freed when ALL orders are both SERVED and PAID.\n\n'
              'Please ensure the kitchen has served all items and payment is collected.',
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK')),
            ],
          ),
        );
        return;
      }

      if (context.mounted) {
        _showSuccess('Table completed and freed.');
        await _maybeOfferResolveSourceRequest(context);
        if (context.mounted) Navigator.pop(context);
      }
    });
  }

  // ── Cancel Order ───────────────────────────────────────────────

  Future<void> _handleCancelOrder(
    BuildContext context,
    String orderId,
    Map<String, dynamic> data,
  ) async {
    final status = AppConstants.normalizeStatus(
        data['status']?.toString() ?? AppConstants.statusPending);

    final isAdvancedStage = status == AppConstants.statusPrepared ||
        status == AppConstants.statusServed;
    final isPaidQrOrder = PosOrderLifecycle.isQrOrder(data) &&
        (PosOrderLifecycle.isPaymentCaptured(data) ||
            PosOrderLifecycle.paidAmountFromData(data) > 0.001);

    if (_isBusy || _isPromptingAction) return;
    _isPromptingAction = true;
    bool? confirmForce;
    String? reason;
    String? verifiedPin;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    try {
      // Warn/confirm before cancelling paid QR orders
      if (isPaidQrOrder) {
        final paidAmt = PosOrderLifecycle.paidAmountFromData(data);
        final confirmPaidQr = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.purple.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.qr_code_2_rounded,
                      color: Colors.purple),
                ),
                const SizedBox(width: 12),
                const Expanded(child: Text('Cancel Paid QR Order?')),
              ],
            ),
            content: Text(
              'This QR Table order already has captured payment'
              '${paidAmt > 0 ? ' (${AppConstants.currencySymbol}${paidAmt.toStringAsFixed(2)})' : ''}.\n\n'
              'Cancelling will NOT automatically refund the customer. Ensure you arrange any required refund separately.\n\n'
              'Are you sure you want to proceed?',
              style: const TextStyle(fontSize: 14, height: 1.4),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep Order'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('Proceed to Cancel'),
              ),
            ],
          ),
        );
        if (confirmPaidQr != true || !mounted) return;
      }

      // If order is already prepared or served, warn and require Manager Force Cancel
      if (isAdvancedStage) {
        confirmForce = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.warning_amber_rounded,
                      color: Colors.red),
                ),
                const SizedBox(width: 12),
                const Expanded(child: Text('Force Cancel Order?')),
              ],
            ),
            content: Text(
              'This order is already ${status.toUpperCase()}.\n\n'
              'Cancelling will write off prepared items and cancel the table ticket.\n'
              'Manager authorization is strictly required.',
              style: const TextStyle(fontSize: 14, height: 1.4),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep Order'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('Force Cancel'),
              ),
            ],
          ),
        );
        if (confirmForce != true || !mounted) return;
      }

      reason = await showDialog<String>(
        context: context,
        builder: (ctx) => CancellationReasonDialog(
          title: isAdvancedStage ? 'Force Cancel Reason' : 'Cancel Order?',
          confirmText: isAdvancedStage ? 'Force Cancel' : 'Yes, Cancel',
          cancelText: 'Keep Order',
          reasons: isAdvancedStage
              ? const [
                  'Food Quality / Spillage Issue',
                  'Customer Walked Out',
                  'Wrong Order Punched',
                  'Customer Dispute',
                  'Kitchen Waste Write-off',
                  'Other',
                ]
              : CancellationReasons.orderReasons,
        ),
      );

      if (reason == null || reason.trim().isEmpty || !mounted) return;

      // Anti-Theft Guard: Manager PIN authorization if not superadmin
      if (!userScope.isSuperAdmin) {
        final pin = await showForceClearPinDialog(
          context,
          tableName: widget.tableName,
          message: isAdvancedStage
              ? 'Manager authorization is strictly required to force cancel a ${status.toUpperCase()} order.'
              : 'Manager authorization is required to cancel this active table order.',
        );
        if (pin == null || !mounted) return;
        final branchId =
            widget.branchIds.isNotEmpty ? widget.branchIds.first : '';
        if (branchId.isEmpty) {
          _showError('Branch information is missing. Cannot verify PIN.');
          return;
        }
        try {
          await posService.verifyManagerPin(
            branchId: branchId,
            tableId: widget.tableId,
            userScope: userScope,
            managerPin: pin,
          );
          verifiedPin = pin;
        } catch (e) {
          if (mounted) {
            _showError(PosService.displayTableActionError(e));
          }
          return;
        }
        if (!mounted) return;
      }
    } finally {
      _isPromptingAction = false;
    }

    if (!mounted) return;
    final finalReason = reason;
    final rootNavContext = Navigator.of(context, rootNavigator: true).context;

    await _runGuarded('cancel_$orderId', () async {
      final effectiveReason = isAdvancedStage
          ? '[FORCE CANCEL] ${finalReason.trim()}'
          : finalReason.trim();

      await posService.cancelOrder(
        orderId: orderId,
        userScope: userScope,
        tableId: widget.tableId,
        branchIds: widget.branchIds,
        reason: effectiveReason,
        isManagerAuthorized: true,
        managerPin: verifiedPin,
      );

      final printConfig = PrinterConfigService.instance;
      if (printConfig.resolveKotTargetSlots().isNotEmpty &&
          (printConfig.autoPrintKotOnAccept ||
              printConfig.autoPrintKotOnPosSubmit)) {
        try {
          final cancelledDoc = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId)
              .get();
          if (cancelledDoc.exists && rootNavContext.mounted) {
            unawaited(PrintingService.printKOT(
              rootNavContext,
              cancelledDoc,
              ticketType: KotTicketType.cancel,
              changeReason: effectiveReason,
              forceReprint: true,
            ));
          }
        } catch (_) {}
      }

      // Audit Trail Logging
      final auditBranchId =
          widget.branchIds.isNotEmpty ? widget.branchIds.first : '';
      await _recordPosAuditEvent(
        action: isAdvancedStage ? 'order_force_cancelled' : 'order_cancelled',
        operationPrefix: 'audit_$orderId',
        branchId: auditBranchId,
        authorizedBy: userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : userScope.userIdentifier,
        orderIds: [orderId],
        extra: {
          'tableId': widget.tableId,
          'tableName': widget.tableName,
          'reason': effectiveReason,
        },
      );

      if (mounted) {
        _showSuccess(isAdvancedStage ? 'Order force-cancelled.' : 'Order cancelled.');
        // If this table has no remaining active orders, automatically dismiss the dialog
        try {
          final branchId =
              widget.branchIds.isNotEmpty ? widget.branchIds.first : '';
          final chunks = PosOrderQueryService.chunks(
            PosOrderQueryService.activeOperationalStatuses,
            10,
          );
          final snapshots = await Future.wait(
            chunks.map(
              (chunk) => FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .where('tableId', isEqualTo: widget.tableId)
                  .where('branchIds', arrayContains: branchId)
                  .where('status', whereIn: chunk)
                  .get(),
            ),
          );
          final docsById =
              <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
          for (final s in snapshots) {
            for (final d in s.docs) {
              docsById[d.id] = d;
            }
          }
          final otherActive = docsById.values.where((d) {
            if (d.id == orderId) return false;
            final data = d.data();
            return !PosOrderLifecycle.isCancelled(data) &&
                !PosOrderLifecycle.isCompleted(data);
          });
          if (!mounted) return;
          if (otherActive.isEmpty) {
            Navigator.of(context).pop();
          }
        } catch (_) {
          if (!mounted) return;
          Navigator.of(context).pop();
        }
      }
    });
  }

  // ── Remove Item ────────────────────────────────────────────────

  Future<void> _handleRemoveItem(
    BuildContext context,
    String orderId,
    int itemIndex,
    Map<String, dynamic> data, {
    String? lineId,
  }) async {
    final status = AppConstants.normalizeStatus(
        data['status']?.toString() ?? AppConstants.statusPending);

    if (status == AppConstants.statusPrepared ||
        status == AppConstants.statusServed ||
        status == AppConstants.statusPaid ||
        status == 'completed' ||
        status == AppConstants.statusDelivered ||
        status == AppConstants.statusCancelled) {
      _showBlockedAction(
        context,
        'Cannot remove items from an order that is already ${status.toUpperCase()}.',
      );
      return;
    }

    final rawItems = data['items'];
    final items = rawItems is List ? rawItems : [];
    if (items.length <= 1) {
      final cancelInstead = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('Cancel Order Instead?'),
          content: const Text(
              'Removing the last item will empty the order. Would you like to cancel the entire order instead?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel Action'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text('Cancel Order'),
            ),
          ],
        ),
      );
      if (cancelInstead == true && context.mounted) {
        await _handleCancelOrder(context, orderId, data);
      }
      return;
    }

    if (_isBusy || _isPromptingAction) return;
    _isPromptingAction = true;
    String? reason;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    try {
      // 1. Anti-Theft Guard: Mandatory Void Reason
      reason = await showDialog<String>(
        context: context,
        builder: (ctx) => const CancellationReasonDialog(
          title: 'Void Item Reason',
          confirmText: 'Confirm Void',
          cancelText: 'Keep Item',
          reasons: [
            'Customer Changed Mind',
            'Kitchen Spillage / Quality Issue',
            'Incorrect Item Punched',
            'Item Unavailable',
            'Order Delayed',
            'Other',
          ],
        ),
      );

      if (reason == null || reason.trim().isEmpty || !mounted) return;

      // 2. Anti-Theft Guard: Manager PIN authorization if not superadmin
      if (!userScope.isSuperAdmin) {
        final pin = await showForceClearPinDialog(
          context,
          tableName: widget.tableName,
          message:
              'Manager PIN is required to void items from an ongoing table order.',
        );
        if (pin == null || !mounted) return;
        final branchId =
            widget.branchIds.isNotEmpty ? widget.branchIds.first : '';
        if (branchId.isEmpty) {
          _showError('Branch information is missing. Cannot verify PIN.');
          return;
        }
        try {
          await posService.verifyManagerPin(
            branchId: branchId,
            tableId: widget.tableId,
            userScope: userScope,
            managerPin: pin,
          );
        } catch (e) {
          if (mounted) {
            _showError(PosService.displayTableActionError(e));
          }
          return;
        }
        if (!mounted) return;
      }
    } finally {
      _isPromptingAction = false;
    }

    if (!mounted) return;
    final finalReason = reason.trim();
    final rootNavContext = Navigator.of(context, rootNavigator: true).context;

    await _runGuarded('remove_${orderId}_${lineId ?? itemIndex}', () async {
      // Re-fetch the live order document and match by lineId (or attributes)
      // so we never void the wrong item if a concurrent removal/add-on shifted indices.
      final freshSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (!freshSnap.exists) {
        throw StateError('Order not found. Refresh the table.');
      }
      final freshData = freshSnap.data() ?? <String, dynamic>{};
      final rawFreshItems = freshData['items'];
      final freshItems = rawFreshItems is List ? rawFreshItems : const [];

      final originalTarget = (itemIndex >= 0 && itemIndex < items.length)
          ? items[itemIndex]
          : null;
      final originalMap = originalTarget is Map
          ? Map<String, dynamic>.from(originalTarget)
          : <String, dynamic>{};
      final targetLineId = (lineId ??
              originalMap['lineId'] ??
              originalMap['itemLineId'] ??
              originalMap['orderLineId'] ??
              originalMap['cartLineId'] ??
              '')
          .toString()
          .trim();

      int resolvedIndex = -1;
      if (targetLineId.isNotEmpty) {
        resolvedIndex = freshItems.indexWhere((entry) {
          if (entry is! Map) return false;
          final entryLineId = (entry['lineId'] ??
                  entry['itemLineId'] ??
                  entry['orderLineId'] ??
                  entry['cartLineId'] ??
                  '')
              .toString()
              .trim();
          return entryLineId == targetLineId;
        });
      }
      if (resolvedIndex == -1 && originalMap.isNotEmpty) {
        // Fallback match by name + quantity + price when legacy items lack lineId
        final targetName = (originalMap['name'] ?? '').toString().trim();
        final targetQty = originalMap['quantity'];
        final targetPrice = originalMap['price'];
        bool matches(dynamic entry) {
          if (entry is! Map) return false;
          return (entry['name'] ?? '').toString().trim() == targetName &&
              entry['quantity'] == targetQty &&
              entry['price'] == targetPrice &&
              !PosOrderLifecycle.isItemCancelled(entry);
        }

        if (itemIndex >= 0 &&
            itemIndex < freshItems.length &&
            matches(freshItems[itemIndex])) {
          resolvedIndex = itemIndex;
        } else {
          resolvedIndex = freshItems.indexWhere(matches);
        }
      }

      if (resolvedIndex == -1 || resolvedIndex >= freshItems.length) {
        throw StateError('That item was already removed. Refresh and try again.');
      }

      final itemToVoid = freshItems[resolvedIndex];
      await posService.removeItemFromOrder(
        orderId: orderId,
        itemIndex: resolvedIndex,
        userScope: userScope,
        branchIds: widget.branchIds,
        reason: finalReason,
      );

      final printConfig = PrinterConfigService.instance;
      if (printConfig.resolveKotTargetSlots().isNotEmpty &&
          (printConfig.autoPrintKotOnAccept ||
              printConfig.autoPrintKotOnPosSubmit)) {
        try {
          final updatedDoc = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId)
              .get();
          if (updatedDoc.exists && rootNavContext.mounted) {
            unawaited(PrintingService.printKOT(
              rootNavContext,
              updatedDoc,
              ticketType: KotTicketType.cancel,
              changeItems: [Map<String, dynamic>.from(itemToVoid)],
              changeReason: finalReason,
              forceReprint: true,
            ));
          }
        } catch (_) {}
      }

      // Audit Trail Logging
      final auditBranchId =
          widget.branchIds.isNotEmpty ? widget.branchIds.first : '';
      await _recordPosAuditEvent(
        action: 'item_voided',
        operationPrefix: 'audit_$orderId',
        branchId: auditBranchId,
        authorizedBy: userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : userScope.userIdentifier,
        orderIds: [orderId],
        extra: {
          'tableId': widget.tableId,
          'tableName': widget.tableName,
          'item': itemToVoid,
          'reason': finalReason,
        },
      );

      if (mounted) _showSuccess('Item voided.');
    });
  }

  // ── Shift Table ────────────────────────────────────────────────

  Future<void> _handleShiftTable(BuildContext context) async {
    if (widget.branchIds.isEmpty) {
      _showError('Branch ID is missing. Cannot shift table.');
      return;
    }

    final branchId = widget.branchIds.first;
    final userScope = context.read<UserScopeService>();

    Map<String, dynamic> tables;
    final busyTableIds = <String>{};
    try {
      tables = await ReservationService().getAvailableTables(branchId);
      final reqSnap = await FirebaseFirestore.instance
          .collection('qr_service_requests')
          .where('branchIds', arrayContains: branchId)
          .limit(100)
          .get();
      const openStatuses = {
        'pending',
        'acknowledged',
        'open',
        'in_progress',
      };
      for (final doc in reqSnap.docs) {
        final d = doc.data();
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        final tid = (d['tableId'] ?? '').toString().trim();
        if (tid.isNotEmpty && openStatuses.contains(status)) {
          busyTableIds.add(tid);
        }
      }
      final sesSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionQrSessions)
          .where('branchIds', arrayContains: branchId)
          .limit(100)
          .get();
      const activeSessionStatuses = {'open', 'ordering', 'waiting_payment'};
      for (final doc in sesSnap.docs) {
        final d = doc.data();
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        final tid = (d['tableId'] ?? '').toString().trim();
        if (tid.isNotEmpty && activeSessionStatuses.contains(status)) {
          busyTableIds.add(tid);
        }
      }
    } catch (e) {
      _showError('Failed to fetch floor tables: $e');
      return;
    }

    if (!mounted) return;

    final candidateTables = <Map<String, dynamic>>[];
    for (final entry in tables.entries) {
      if (entry.key == widget.tableId) continue;
      if (busyTableIds.contains(entry.key)) continue;
      final rawEntryVal = entry.value;
      final tData = rawEntryVal is Map<String, dynamic>
          ? Map<String, dynamic>.from(rawEntryVal)
          : (rawEntryVal is Map
              ? rawEntryVal.map((k, v) => MapEntry(k.toString(), v))
              : <String, dynamic>{});
      final tName =
          tData['name']?.toString() ?? tData['tableName']?.toString() ?? entry.key;
      final tStatus = (tData['status'] ?? 'available').toString().toLowerCase();
      final hasQrSession = tData['qrSessionActive'] == true;
      if (tStatus != 'available' || hasQrSession) continue;
      candidateTables.add({
        'id': entry.key,
        'name': tName,
        'status': tStatus,
        'capacity': tData['capacity'] ?? tData['seats'] ?? 4,
      });
    }

    if (candidateTables.isEmpty) {
      _showError('No other tables available in this branch to shift to.');
      return;
    }

    candidateTables
        .sort((a, b) => a['name'].toString().compareTo(b['name'].toString()));

    final selectedTarget = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) {
        final colors = ctx.appColors;
        return AlertDialog(
          backgroundColor: colors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.swap_horiz,
                    color: Colors.orange.shade700, size: 22),
              ),
              const SizedBox(width: 10),
              Text(
                'Shift Table ${widget.tableName}',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 360,
            height: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Select the destination table to move all active orders to:',
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView.separated(
                    itemCount: candidateTables.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (c, idx) {
                      final target = candidateTables[idx];
                      final isAvailable = target['status'] == 'available';
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: isAvailable
                              ? Colors.green.withValues(alpha: 0.15)
                              : Colors.amber.withValues(alpha: 0.15),
                          child: Icon(
                            Icons.table_restaurant,
                            color: isAvailable
                                ? Colors.green
                                : Colors.amber.shade800,
                            size: 18,
                          ),
                        ),
                        title: Text(
                          target['name'] as String,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'Capacity: ${target['capacity']} • Status: ${target['status'].toString().toUpperCase()}',
                          style: TextStyle(fontSize: 11, color: colors.textMuted),
                        ),
                        trailing:
                            Icon(Icons.chevron_right, color: colors.textMuted),
                        onTap: () => Navigator.pop(c, target),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );

    if (selectedTarget == null || !mounted) return;

    final targetId = selectedTarget['id'] as String;
    final targetName = selectedTarget['name'] as String;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Confirm Table Shift'),
        content: Text(
          'Are you sure you want to move all active orders from ${widget.tableName} to $targetName?',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade700,
              foregroundColor: Colors.white,
            ),
            child: const Text('Yes, Shift Table'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    await _runGuarded('shift_table', () async {
      final shifted = await PosFirestoreMutationService.instance.shiftTable(
        branchId: branchId,
        fromTableId: widget.tableId,
        toTableId: targetId,
        toTableName: targetName,
        actor: PosMutationActor.current(
          fallbackId: userScope.userIdentifier,
          role: userScope.role,
          branchIds: widget.branchIds.isNotEmpty
              ? widget.branchIds
              : userScope.branchIds,
          isManager: PosService.canApproveCancellation(userScope),
          isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
        ),
      );

      await _recordPosAuditEvent(
        action: 'table_shifted',
        operationPrefix: 'audit_shift_${widget.tableId}',
        branchId: branchId,
        authorizedBy: userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : userScope.userIdentifier,
        orderIds: shifted,
        extra: {
          'fromTableId': widget.tableId,
          'fromTableName': widget.tableName,
          'toTableId': targetId,
          'toTableName': targetName,
          'shiftedOrderCount': shifted.length,
          'shiftedOrderIds': shifted,
        },
      );

      if (mounted) {
        _showSuccess('Successfully moved ${shifted.length} order(s) to $targetName.');
        final pos = context.read<PosService>();
        await pos.loadTableContext(targetId, targetName, branchIds: [branchId]);
        if (mounted) {
          Navigator.pop(context);
        }
      }
    });
  }

  // ── Force Clear ────────────────────────────────────────────────

  Future<void> _handleForceClear(BuildContext context) async {
    // Bug 6 fix: guard against empty branchIds to prevent RangeError crash
    // on branchIds.first. Show a user-visible error instead of crashing.
    if (widget.branchIds.isEmpty) {
      _showError('Branch information is missing. Cannot force clear table.');
      return;
    }

    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();

    await _runGuarded('force_clear', () async {
      final result = await executeForceClearWithPrompts(
        context,
        posService: posService,
        userScope: userScope,
        branchId: widget.branchIds.first,
        tableId: widget.tableId,
        tableName: widget.tableName,
      );
      if (result == null) return;

      if (context.mounted) {
        _showSuccess(
          formatForceClearSummary(result, tableName: widget.tableName),
        );
        await _maybeOfferResolveSourceRequest(context);
        if (context.mounted) Navigator.pop(context);
      }
    });
  }

  // ── Blocked Action Dialog ──────────────────────────────────────

  void _showBlockedAction(BuildContext context, String message) {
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
              backgroundColor: Colors.deepPurple,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// Individual Order Card (stateless — parent handles all mutations)
// ═══════════════════════════════════════════════════════════════════
class _OrderCard extends StatelessWidget {
  final String orderId;
  final Map<String, dynamic> data;
  final bool isBusy;
  final String? busyAction;
  final VoidCallback onCancel;
  final VoidCallback onPrint;
  final void Function(int index, String? lineId) onRemoveItem;

  const _OrderCard({
    required this.orderId,
    required this.data,
    required this.isBusy,
    required this.busyAction,
    required this.onCancel,
    required this.onPrint,
    required this.onRemoveItem,
  });

  String get _status => AppConstants.normalizeStatus(
      data['status']?.toString() ?? AppConstants.statusPending);

  bool get _isCancelling => busyAction == 'cancel_$orderId';
  bool get _isRemoving =>
      busyAction != null && busyAction!.startsWith('remove_${orderId}_');

  @override
  Widget build(BuildContext context) {
    final orderNumber = OrderNumberHelper.formatShortFromOrder(
      data,
      orderId: orderId,
    );
    final rawItems = data['items'];
    final items = rawItems is List ? rawItems : [];
    final rawTotal = data['totalAmount'];
    final totalAmount = rawTotal is num ? rawTotal.toDouble() : (double.tryParse(rawTotal?.toString() ?? '') ?? 0.0);
    final timestamp = data['timestamp'] ?? data['createdAt'];

    return Stack(
      children: [
        Container(
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? Colors.white.withValues(alpha: 0.02)
                : Theme.of(context).cardColor,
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
              _buildCardHeader(context, orderNumber, timestamp),
              _buildItems(context, items),
              _buildCardFooter(context, totalAmount),
            ],
          ),
        ),
        if (_isCancelling || _isRemoving)
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Center(
                child: CircularProgressIndicator(
                    color: _isCancelling ? Colors.red : Colors.deepPurple),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCardHeader(
      BuildContext context, String orderNumber, dynamic timestamp) {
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

    final isQrOrder = PosOrderLifecycle.isQrOrder(data);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.04),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
      ),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                Text(
                  'Order #$orderNumber',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context)
                        .textTheme
                        .bodyLarge
                        ?.color
                        ?.withValues(alpha: 0.87),
                  ),
                ),
                if (isQrOrder)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.purple.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.purple, width: 0.6),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.qr_code_2_rounded,
                            size: 11, color: Colors.purple),
                        SizedBox(width: 2),
                        Text(
                          'QR',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: Colors.purple,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                _buildBadge(PosService.getOrderStatus(data)),
                _buildPaymentBadge(PosOrderLifecycle.paymentStatusFromData(data)),
                // Print button
                IconButton(
                  onPressed: isBusy ? null : onPrint,
                  icon: const Icon(Icons.print_outlined,
                      color: Colors.blueGrey, size: 20),
                  tooltip: 'Print Receipt',
                  constraints: const BoxConstraints(),
                  padding: EdgeInsets.zero,
                ),
                // Cancel button
                IconButton(
                  onPressed: isBusy ? null : onCancel,
                  icon: const Icon(Icons.cancel_outlined,
                      color: Colors.redAccent, size: 20),
                  tooltip: 'Cancel Order',
                  constraints: const BoxConstraints(),
                  padding: EdgeInsets.zero,
                ),
                if (timestamp != null ||
                    PosOrderLifecycle.lastActivityAt(data) != null)
                  _buildTimeBadge(timestamp),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeBadge(dynamic timestamp) {
    final orderTime = PosOrderLifecycle.lastActivityAt(data) ??
        PosOrderLifecycle.parseTimestamp(timestamp);
    if (orderTime == null) return const SizedBox.shrink();
    final elapsed = DateTime.now().difference(orderTime);
    final minutes = elapsed.inMinutes < 0 ? 0 : elapsed.inMinutes;
    final isStale = PosOrderLifecycle.isStaleOrder(data);
    final color = isStale
        ? Colors.deepOrange
        : minutes < 10
            ? Colors.green
            : minutes < 30
                ? Colors.orange
                : Colors.red;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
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
                    fontSize: 10, fontWeight: FontWeight.w700, color: color),
              ),
            ],
          ),
        ),
        if (isStale) ...[
          const SizedBox(width: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.deepOrange.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(6),
              border:
                  Border.all(color: Colors.deepOrange.withValues(alpha: 0.4)),
            ),
            child: const Text(
              'STALE',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                color: Colors.deepOrange,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildItems(BuildContext context, List<dynamic> items) {
    if (items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child:
            Text('No items', style: TextStyle(color: Colors.grey, fontSize: 12)),
      );
    }

    final isCompleted = PosOrderLifecycle.isCompleted(data);
    final rawCancelledItems = data['cancelledItems'];
    final cancelledList = rawCancelledItems is List
        ? rawCancelledItems.whereType<Map>().toList(growable: false)
        : const <Map>[];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...items.asMap().entries.map((entry) {
          final index = entry.key;
          final item = entry.value;
          final itemMap = item is Map ? Map<String, dynamic>.from(item) : <String, dynamic>{};
          final isCancelledItem = PosOrderLifecycle.isItemCancelled(itemMap);
          final lineId = (itemMap['lineId'] ??
                  itemMap['itemLineId'] ??
                  itemMap['orderLineId'] ??
                  itemMap['cartLineId'])
              ?.toString()
              .trim();
          final name = itemMap['name']?.toString() ?? 'Item';
          final rawQty = itemMap['quantity'];
          final int qty = rawQty is num ? rawQty.toInt() : (int.tryParse(rawQty?.toString() ?? '') ?? 1);
          final rawPrice = itemMap['price'];
          final double price = rawPrice is num ? rawPrice.toDouble() : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
          final rawTotal = itemMap['total'];
          final rawAddons = itemMap['addons'] ?? itemMap['addOns'] ?? itemMap['modifiers'] ?? itemMap['extras'];
          double addonTotal = 0;
          final List<String> addonLabels = [];
          if (rawAddons is Iterable) {
            for (final a in rawAddons) {
              if (a is Map) {
                final rawCount = a['count'] ?? a['quantity'] ?? a['qty'] ?? 1;
                final count = (rawCount is num)
                    ? rawCount.toInt()
                    : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
                final uPrice = ((a['price'] ?? a['amount'] ?? a['variantprice']) as num?)?.toDouble() ?? 0.0;
                final tPrice = ((a['totalPrice']) as num?)?.toDouble() ?? (uPrice * count);
                final aName = (a['name'] ?? a['title'] ?? '').toString();
                addonTotal += tPrice;
                final prefix = count > 1 ? '${count}x ' : '';
                if (aName.isNotEmpty) addonLabels.add('$prefix$aName');
              }
            }
          }
          final double lineTotal = rawTotal is num
              ? rawTotal.toDouble()
              : (price + addonTotal) * qty;
          final isCrossedOut = isCompleted || isCancelledItem;

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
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
                            color: isCancelledItem
                                ? Colors.red.shade300
                                : Colors.grey[700],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                decoration: isCrossedOut
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                                color: isCrossedOut ? Colors.grey : null,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (isCancelledItem) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: Colors.red.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'VOID',
                                style: TextStyle(
                                  fontSize: 8,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.red,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Text(
                      '${AppConstants.currencySymbol}${lineTotal.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        decoration: isCancelledItem
                            ? TextDecoration.lineThrough
                            : TextDecoration.none,
                        color: isCancelledItem ? Colors.grey[400] : Colors.grey[600],
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      onPressed: (isBusy || isCompleted || isCancelledItem)
                          ? null
                          : () => onRemoveItem(
                                index,
                                (lineId != null && lineId.isNotEmpty)
                                    ? lineId
                                    : null,
                              ),
                      icon: Icon(Icons.delete_outline,
                          size: 16,
                          color: (isBusy || isCompleted || isCancelledItem)
                              ? Colors.grey[300]
                              : Colors.redAccent),
                      tooltip: isCancelledItem
                          ? 'Item already voided'
                          : isCompleted
                              ? 'Cannot remove completed item'
                              : 'Remove Item',
                      constraints: const BoxConstraints(),
                      padding: const EdgeInsets.all(4),
                    ),
                  ],
                ),
                if (addonLabels.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 30, top: 1, bottom: 2),
                    child: Text(
                      '+ ${addonLabels.join(', ')}',
                      style: const TextStyle(
                        fontSize: 10,
                        color: Color(0xFF8AB4F8),
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          );
        }),
          if (cancelledList.isNotEmpty) ...[
            const Divider(height: 12),
            Text(
              'Voided / Cancelled Items',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: Colors.red.shade400,
              ),
            ),
            const SizedBox(height: 4),
            ...cancelledList.map((rawCancelled) {
              final cMap = Map<String, dynamic>.from(rawCancelled);
              final cName = cMap['name']?.toString() ?? 'Item';
              final cQty = cMap['quantity'] is num
                  ? (cMap['quantity'] as num).toInt()
                  : (int.tryParse(cMap['quantity']?.toString() ?? '') ?? 1);
              final cReason = cMap['reason']?.toString().trim() ?? '';
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 1.5),
                child: Row(
                  children: [
                    Text(
                      '${cQty}x',
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.red.shade300,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        cReason.isNotEmpty ? '$cName — $cReason' : cName,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.grey,
                          decoration: TextDecoration.lineThrough,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildBadge(String status) {
    final s = AppConstants.normalizeStatus(status);
    Color statusColor;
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
        statusColor = Colors.deepPurple;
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
    final isPaid = status == PosOrderLifecycle.paymentPaid;
    final isPartial = status == PosOrderLifecycle.paymentPartial;
    final color = isPaid
        ? Colors.green
        : isPartial
            ? Colors.amber.shade800
            : Colors.red;
    final label = isPaid
        ? 'PAID'
        : isPartial
            ? 'PARTIAL'
            : 'UNPAID';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color, width: 0.5),
      ),
      child: Text(
        label,
        style:
            TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: color),
      ),
    );
  }

  Widget _buildCardFooter(BuildContext context, double totalAmount) {
    final paidAmount = PosOrderLifecycle.paidAmountFromData(data);
    final dueAmount = (totalAmount - paidAmount).clamp(0.0, double.infinity);
    final isPartial = paidAmount > 0.001 && dueAmount > 0.01;
    final normalized =
        AppConstants.normalizeStatus(data['status']?.toString() ?? '');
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
        borderRadius:
            const BorderRadius.vertical(bottom: Radius.circular(14)),
        border:
            Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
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
                      ?.withValues(alpha: 0.87),
                ),
              ),
              if (isPartial)
                Text(
                  'Paid ${AppConstants.currencySymbol}${paidAmount.toStringAsFixed(2)} · Due ${AppConstants.currencySymbol}${dueAmount.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.amber.shade800,
                  ),
                ),
            ],
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border:
                  Border.all(color: statusColor.withValues(alpha: 0.3)),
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
}

// ═══════════════════════════════════════════════════════════════════
// Reusable mini spinner
// ═══════════════════════════════════════════════════════════════════
class _MiniSpinner extends StatelessWidget {
  final Color? color;
  const _MiniSpinner({this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(
        strokeWidth: 2.2,
        valueColor: AlwaysStoppedAnimation<Color>(
            color ?? Theme.of(context).colorScheme.primary),
      ),
    );
  }
}
