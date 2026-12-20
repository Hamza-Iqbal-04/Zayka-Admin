import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../Models/inventory/purchase_order.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/qore_shimmer.dart';
import '../../../main.dart';
import '../../../services/inventory/purchase_order_email_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../utils/currency_formatter.dart';
import '../../../utils/responsive_helper.dart';

class PurchaseOrderEmailDialog extends StatefulWidget {
  final PurchaseOrder order;

  const PurchaseOrderEmailDialog({
    super.key,
    required this.order,
  });

  @override
  State<PurchaseOrderEmailDialog> createState() =>
      _PurchaseOrderEmailDialogState();
}

class _PurchaseOrderEmailDialogState extends State<PurchaseOrderEmailDialog> {
  final TextEditingController _toCtrl = TextEditingController();
  final Set<String> _busyRequestIds = <String>{};

  late final PurchaseOrderEmailService _emailService;
  Stream<List<PurchaseOrderEmailRequest>>? _historyStream;
  bool _initialized = false;
  bool _includePdf = true;
  bool _isSubmitting = false;
  bool _isLoadingSupplier = true;
  Supplier? _supplier;

  UserScopeService get _scope =>
      Provider.of<UserScopeService>(context, listen: false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    _emailService =
        Provider.of<PurchaseOrderEmailService>(context, listen: false);
    _historyStream = _emailService.streamEmailsForPo(widget.order.id);
    _loadSupplier();
  }

  @override
  void dispose() {
    _toCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSupplier() async {
    try {
      final supplier = await _emailService.loadSupplierForOrder(widget.order);
      if (!mounted) return;
      setState(() {
        _supplier = supplier;
        _isLoadingSupplier = false;
        if (_toCtrl.text.trim().isEmpty && supplier != null) {
          _toCtrl.text = supplier.email;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingSupplier = false);
    }
  }

  Future<void> _sendOrRequest() async {
    if (_isSubmitting) return;
    FocusScope.of(context).unfocus();
    setState(() => _isSubmitting = true);
    try {
      final result = await _emailService.sendOrRequestPoEmail(
        order: widget.order,
        to: _toCtrl.text,
        includePdf: _includePdf,
        scope: _scope,
      );
      if (!mounted) return;
      final message = result.status == PurchaseOrderEmailService.statusSent
          ? 'Purchase order email queued for sending.'
          : 'Purchase order email request submitted for approval.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.green),
      );
    } catch (error) {
      if (!mounted) return;
      await showAppErrorDialog(
        context,
        Exception(PurchaseOrderEmailService.displayError(error)),
        title: 'Email Not Sent',
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _approve(PurchaseOrderEmailRequest request) async {
    await _runRequestAction(
      request.id,
      () => _emailService.approveEmailRequest(request.id, _scope),
      'Purchase order email approved and queued.',
    );
  }

  Future<void> _reject(PurchaseOrderEmailRequest request) async {
    final reason = await _showRejectDialog();
    if (reason == null) return;
    await _runRequestAction(
      request.id,
      () => _emailService.rejectEmailRequest(request.id, reason, _scope),
      'Purchase order email request rejected.',
    );
  }

  Future<void> _runRequestAction(
    String requestId,
    Future<void> Function() action,
    String successMessage,
  ) async {
    if (_busyRequestIds.contains(requestId)) return;
    setState(() => _busyRequestIds.add(requestId));
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successMessage), backgroundColor: Colors.green),
      );
    } catch (error) {
      if (!mounted) return;
      await showAppErrorDialog(
        context,
        Exception(PurchaseOrderEmailService.displayError(error)),
        title: 'Email Request',
      );
    } finally {
      if (mounted) setState(() => _busyRequestIds.remove(requestId));
    }
  }

  Future<String?> _showRejectDialog() async {
    final ctrl = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: const Text('Reject Email Request'),
            content: TextField(
              controller: ctrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Reason',
                hintText: 'Optional note for the requester',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, ctrl.text),
                child: const Text('Reject'),
              ),
            ],
          );
        },
      );
    } finally {
      ctrl.dispose();
    }
  }

  void _showPreview({PurchaseOrderEmailRequest? request}) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          insetPadding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: ResponsiveHelper.dialogConstraints(
              dialogContext,
              maxWidth: 720,
              maxHeight: 740,
              insetPadding: const EdgeInsets.all(20),
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Email Preview',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Flexible(
                    child: SingleChildScrollView(
                      child: _buildNativeEmailPreview(request),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final canSendDirectly = _emailService.canSendDirectly(_scope);
    final actionLabel = canSendDirectly ? 'Send Email' : 'Submit Email Request';

    return PopScope(
      canPop: !_isSubmitting,
      child: Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 840,
          maxHeight: MediaQuery.sizeOf(context).height * 0.9,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 16, 12),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFF4527A0).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.mark_email_read_outlined,
                        color: Color(0xFF4527A0)),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Email Purchase Order',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.order.poNumber,
                          style: TextStyle(color: colors.textMuted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildEmailForm(actionLabel),
                    const SizedBox(height: 22),
                    _buildHistory(canSendDirectly),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _buildEmailForm(String actionLabel) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Supplier Email',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              TextButton.icon(
                onPressed: () => _showPreview(),
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: const Text('Preview'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _toCtrl,
            keyboardType: TextInputType.emailAddress,
            enabled: !_isSubmitting && !_isLoadingSupplier,
            decoration: InputDecoration(
              labelText: 'To',
              hintText: 'supplier@example.com',
              prefixIcon: const Icon(Icons.alternate_email),
              helperText: _supplier == null
                  ? 'Enter the supplier email address.'
                  : 'Loaded from ${_supplier!.companyName}. You can edit it before sending.',
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: _includePdf,
            onChanged: _isSubmitting
                ? null
                : (value) => setState(() => _includePdf = value),
            title: const Text('Attach official PO PDF'),
            subtitle: const Text(
                'Uploads the signed purchase order PDF and sends it with the email.'),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed:
                _isSubmitting || _isLoadingSupplier ? null : _sendOrRequest,
            icon: _isSubmitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_outlined),
            label: Text(_isSubmitting ? 'Processing...' : actionLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildHistory(bool canReview) {
    final colors = context.appColors;
    return StreamBuilder<List<PurchaseOrderEmailRequest>>(
      stream: _historyStream ?? _emailService.streamEmailsForPo(widget.order.id),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _PanelMessage(
            icon: Icons.mark_email_unread_outlined,
            title: 'Email history unavailable',
            message: 'Refresh this dialog to try again.',
          );
        }
        if (!snapshot.hasData) {
          return const QoreShimmer(
            child: QoreSkeletonBox(height: 88, radius: 14),
          );
        }
        final requests = snapshot.data!;
        if (requests.isEmpty) {
          return _PanelMessage(
            icon: Icons.history_outlined,
            title: 'No PO emails yet',
            message:
                'Sent emails and staff approval requests will appear here.',
          );
        }
        return Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Email History',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              ...requests.map((request) => _EmailHistoryTile(
                    request: request,
                    isBusy: _busyRequestIds.contains(request.id),
                    canReview: canReview,
                    onPreview: () => _showPreview(request: request),
                    onApprove: () => _approve(request),
                    onReject: () => _reject(request),
                  )),
            ],
          ),
        );
      },
    );
  }

  Widget _buildNativeEmailPreview(PurchaseOrderEmailRequest? request) {
    final order = widget.order;
    final supplierName = _supplier?.companyName.isNotEmpty == true
        ? _supplier!.companyName
        : order.supplierName;
    final recipient = request?.to ?? _toCtrl.text.trim();
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF5F3FF),
        borderRadius: BorderRadius.circular(18),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: const BoxDecoration(
              color: Color(0xFF4527A0),
              borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Qore Suite Procurement',
                  style: TextStyle(
                    color: Color(0xFFD1C4E9),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Purchase Order ${order.poNumber}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(22),
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(18)),
            ),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Color(0xFF1F2937)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                      'To: ${recipient.isEmpty ? 'supplier@example.com' : recipient}'),
                  const SizedBox(height: 12),
                  Text('Dear $supplierName,'),
                  const SizedBox(height: 10),
                  const Text(
                    'Please arrange supply for the purchase order below. The official PDF is attached when included by our procurement team.',
                  ),
                  const SizedBox(height: 16),
                  ...order.lineItems.map((item) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.ingredientName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style:
                                    const TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                '${_formatQty(item.orderedQty)} ${item.unit}  ${CurrencyFormatter.format(item.lineTotal)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.end,
                              ),
                            ),
                          ],
                        ),
                      )),
                  const Divider(height: 28, color: Color(0xFFE5E7EB)),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      'Total: ${CurrencyFormatter.format(order.totalAmount)}',
                      style: const TextStyle(
                        color: Color(0xFF4527A0),
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatQty(double value) {
    if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }
}

