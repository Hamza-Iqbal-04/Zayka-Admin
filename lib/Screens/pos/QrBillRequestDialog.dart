import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/PrintingService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/core/critical_modal_service.dart';
import '../../services/pos/pos_models.dart';
import '../../services/pos/pos_order_lifecycle.dart';
import '../../services/pos/pos_service.dart';
import '../../services/qr/qr_token_service.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import 'pos_payment_dialog.dart';

enum _QrBillFlowState {
  loading,
  recording,
  syncing,
  success,
  noPayable,
  handled,
  error,
}

class QrBillRequestDialog extends StatefulWidget {
  final String tableId;
  final String tableName;
  final List<String> branchIds;
  final String sourceRequestId;
  final Map<String, dynamic> requestData;

  const QrBillRequestDialog({
    super.key,
    required this.tableId,
    required this.tableName,
    required this.branchIds,
    required this.sourceRequestId,
    this.requestData = const <String, dynamic>{},
  });

  @override
  State<QrBillRequestDialog> createState() => _QrBillRequestDialogState();
}

class _QrBillRequestDialogState extends State<QrBillRequestDialog> {
  static const _currencyEpsilon = 0.001;

  Future<_QrBillSnapshot>? _billFuture;
  Route<dynamic>? _dialogRoute;
  PosService? _posService;
  UserScopeService? _userScope;
  _QrBillFlowState _state = _QrBillFlowState.loading;
  String? _message;
  _QrBillSuccess? _success;
  List<String> _pendingSettlementOrderIds = const [];
  List<String> _pendingReceiptOrderIds = const [];
  final Set<String> _expandedOrderIds = <String>{};
  String? _effectiveTableId;
  String? _effectiveTableName;
  PosPayment? _pendingPayment;
  double _pendingPaymentAmount = 0;
  int _pendingPaymentOrderCount = 0;
  final WalletPosPaymentSettlement _walletSettlement =
      WalletPosPaymentSettlement();
  bool _paymentDialogOpen = false;
  bool _postPaymentCheckBusy = false;
  bool _requestOpenAcknowledged = false;

  String get _tableId => (_effectiveTableId ?? widget.tableId).trim();
  String get _tableName {
    final name = (_effectiveTableName ?? widget.tableName).trim();
    return name.isEmpty ? _tableId : name;
  }

  String get _primaryBranchId => widget.branchIds
      .map((id) => id.trim())
      .firstWhere((id) => id.isNotEmpty, orElse: () => '');

  DateTime? get _requestedAt {
    final raw =
        widget.requestData['createdAt'] ?? widget.requestData['createdAtMs'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is num) return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    return null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dialogRoute ??= ModalRoute.of(context);
    _posService ??= context.read<PosService>();
    _userScope ??= context.read<UserScopeService>();
    _billFuture ??= _loadBill();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final canDismiss =
        _state != _QrBillFlowState.recording && !_postPaymentCheckBusy;
    return PopScope(
      canPop: canDismiss,
      child: Dialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 640,
            maxHeight: MediaQuery.sizeOf(context).height * 0.86,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: _buildBody(context),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_state == _QrBillFlowState.recording) {
      return _buildBlockingState(
        context,
        icon: Icons.payments_rounded,
        title: 'Recording payment',
        message: 'Please wait while the payment is written to the table bill.',
        showSpinner: true,
      );
    }
    if (_state == _QrBillFlowState.syncing) {
      return _buildSyncingState(context);
    }
    if (_state == _QrBillFlowState.success && _success != null) {
      return _buildSuccessState(context, _success!);
    }
    if (_state == _QrBillFlowState.handled) {
      return _buildTerminalNotice(
        context,
        icon: Icons.task_alt_rounded,
        title: 'Request already handled',
        message: _message ??
            'This bill request was handled by another staff member.',
        actionLabel: 'Close',
        onAction: _closeOwnDialog,
      );
    }
    if (_state == _QrBillFlowState.error) {
      return _buildTerminalNotice(
        context,
        icon: Icons.error_outline_rounded,
        title: 'Could not open bill',
        message: _message ?? 'Refresh the floor plan and try again.',
        actionLabel: 'Retry',
        onAction: _reloadBill,
        secondaryLabel: 'Close',
        onSecondary: _closeOwnDialog,
      );
    }

    return FutureBuilder<_QrBillSnapshot>(
      future: _billFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return _buildBlockingState(
            context,
            icon: Icons.receipt_long_rounded,
            title: 'Loading bill',
            message: 'Checking the latest payable orders for this table.',
            showSpinner: true,
          );
        }
        if (snapshot.hasError) {
          debugPrint('QR bill load failed: ${snapshot.error}');
          final error = snapshot.error;
          if (error is QrRequestAlreadyHandledException) {
            return _buildTerminalNotice(
              context,
              icon: Icons.task_alt_rounded,
              title: 'Request already handled',
              message: 'Already handled by ${error.handledBy}.',
              actionLabel: 'Close',
              onAction: _closeOwnDialog,
            );
          }
          return _buildTerminalNotice(
            context,
            icon: Icons.cloud_off_rounded,
            title: 'Could not refresh bill',
            message: _friendlyErrorMessage(
              error,
              fallback: 'Please check the connection and try again.',
            ),
            actionLabel: 'Retry',
            onAction: _reloadBill,
            secondaryLabel: 'Close',
            onSecondary: _closeOwnDialog,
          );
        }

        final bill = snapshot.data;
        if (bill == null) {
          return _buildBlockingState(
            context,
            icon: Icons.receipt_long_rounded,
            title: 'Loading bill',
            message: 'Checking the latest payable orders for this table.',
            showSpinner: true,
          );
        }
        if (!bill.hasPayableOrders) {
          return _buildNoPayableState(context, bill);
        }
        return _buildReviewState(context, bill);
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final requestedAt = _requestedAt;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 14, 14),
      color: colors.primary.withValues(alpha: 0.06),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.receipt_long_rounded, color: colors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _tableName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w900,
                              color: colors.onSurface,
                            ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _miniPill(
                      context,
                      'QR BILL',
                      Icons.qr_code_rounded,
                      colors.primary,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  requestedAt == null
                      ? 'Customer requested the bill'
                      : 'Requested ${_relativeAge(requestedAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _state == _QrBillFlowState.recording ||
                    _postPaymentCheckBusy
                ? null
                : _closeOwnDialog,
            icon: const Icon(Icons.close_rounded),
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  Widget _buildReviewState(BuildContext context, _QrBillSnapshot bill) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildHeader(context),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            children: [
              _buildBillSummary(context, bill),
              const SizedBox(height: 14),
              ...bill.orders.map((order) => _buildOrderCard(context, order)),
            ],
          ),
        ),
        _buildFooter(context, bill),
      ],
    );
  }

  Widget _buildBillSummary(BuildContext context, _QrBillSnapshot bill) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (bill.customerName != null || bill.coverCount != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.primary.withValues(alpha: 0.2)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (bill.customerName != null) ...[
                    Icon(Icons.person_outline_rounded, size: 16, color: colors.primary),
                    const SizedBox(width: 6),
                    Text(
                      bill.customerName!,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.primary,
                      ),
                    ),
                  ],
                  if (bill.customerName != null && bill.coverCount != null)
                    const SizedBox(width: 14),
                  if (bill.coverCount != null) ...[
                    Icon(Icons.people_outline_rounded, size: 16, color: colors.primary),
                    const SizedBox(width: 6),
                    Text(
                      '${bill.coverCount} ${bill.coverCount == 1 ? "guest" : "guests"}',
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: colors.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: _summaryTile(
                context,
                label: 'Outstanding',
                value: _money(bill.totalDue),
                icon: Icons.payments_rounded,
                color: Colors.green,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _summaryTile(
                context,
                label: 'Payable orders',
                value: bill.payableOrders.length.toString(),
                icon: Icons.fact_check_rounded,
                color: colors.primary,
              ),
            ),
          ],
        ),
        if (bill.subtotal > _currencyEpsilon ||
            bill.discount > _currencyEpsilon ||
            bill.tax > _currencyEpsilon ||
            bill.serviceCharge > _currencyEpsilon ||
            bill.paidAmount > _currencyEpsilon) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              children: [
                if (bill.subtotal > _currencyEpsilon)
                  _summaryRow(context, 'Subtotal', _money(bill.subtotal)),
                if (bill.discount > _currencyEpsilon)
                  _summaryRow(
                    context,
                    'Discount',
                    '-${_money(bill.discount)}',
                    valueColor: Colors.green.shade700,
                  ),
                if (bill.tax > _currencyEpsilon)
                  _summaryRow(context, 'Tax', _money(bill.tax)),
                if (bill.serviceCharge > _currencyEpsilon)
                  _summaryRow(
                    context,
                    'Service charge',
                    _money(bill.serviceCharge),
                  ),
                if (bill.paidAmount > _currencyEpsilon)
                  _summaryRow(
                    context,
                    'Paid',
                    '-${_money(bill.paidAmount)}',
                    valueColor: Colors.green.shade700,
                  ),
                const Divider(height: 16),
                _summaryRow(
                  context,
                  'Total due',
                  _money(bill.totalDue),
                  emphasized: true,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _summaryRow(
    BuildContext context,
    String label,
    String value, {
    Color? valueColor,
    bool emphasized = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: emphasized ? colors.onSurface : colors.onSurfaceVariant,
                  fontWeight: emphasized ? FontWeight.w800 : FontWeight.w600,
                ),
          ),
          const Spacer(),
          Text(
            value,
            style: (emphasized
                    ? Theme.of(context).textTheme.titleSmall
                    : Theme.of(context).textTheme.bodySmall)
                ?.copyWith(
              color: valueColor ?? colors.onSurface,
              fontWeight: emphasized ? FontWeight.w900 : FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryTile(
    BuildContext context, {
    required String label,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 84),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 19),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w900,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderCard(BuildContext context, _QrBillOrder order) {
    final colors = Theme.of(context).colorScheme;
    final isPartial = order.isPartial;
    final statusColor = order.isPaid
        ? Colors.green
        : isPartial
            ? Colors.orange.shade700
            : order.outstanding > _currencyEpsilon
                ? Colors.redAccent
                : Colors.blueAccent;
    final paymentLabel = order.isPaid
        ? 'PAID'
        : isPartial
            ? 'PARTIAL'
            : 'UNPAID';
    final isExpanded = _expandedOrderIds.contains(order.document.id);
    const collapsedItemCount = 5;
    final hasOverflow = order.items.length > collapsedItemCount;
    final visibleItems = isExpanded || !hasOverflow
        ? order.items
        : order.items.take(collapsedItemCount).toList(growable: false);
    final hiddenCount = order.items.length - collapsedItemCount;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
        border:
            Border.all(color: colors.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    order.orderLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w900,
                          color: colors.onSurface,
                        ),
                  ),
                ),
                _miniPill(context, order.statusLabel, null, Colors.orange),
                const SizedBox(width: 6),
                _miniPill(
                  context,
                  paymentLabel,
                  null,
                  statusColor,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
            child: Column(
              children: order.items.isEmpty
                  ? [
                      Text(
                        'No item details available',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                      ),
                    ]
                  : [
                      ...visibleItems.map((item) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.surface,
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Text(
                                  '${item.quantity}x',
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                              Text(
                                _money(item.total),
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        );
                      }),
                      if (hasOverflow)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              minimumSize: const Size(0, 30),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              setState(() {
                                if (isExpanded) {
                                  _expandedOrderIds.remove(order.document.id);
                                } else {
                                  _expandedOrderIds.add(order.document.id);
                                }
                              });
                            },
                            icon: Icon(
                              isExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: 16,
                            ),
                            label: Text(
                              isExpanded
                                  ? 'Show less'
                                  : '+$hiddenCount more item${hiddenCount == 1 ? '' : 's'}',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                        ),
                    ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Column(
              children: [
                if (isPartial) ...[
                  Row(
                    children: [
                      Text(
                        'Paid',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                      ),
                      const Spacer(),
                      Text(
                        _money(order.paidAmount),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Colors.green.shade700,
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                ],
                Row(
                  children: [
                    Text(
                      isPartial ? 'Remaining' : 'Outstanding',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                    ),
                    const Spacer(),
                    Text(
                      _money(order.outstanding),
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            color: statusColor,
                            fontWeight: FontWeight.w900,
                          ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context, _QrBillSnapshot bill) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 470;
          final printButton = SizedBox(
            height: 48,
            child: OutlinedButton.icon(
              onPressed: bill.orders.isEmpty
                  ? null
                  : () => _printAllOrders(context, bill),
              icon: const Icon(Icons.print_rounded, size: 18),
              label: const Text('Print'),
            ),
          );
          final payButton = SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _paymentDialogOpen || _postPaymentCheckBusy
                  ? null
                  : () => _collectPayment(bill),
              icon: const Icon(Icons.payments_rounded, size: 18),
              label: Text('Collect ${_money(bill.totalDue)}'),
            ),
          );
          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                printButton,
                const SizedBox(height: 10),
                payButton,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: printButton),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: payButton),
            ],
          );
        },
      ),
    );
  }

  Widget _buildNoPayableState(BuildContext context, _QrBillSnapshot bill) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildHeader(context),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 34, 28, 30),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.check_circle_rounded,
                  color: Colors.green, size: 58),
              const SizedBox(height: 16),
              Text(
                'No payment due',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
              ),
              const SizedBox(height: 8),
              Text(
                bill.orders.isEmpty
                    ? 'There are no active payable orders for this table.'
                    : 'All current active orders are already paid or not billable.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _reloadBill,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Refresh'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _closeOwnDialog,
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSuccessState(BuildContext context, _QrBillSuccess success) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 34, 30, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 78,
            height: 78,
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_circle_rounded,
              color: Colors.green,
              size: 52,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Payment collected',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w900,
                  color: colors.onSurface,
                ),
          ),
          const SizedBox(height: 8),
          Text(
            success.message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: _summaryTile(
                  context,
                  label: 'Paid',
                  value: _money(success.amount),
                  icon: Icons.payments_rounded,
                  color: Colors.green,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _summaryTile(
                  context,
                  label: 'Orders',
                  value: success.orderCount.toString(),
                  icon: Icons.receipt_long_rounded,
                  color: colors.primary,
                ),
              ),
            ],
          ),
          if (success.warning != null) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: Colors.orange.withValues(alpha: 0.24)),
              ),
              child: Text(
                success.warning!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.orange.shade800,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _closeOwnDialog,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _buildSyncingState(BuildContext context) {
    return _buildTerminalNotice(
      context,
      icon: Icons.sync_problem_rounded,
      title: 'Payment is still syncing',
      message:
          'The payment was submitted, but the table has not confirmed it yet. Check again in a moment.',
      actionLabel: _postPaymentCheckBusy ? 'Checking...' : 'Check Again',
      onAction: _postPaymentCheckBusy ? null : _checkPendingPaymentAndFinalize,
      secondaryLabel: 'Close',
      onSecondary: _closeOwnDialog,
    );
  }

  Widget _buildBlockingState(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
    required bool showSpinner,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 46, horizontal: 30),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSpinner)
            const SizedBox(
              width: 54,
              height: 54,
              child: CircularProgressIndicator(strokeWidth: 3),
            )
          else
            Icon(icon, size: 54, color: colors.primary),
          const SizedBox(height: 20),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w900,
                  color: colors.onSurface,
                ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildTerminalNotice(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
    required String actionLabel,
    required VoidCallback? onAction,
    String? secondaryLabel,
    VoidCallback? onSecondary,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 34, 30, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: colors.primary, size: 56),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              if (secondaryLabel != null)
                OutlinedButton(
                  onPressed: onSecondary,
                  child: Text(secondaryLabel),
                ),
              FilledButton(
                onPressed: onAction,
                child: Text(actionLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniPill(
    BuildContext context,
    String label,
    IconData? icon,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _printAllOrders(
    BuildContext context,
    _QrBillSnapshot bill,
  ) async {
    final docsToPrint = bill.payableOrders.isNotEmpty
        ? bill.payableOrders
        : bill.orders.map((order) => order.document).toList(growable: false);
    for (final doc in docsToPrint) {
      if (!context.mounted) return;
      await PrintingService.printReceipt(context, doc);
    }
  }

  Future<_QrBillSnapshot> _loadBill() async {
    final pos = _posService;
    if (pos == null) {
      throw StateError('POS service is not ready.');
    }
    if (_primaryBranchId.isEmpty || widget.tableId.trim().isEmpty) {
      throw StateError('This QR request is missing branch or table details.');
    }

    await _acknowledgeOpenBillRequest();

    // Fetch qr_session first so post-transfer tableId/tableName are honored.
    final sessionId = (widget.requestData['sessionId'] ?? '').toString().trim();
    Map<String, dynamic>? sessionData;
    if (sessionId.isNotEmpty) {
      try {
        final sessionSnap = await FirebaseFirestore.instance
            .collection('qr_sessions')
            .doc(sessionId)
            .get();
        sessionData = sessionSnap.data();
      } catch (e) {
        debugPrint('Could not fetch qr_session for bill header: $e');
      }
    }

    final sessionTableId = sessionData?['tableId']?.toString().trim() ?? '';
    final sessionTableName = sessionData?['tableName']?.toString().trim() ?? '';
    final effectiveTableId =
        sessionTableId.isNotEmpty ? sessionTableId : widget.tableId.trim();
    final effectiveTableName =
        sessionTableName.isNotEmpty ? sessionTableName : widget.tableName.trim();
    _effectiveTableId = effectiveTableId;
    if (effectiveTableName.isNotEmpty) {
      _effectiveTableName = effectiveTableName;
    }

    final docs = await pos.fetchActiveDineInOrdersForTable(
      tableId: effectiveTableId,
      branchIds: widget.branchIds,
    );
    final orders = docs
        .map((doc) => _QrBillOrder.fromDocument(doc))
        .where((order) => !order.isTerminalCancelled)
        .toList(growable: false);
    final payableDocs = docs.where(_isPayableOrderDoc).toList(growable: false);
    final payableIds = payableDocs.map((doc) => doc.id).toSet();
    final payableModels = orders
        .where((order) => payableIds.contains(order.document.id))
        .toList(growable: false);
    final totalDue = payableDocs.fold<double>(
      0,
      (total, doc) => total + PosService.getOutstandingAmount(_docData(doc)),
    );
    final subtotal = payableModels.fold<double>(
      0,
      (total, order) => total + order.subtotal,
    );
    final discount = payableModels.fold<double>(
      0,
      (total, order) => total + order.discount,
    );
    final tax = payableModels.fold<double>(
      0,
      (total, order) => total + order.taxAmount,
    );
    final serviceCharge = payableModels.fold<double>(
      0,
      (total, order) => total + order.serviceCharge,
    );
    final paidAmount = payableModels.fold<double>(
      0,
      (total, order) => total + order.paidAmount,
    );

    final rawCustomerName =
        (sessionData?['customerName'] ?? sessionData?['customer']?['name'])
            ?.toString()
            .trim();
    final rawCoverCount = sessionData?['coverCount'];
    final coverCount = rawCoverCount is int
        ? rawCoverCount
        : int.tryParse(rawCoverCount?.toString() ?? '');

    return _QrBillSnapshot(
      orders: orders,
      payableOrders: payableDocs,
      totalDue: _roundMoney(totalDue),
      subtotal: _roundMoney(subtotal),
      discount: _roundMoney(discount),
      tax: _roundMoney(tax),
      serviceCharge: _roundMoney(serviceCharge),
      paidAmount: _roundMoney(paidAmount),
      customerName: (rawCustomerName != null && rawCustomerName.isNotEmpty)
          ? rawCustomerName
          : null,
      coverCount: coverCount,
    );
  }

  Future<void> _acknowledgeOpenBillRequest() async {
    if (_requestOpenAcknowledged) return;
    final requestId = widget.sourceRequestId.trim();
    if (requestId.isEmpty) return;
    _requestOpenAcknowledged = true;
    try {
      await QrTokenService().openServiceRequestTable(requestId: requestId);
    } catch (e) {
      debugPrint('Non-fatal: QrBillRequestDialog open acknowledgement: $e');
    }
  }

  void _reloadBill() {
    if (!mounted) return;
    setState(() {
      _state = _QrBillFlowState.loading;
      _message = null;
      _billFuture = _loadBill();
    });
  }

  Future<void> _collectPayment(_QrBillSnapshot bill) async {
    if (_paymentDialogOpen || _postPaymentCheckBusy) return;
    final pos = _posService;
    final userScope = _userScope;
    if (pos == null || userScope == null) return;

    if (pos.cartItems.isNotEmpty) {
      showAppErrorDialog(
        context,
        Exception(
          'Clear the current POS cart before collecting this QR bill.',
        ),
      );
      return;
    }

    try {
      await _ensureRequestStillActionable();
    } on QrRequestAlreadyHandledException catch (e) {
      if (!mounted) return;
      setState(() {
        _state = _QrBillFlowState.handled;
        _message = 'Already handled by ${e.handledBy}.';
      });
      return;
    } catch (e) {
      debugPrint('QR request action check (non-fatal): $e');
    }
    if (!mounted) return;

    CriticalModalLease? lease;
    PosPayment? paymentForRelease;
    var paymentWriteAccepted = false;
    try {
      setState(() => _paymentDialogOpen = true);
      lease =
          context.read<CriticalModalService>().acquire('qr_bill_payment_flow');
      final payment = await showDialog<PosPayment>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: pos),
            ChangeNotifierProvider.value(value: userScope),
          ],
          child: PosPaymentDialog(
            totalAmount: 0.0,
            existingTableTotal: bill.totalDue,
            existingOrders: bill.payableOrders,
            branchIds: widget.branchIds,
            useExplicitOrdersOnly: true,
            onPaymentComplete: (_) {},
            returnPaymentOnly: true,
          ),
        ),
      );
      if (!mounted || payment == null) return;
      paymentForRelease = payment;

      setState(() {
        _state = _QrBillFlowState.recording;
        _paymentDialogOpen = false;
      });

      final freshBill = await _loadBill();
      if (!freshBill.hasPayableOrders) {
        _walletSettlement.releasePaymentEventually(
          payment: payment,
          branchId: _primaryBranchId,
          reason: 'qr_bill_no_payable_orders',
        );
        paymentForRelease = null;
        if (!mounted) return;
        setState(() {
          _state = _QrBillFlowState.noPayable;
          _billFuture = Future.value(freshBill);
        });
        return;
      }
      if ((freshBill.totalDue - payment.appliedAmount).abs() > 0.01) {
        _walletSettlement.releasePaymentEventually(
          payment: payment,
          branchId: _primaryBranchId,
          reason: 'qr_bill_total_changed',
        );
        paymentForRelease = null;
        if (!mounted) return;
        setState(() {
          _state = _QrBillFlowState.loading;
          _billFuture = Future.value(freshBill);
        });
        /* snackbar suppressed in POS */
        return;
      }

      _pendingSettlementOrderIds =
          freshBill.payableOrders.map((doc) => doc.id).toList(growable: false);
      _pendingReceiptOrderIds =
          List<String>.from(_pendingSettlementOrderIds, growable: false);
      _pendingPayment = payment;
      _pendingPaymentAmount = payment.appliedAmount;
      _pendingPaymentOrderCount = freshBill.payableOrders.length;

      // Note: PosService.submitOrderWithPayment triggers
      // PrinterConfigService.instance.kickCashDrawerForPayment (and logs the
      // cash_payment drawer event) for cash tenders once the write succeeds.
      await pos.submitOrderWithPayment(
        userScope: userScope,
        branchIds: widget.branchIds,
        payment: payment,
        existingOrders: freshBill.payableOrders,
        useExplicitOrdersOnly: true,
      );
      paymentWriteAccepted = true;

      final settled =
          await _waitForPaymentSettlement(_pendingSettlementOrderIds);
      if (!mounted) return;
      if (!settled) {
        setState(() => _state = _QrBillFlowState.syncing);
        return;
      }
      _walletSettlement.capturePaymentEventually(
        payment: payment,
        branchId: _primaryBranchId,
        orderIds: _pendingSettlementOrderIds,
        source: 'qr_bill',
      );
      paymentForRelease = null;
      await _finalizeAfterSettledPayment(
        amount: payment.appliedAmount,
        orderCount: freshBill.payableOrders.length,
      );
    } catch (e) {
      if (paymentForRelease != null && !paymentWriteAccepted) {
        _walletSettlement.releasePaymentEventually(
          payment: paymentForRelease,
          branchId: _primaryBranchId,
          reason: 'qr_bill_payment_failed',
        );
      }
      debugPrint('QR bill payment failed: $e');
      if (mounted) {
        setState(() {
          _state = _QrBillFlowState.error;
          _message = _friendlyErrorMessage(
            e,
            fallback:
                'Payment could not be completed. Please check the bill and try again.',
          );
        });
      }
    } finally {
      if (mounted) {
        setState(() => _paymentDialogOpen = false);
      }
      if (_state != _QrBillFlowState.success) {
        lease?.release();
      } else {
        Future<void>.delayed(const Duration(milliseconds: 650), () {
          lease?.release();
        });
      }
    }
  }

  Future<void> _checkPendingPaymentAndFinalize() async {
    if (_postPaymentCheckBusy || _pendingSettlementOrderIds.isEmpty) return;
    setState(() => _postPaymentCheckBusy = true);
    try {
      final settled =
          await _waitForPaymentSettlement(_pendingSettlementOrderIds);
      if (!mounted) return;
      if (!settled) {
        setState(() => _postPaymentCheckBusy = false);
        return;
      }
      final pendingPayment = _pendingPayment;
      if (pendingPayment != null) {
        _walletSettlement.capturePaymentEventually(
          payment: pendingPayment,
          branchId: _primaryBranchId,
          orderIds: _pendingSettlementOrderIds,
          source: 'qr_bill_retry',
        );
      }
      await _finalizeAfterSettledPayment(
        amount: _pendingPayment?.appliedAmount ?? _pendingPaymentAmount,
        orderCount: _pendingPaymentOrderCount,
      );
    } catch (e) {
      debugPrint('QR bill settlement check failed: $e');
      if (mounted) setState(() => _postPaymentCheckBusy = false);
    }
  }

  Future<void> _finalizeAfterSettledPayment({
    required double amount,
    required int orderCount,
  }) async {
    if (!mounted) return;
    final receiptOrderIds =
        List<String>.from(_pendingReceiptOrderIds, growable: false);
    final rootNavContext = Navigator.of(context, rootNavigator: true).context;
    setState(() {
      _state = _QrBillFlowState.success;
      _postPaymentCheckBusy = false;
      _success = _QrBillSuccess(
        amount: amount,
        orderCount: orderCount,
        message: 'Payment collected. Closing the customer QR session.',
        warning: 'QR customer sync is finishing in the background.',
      );
      _pendingSettlementOrderIds = const [];
      _pendingReceiptOrderIds = const [];
      _pendingPayment = null;
    });
    if (receiptOrderIds.isNotEmpty && rootNavContext.mounted) {
      unawaited(_autoPrintAllReceipts(rootNavContext, receiptOrderIds));
    }
    unawaited(_syncQrRequestAndSessionAfterSuccess(
      amount: amount,
      orderCount: orderCount,
    ));
  }

  Future<void> _autoPrintAllReceipts(
    BuildContext rootNavContext,
    List<String> orderIds,
  ) async {
    for (final orderId in orderIds) {
      if (orderId.trim().isEmpty || !rootNavContext.mounted) return;
      await PrintingService.autoPrintReceiptAfterPayment(
        rootNavContext,
        orderId: orderId,
        showFeedback: false,
      );
    }
  }

  Future<void> _syncQrRequestAndSessionAfterSuccess({
    required double amount,
    required int orderCount,
  }) async {
    String? warning;
    final qrService = QrTokenService();
    final requestId = widget.sourceRequestId.trim();

    try {
      if (requestId.isNotEmpty) {
        await qrService.resolveServiceRequest(
          requestId: requestId,
          staffEmail: _userScope?.userEmail ?? 'staff',
          resolution: 'payment_collected',
        );
      }
    } catch (e) {
      debugPrint('QR bill request resolve failed after payment: $e');
      warning = 'Payment is recorded. Bill request sync will finish shortly.';
    }

    try {
      await _closeActiveQrSession(qrService);
    } catch (e) {
      debugPrint('QR session close failed after payment, retrying once: $e');
      await Future<void>.delayed(const Duration(milliseconds: 650));
      try {
        await _closeActiveQrSession(qrService);
      } catch (retryError) {
        debugPrint('QR session close retry failed: $retryError');
        warning =
            'Payment is recorded. QR customer session sync needs a refresh.';
      }
    }

    if (!mounted || _state != _QrBillFlowState.success) return;
    setState(() {
      _success = _QrBillSuccess(
        amount: amount,
        orderCount: orderCount,
        message: warning == null
            ? 'Customer QR session closed with payment done.'
            : 'Payment collected successfully.',
        warning: warning,
      );
    });
  }

  Future<void> _closeActiveQrSession(QrTokenService qrService) async {
    // 1. Use the known sessionId from the service request if available
    final knownSessionId = (widget.requestData['sessionId'] ?? '').toString().trim();
    if (knownSessionId.isNotEmpty) {
      await qrService.closeSession(knownSessionId, reason: 'payment_collected');
      return;
    }

    // 2. Fallback to active session query by branch + table
    if (_primaryBranchId.isEmpty || _tableId.isEmpty) return;
    final activeSession = await qrService.getActiveSession(
      branchId: _primaryBranchId,
      tableId: _tableId,
    );
    final sessionId = activeSession?['id']?.toString().trim() ?? '';
    if (sessionId.isEmpty) return;
    await qrService.closeSession(sessionId, reason: 'payment_collected');
  }

  Future<void> _ensureRequestStillActionable() async {
    final requestId = widget.sourceRequestId.trim();
    if (requestId.isEmpty) return;
    try {
      await QrTokenService().readActionableRequest(
        requestId,
        allowAcknowledged: true,
      );
    } on QrRequestAlreadyHandledException {
      rethrow;
    } catch (e) {
      debugPrint('QR bill request verification notice: $e');
    }
  }

  String _friendlyErrorMessage(
    Object? error, {
    required String fallback,
  }) {
    if (error is TimeoutException) {
      return 'The request timed out. Check your connection and try again.';
    }
    if (error is FirebaseException) {
      switch (error.code) {
        case 'permission-denied':
          return 'You do not have permission to access this table bill.';
        case 'unavailable':
        case 'network-request-failed':
          return 'You appear to be offline. Reconnect and try again.';
        case 'deadline-exceeded':
          return 'The request timed out. Check your connection and try again.';
      }
    }
    final text = error?.toString().toLowerCase() ?? '';
    if (text.contains('permission-denied')) {
      return 'You do not have permission to access this table bill.';
    }
    if (text.contains('unavailable') || text.contains('offline')) {
      return 'You appear to be offline. Reconnect and try again.';
    }
    if (text.contains('deadline-exceeded') || text.contains('timeout')) {
      return 'The request timed out. Check your connection and try again.';
    }
    return fallback;
  }


  Future<bool> _waitForPaymentSettlement(List<String> orderIds) async {
    if (orderIds.isEmpty) return true;
    final orderRefs = orderIds
        .map((orderId) => orderId.trim())
        .where((orderId) => orderId.isNotEmpty)
        .map((orderId) => FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId))
        .toList(growable: false);
    if (orderRefs.isEmpty) return true;

    final completer = Completer<bool>();
    final settledByOrderId = <String, bool>{
      for (final ref in orderRefs) ref.id: false,
    };
    final subscriptions = <StreamSubscription<DocumentSnapshot>>[];

    bool isSettled(DocumentSnapshot doc) {
      if (!doc.exists) return true;
      final data = _docData(doc);
      if (PosOrderLifecycle.isCancelled(data)) return true;
      if (PosOrderLifecycle.isPaymentCaptured(data)) return true;
      return PosOrderLifecycle.outstandingAmount(data) <= _currencyEpsilon;
    }

    void completeIfSettled() {
      if (completer.isCompleted) return;
      if (settledByOrderId.values.every((settled) => settled)) {
        completer.complete(true);
      }
    }

    for (final ref in orderRefs) {
      subscriptions.add(
        ref.snapshots(includeMetadataChanges: true).listen(
          (doc) {
            settledByOrderId[ref.id] = isSettled(doc);
            completeIfSettled();
          },
          onError: (Object error) {
            debugPrint('QR bill settlement listener failed for ${ref.id}: '
                '$error');
          },
        ),
      );
    }

    try {
      final settled = await Future.any<bool>([
        completer.future,
        Future<bool>.delayed(const Duration(seconds: 5), () => false),
      ]);
      if (settled) return true;

      final freshOrders = await Future.wait(orderRefs.map((ref) => ref.get()));
      return freshOrders.every(isSettled);
    } finally {
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
    }
  }

  bool _isPayableOrderDoc(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = _docData(doc);
    if (PosOrderLifecycle.isCancelled(data)) return false;
    if (PosOrderLifecycle.isPaymentCaptured(data)) return false;
    return PosOrderLifecycle.outstandingAmount(data) > _currencyEpsilon;
  }

  Map<String, dynamic> _docData(DocumentSnapshot doc) {
    final raw = doc.data();
    if (raw is Map<String, dynamic>) {
      return PosService.normalizeOrderDataForPos(raw, fallbackOrderId: doc.id);
    }
    if (raw is Map) {
      return PosService.normalizeOrderDataForPos(
        Map<String, dynamic>.from(raw),
        fallbackOrderId: doc.id,
      );
    }
    return PosService.normalizeOrderDataForPos(
      <String, dynamic>{},
      fallbackOrderId: doc.id,
    );
  }

  void _closeOwnDialog() {
    if (!mounted) return;
    final route = _dialogRoute;
    final navigator = Navigator.maybeOf(context);
    if (route == null || navigator == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop(true);
    }
  }

  String _money(double value) =>
      '${AppConstants.currencySymbol}${_roundMoney(value).toStringAsFixed(2)}';

  double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

  String _relativeAge(DateTime dateTime) {
    final diff = TimeUtils.nowQatar().difference(dateTime);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

class _QrBillSnapshot {
  final List<_QrBillOrder> orders;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> payableOrders;
  final double totalDue;
  final double subtotal;
  final double discount;
  final double tax;
  final double serviceCharge;
  final double paidAmount;
  final String? customerName;
  final int? coverCount;

  const _QrBillSnapshot({
    required this.orders,
    required this.payableOrders,
    required this.totalDue,
    this.subtotal = 0,
    this.discount = 0,
    this.tax = 0,
    this.serviceCharge = 0,
    this.paidAmount = 0,
    this.customerName,
    this.coverCount,
  });

  bool get hasPayableOrders =>
      payableOrders.isNotEmpty &&
      totalDue > _QrBillRequestDialogState._currencyEpsilon;
}

class _QrBillOrder {
  final QueryDocumentSnapshot<Map<String, dynamic>> document;
  final Map<String, dynamic> data;
  final List<_QrBillItem> items;
  final double subtotal;
  final double discount;
  final double taxAmount;
  final double serviceCharge;
  final double paidAmount;
  final double outstanding;
  final bool isPaid;
  final bool isTerminalCancelled;

  _QrBillOrder({
    required this.document,
    required this.data,
    required this.items,
    required this.subtotal,
    required this.discount,
    required this.taxAmount,
    required this.serviceCharge,
    required this.paidAmount,
    required this.outstanding,
    required this.isPaid,
    required this.isTerminalCancelled,
  });

  bool get isPartial =>
      !isPaid &&
      paidAmount > _QrBillRequestDialogState._currencyEpsilon &&
      outstanding > _QrBillRequestDialogState._currencyEpsilon;

  factory _QrBillOrder.fromDocument(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = PosService.normalizeOrderDataForPos(
      doc.data(),
      fallbackOrderId: doc.id,
    );
    final items = _QrBillItem.fromOrderData(data);
    final itemsSum =
        items.fold<double>(0, (running, item) => running + item.total);
    final subtotal = _firstPositiveDouble([
      data['subtotal'],
      data['subTotal'],
      itemsSum,
    ]);
    final discount = _firstPositiveDouble([
      data['discountAmount'],
      data['orderDiscount'],
      data['discount'],
    ]);
    final taxAmount = _firstPositiveDouble([
      data['taxAmount'],
      data['tax'],
      data['vatAmount'],
    ]);
    final serviceCharge = _firstPositiveDouble([
      data['serviceCharge'],
      data['serviceChargeAmount'],
      data['serviceFee'],
    ]);
    return _QrBillOrder(
      document: doc,
      data: data,
      items: items,
      subtotal: subtotal,
      discount: discount,
      taxAmount: taxAmount,
      serviceCharge: serviceCharge,
      paidAmount: PosOrderLifecycle.paidAmountFromData(data),
      outstanding: PosOrderLifecycle.outstandingAmount(data),
      isPaid: PosOrderLifecycle.isPaymentCaptured(data),
      isTerminalCancelled: PosOrderLifecycle.isCancelled(data),
    );
  }

  static double _firstPositiveDouble(Iterable<dynamic> values) {
    for (final value in values) {
      if (value is num && value > 0) return value.toDouble();
      final parsed = double.tryParse(value?.toString() ?? '');
      if (parsed != null && parsed > 0) return parsed;
    }
    return 0;
  }

  String get orderLabel {
    final raw = data['orderNumber'] ??
        data['Order_number'] ??
        data['orderNo'] ??
        data['billNo'];
    final text = raw?.toString().trim() ?? '';
    if (text.isNotEmpty) return 'Order #$text';
    final shortId =
        document.id.length <= 6 ? document.id : document.id.substring(0, 6);
    return 'Order $shortId';
  }

  String get statusLabel {
    final status = PosService.getOrderStatus(data).trim();
    return status.isEmpty ? 'OPEN' : status.replaceAll('_', ' ').toUpperCase();
  }
}

class _QrBillItem {
  final String name;
  final int quantity;
  final double total;

  const _QrBillItem({
    required this.name,
    required this.quantity,
    required this.total,
  });

  static List<_QrBillItem> fromOrderData(Map<String, dynamic> data) {
    final rawItems = data['items'] ??
        data['Items'] ??
        data['orderItems'] ??
        data['cartItems'] ??
        const [];
    if (rawItems is! Iterable) return const [];
    return rawItems.whereType<Map>().map((raw) {
      final item = Map<String, dynamic>.from(raw);
      final quantity = _intValue(item['quantity'] ?? item['qty'], fallback: 1);
      final unitPrice = _doubleValue(item['price'] ?? item['unitPrice']);
      final total = _doubleValue(
        item['total'] ?? item['subtotal'] ?? (unitPrice * quantity),
      );
      final name =
          (item['name'] ?? item['itemName'] ?? item['productName'] ?? 'Item')
              .toString()
              .trim();
      return _QrBillItem(
        name: name.isEmpty ? 'Item' : name,
        quantity: quantity,
        total: double.parse(total.toStringAsFixed(2)),
      );
    }).toList(growable: false);
  }

  static int _intValue(dynamic value, {required int fallback}) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }

  static double _doubleValue(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }
}

class _QrBillSuccess {
  final double amount;
  final int orderCount;
  final String message;
  final String? warning;

  const _QrBillSuccess({
    required this.amount,
    required this.orderCount,
    required this.message,
    this.warning,
  });
}