class _EmailHistoryTile extends StatelessWidget {
  final PurchaseOrderEmailRequest request;
  final bool canReview;
  final bool isBusy;
  final VoidCallback onPreview;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  const _EmailHistoryTile({
    required this.request,
    required this.canReview,
    required this.isBusy,
    required this.onPreview,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final statusColor = request.isSent
        ? Colors.green
        : request.isRejected
            ? Colors.red
            : Colors.orange;
    final date = request.updatedAt ?? request.createdAt;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      request.to,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (request.requestedByName.isNotEmpty)
                          request.requestedByName,
                        if (date != null)
                          DateFormat('MMM dd, yyyy HH:mm').format(date),
                      ].join(' • '),
                      style: TextStyle(color: colors.textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  request.status.replaceAll('_', ' ').toUpperCase(),
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          if (request.rejectionReason.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              request.rejectionReason,
              style: TextStyle(color: colors.textMuted),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onPreview,
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: const Text('Preview Email Body'),
              ),
              if (canReview && request.isPending) ...[
                FilledButton.icon(
                  onPressed: isBusy ? null : onApprove,
                  icon: isBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check, size: 18),
                  label: const Text('Approve'),
                ),
                TextButton.icon(
                  onPressed: isBusy ? null : onReject,
                  icon: const Icon(Icons.close, size: 18),
                  label: const Text('Reject'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _PanelMessage extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;

  const _PanelMessage({
    required this.icon,
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Icon(icon, color: colors.textMuted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(message, style: TextStyle(color: colors.textMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
