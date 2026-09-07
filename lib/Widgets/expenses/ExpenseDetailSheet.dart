import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../Models/expense_model.dart';
import '../../constants.dart';
import '../../utils/responsive_helper.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/dashboard_theme_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/expenses/expense_export_service.dart';
import '../../services/expenses/expense_service.dart';
import '../../utils/currency_formatter.dart';

class ExpenseDetailSheet extends StatefulWidget {
  final ExpenseModel expense;

  const ExpenseDetailSheet({super.key, required this.expense});

  @override
  State<ExpenseDetailSheet> createState() => _ExpenseDetailSheetState();
}

class _ExpenseDetailSheetState extends State<ExpenseDetailSheet> {
  bool _isDeleting = false;
  bool _isExportingInvoice = false;
  final Set<String> _exportingPaymentIds = <String>{};

  String _capitalize(String value) =>
      value.isNotEmpty ? '${value[0].toUpperCase()}${value.substring(1)}' : '';

  String _friendlyExpenseError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    if (text.isEmpty) return 'Could not update this expense. Please try again.';
    if (text.contains('permission-denied') || text.contains('PERMISSION')) {
      return 'You do not have permission to update this expense.';
    }
    return text;
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final isDark = context.read<DashboardThemeService>().isDarkMode;
    final userScope = context.read<UserScopeService>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red, size: 22),
            SizedBox(width: 10),
            Text('Delete Expense'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Are you sure you want to delete "${widget.expense.title}"?',
              style: const TextStyle(fontSize: 15),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(isDark ? 0.1 : 0.06),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red.withOpacity(0.2)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline,
                      size: 16, color: Colors.red.shade400),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'This will permanently delete the expense and all its payment history.',
                      style: TextStyle(fontSize: 12, color: Colors.red),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever, size: 18),
            label: const Text('Delete'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    setState(() => _isDeleting = true);
    try {
      await context.read<ExpenseService>().deleteExpense(
            widget.expense.id,
            deletedBy: userScope.userIdentifier,
            deletedByName: userScope.userEmail.isNotEmpty
                ? userScope.userEmail
                : userScope.userIdentifier,
          );
      if (context.mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.white, size: 18),
                const SizedBox(width: 10),
                Text('"${widget.expense.title}" deleted.'),
              ],
            ),
            backgroundColor: Colors.red.shade700,
            behavior: SnackBarBehavior.floating,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        setState(() => _isDeleting = false);
        showAppErrorDialog(context, Exception(_friendlyExpenseError(e)));
      }
    }
  }

  Future<void> _confirmVoid(BuildContext context) async {
    final reasonController = TextEditingController();
    final userScope = context.read<UserScopeService>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.block, color: Colors.orange, size: 22),
            SizedBox(width: 10),
            Text('Void Expense'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This preserves payment history and removes the expense from active reports.',
              style: TextStyle(color: Theme.of(ctx).hintColor),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonController,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Reason',
                hintText: 'e.g. Duplicate entry, supplier credit, correction',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.block, size: 18),
            label: const Text('Void'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
    final reason = reasonController.text;
    reasonController.dispose();

    if (confirmed != true || !context.mounted) return;
    setState(() => _isDeleting = true);
    try {
      await context.read<ExpenseService>().voidExpense(
            widget.expense.id,
            reason: reason,
            voidedBy: userScope.userIdentifier,
            voidedByName: userScope.userEmail.isNotEmpty
                ? userScope.userEmail
                : userScope.userIdentifier,
          );
      if (context.mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('"${widget.expense.title}" voided.'),
            backgroundColor: Colors.orange.shade700,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        setState(() => _isDeleting = false);
        showAppErrorDialog(context, Exception(_friendlyExpenseError(e)));
      }
    }
  }

  Future<void> _exportPaymentInvoice(ExpensePayment payment) async {
    if (_exportingPaymentIds.contains(payment.id)) return;
    setState(() => _exportingPaymentIds.add(payment.id));
    try {
      await ExpenseExportService.generatePaymentInvoice(
        expense: widget.expense,
        payment: payment,
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Could not export payment invoice: $e'),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPaymentIds.remove(payment.id));
    }
  }

  Future<void> _exportExpenseInvoice() async {
    if (_isExportingInvoice) return;
    setState(() => _isExportingInvoice = true);
    try {
      final linkedPo = await _fetchLinkedPurchaseOrder();
      await ExpenseExportService.generateExpenseInvoice(
        expense: widget.expense,
        linkedPurchaseOrder: linkedPo,
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Could not print invoice: $e'),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingInvoice = false);
    }
  }

  Future<Map<String, dynamic>?> _fetchLinkedPurchaseOrder() async {
    final poId = _linkedPurchaseOrderId(widget.expense);
    if (poId.isEmpty) return null;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionPurchaseOrders)
          .doc(poId)
          .get();
      if (!snap.exists || snap.data() == null) return null;
      return {
        'id': snap.id,
        ...snap.data()!,
      };
    } catch (_) {
      return null;
    }
  }

  String _linkedPurchaseOrderId(ExpenseModel expense) {
    final candidates = [
      expense.extraFields['linkedPurchaseOrderId'],
      expense.extraFields['purchaseOrderId'],
      expense.extraFields['poId'],
    ];
    for (final candidate in candidates) {
      final clean = candidate?.toString().trim() ?? '';
      if (clean.isNotEmpty && clean.toLowerCase() != 'null') return clean;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final expense = widget.expense;
    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);
    final themeService = context.watch<DashboardThemeService>();
    final isDark = themeService.isDarkMode;
    final theme = Theme.of(context);
    final policy = ExpenseMutationPolicy.fromExpense(expense);
    final features = context.watch<AppFeatureService>();
    final canOpenPoSource = FeatureAccessMatrix.forTab(AppTab.purchases)
        .allowsOperational(features);
    final canOpenPayrollSource = FeatureAccessMatrix.forTab(AppTab.payroll)
        .allowsOperational(features);

    return PopScope(
        canPop: !_isDeleting,
        child: Drawer(
          width: isDesktop ? 600 : MediaQuery.of(context).size.width,
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303134)
              : Colors.white,
          shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.horizontal(left: Radius.circular(20))),
          child: SafeArea(
            child: Column(
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF8AB4F8).withOpacity(0.1)
                                : Colors.deepPurple.shade50,
                            borderRadius: BorderRadius.circular(12)),
                        child: const Icon(Icons.receipt_long,
                            color: Color(0xFF8AB4F8), size: 28),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(expense.title,
                                style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF8AB4F8)),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis),
                            const SizedBox(height: 4),
                            Text(
                                'Created by ${expense.createdByName} on ${DateFormat('MMM dd, yyyy').format(expense.createdAt)}',
                                style: TextStyle(
                                    color: theme.textTheme.bodyMedium?.color
                                        ?.withOpacity(0.6),
                                    fontSize: 13)),
                          ],
                        ),
                      ),
                      IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: _isDeleting
                              ? null
                              : () => Navigator.pop(context)),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),

                // Content
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      if (policy.isSourceLinked ||
                          policy.isCancelledOrVoided ||
                          policy.isManagerReviewRequired) ...[
                        _buildPolicyNotice(
                          context,
                          policy,
                          canOpenPoSource: canOpenPoSource,
                          canOpenPayrollSource: canOpenPayrollSource,
                        ),
                        const SizedBox(height: 16),
                      ],
                      // Meta Grid
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withOpacity(0.02)
                              : Colors.grey.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: theme.dividerColor),
                        ),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                    child: _buildMetaItem(context, 'Amount',
                                        CurrencyFormatter.format(expense.amount),
                                        isBold: true)),
                                Expanded(
                                    child: _buildMetaItem(context, 'Category',
                                        _capitalize(expense.category.name))),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(
                                    child: _buildMetaItem(context, 'Frequency',
                                        _capitalize(expense.frequency.name))),
                                Expanded(
                                    child: _buildMetaItem(context, 'Status',
                                        _capitalize(expense.status.name))),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(
                                    child: _buildMetaItem(
                                        context,
                                        'Start Date',
                                        DateFormat('MMM dd, yyyy')
                                            .format(expense.startDate))),
                                Expanded(
                                    child: _buildMetaItem(
                                        context,
                                        'Next Due',
                                        expense.nextDueDate != null
                                            ? DateFormat('MMM dd, yyyy')
                                                .format(expense.nextDueDate!)
                                            : 'N/A')),
                              ],
                            ),
                            if (expense.vendorName != null ||
                                expense.vendorContact != null) ...[
                              const SizedBox(height: 16),
                              Row(
                                children: [
                                  if (expense.vendorName != null)
                                    Expanded(
                                        child: _buildMetaItem(context, 'Vendor',
                                            expense.vendorName!)),
                                  if (expense.vendorContact != null)
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text('Contact',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: theme.hintColor,
                                                  fontWeight: FontWeight.w500)),
                                          const SizedBox(height: 4),
                                          InkWell(
                                            onTap: () => launchUrl(Uri.parse(
                                                'tel:${expense.vendorContact}')),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.phone_outlined,
                                                    size: 14,
                                                    color: Colors
                                                        .deepPurple.shade400),
                                                const SizedBox(width: 5),
                                                Text(
                                                  expense.vendorContact!,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w600,
                                                    color: Colors
                                                        .deepPurple.shade400,
                                                    decoration: TextDecoration
                                                        .underline,
                                                    decorationColor: Colors
                                                        .deepPurple.shade400,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),

                      if (expense.purchasedIngredients.isNotEmpty) ...[
                        const Row(
                          children: [
                            Icon(Icons.inventory_2_outlined,
                                size: 18, color: Color(0xFF8AB4F8)),
                            SizedBox(width: 8),
                            Text('Purchased Ingredients',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 16)),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withOpacity(0.02)
                                : Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: theme.dividerColor),
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: expense.purchasedIngredients.length,
                            separatorBuilder: (context, index) =>
                                Divider(height: 1, color: theme.dividerColor),
                            itemBuilder: (context, index) {
                              final item = expense.purchasedIngredients[index];
                              return ListTile(
                                dense: true,
                                title: Text(item.ingredientName,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600)),
                                subtitle: Text(
                                  item.unitCost != null && item.unitCost! > 0
                                      ? 'Unit cost: ${CurrencyFormatter.format(item.unitCost!)}'
                                      : 'Unit: ${item.unit}',
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF8AB4F8)
                                        .withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '+${item.quantity.toStringAsFixed(item.quantity.truncateToDouble() == item.quantity ? 0 : 2)} ${item.unit}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8AB4F8),
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 24),
                      ],

                      if (expense.description != null &&
                          expense.description!.isNotEmpty) ...[
                        const Text('Description',
                            style: TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 16)),
                        const SizedBox(height: 8),
                        Text(expense.description!,
                            style: TextStyle(
                                color: theme.textTheme.bodyLarge?.color
                                    ?.withOpacity(0.8),
                                height: 1.5)),
                        const SizedBox(height: 24),
                      ],

                      if (expense.attachments.isNotEmpty) ...[
                        const Text('Attachments',
                            style: TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 16)),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: expense.attachments
                              .map((a) => _buildAttachmentChip(context, a))
                              .toList(),
                        ),
                        const SizedBox(height: 24),
                      ],

                      // Payment History
                      Row(
                        children: [
                          const Text('Payment History',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 16)),
                          const Spacer(),
                          Text('${expense.paymentHistory.length} payments',
                              style: TextStyle(
                                  color: theme.textTheme.bodyMedium?.color
                                      ?.withOpacity(0.6),
                                  fontSize: 13)),
                        ],
                      ),
                      const SizedBox(height: 16),

                      if (expense.paymentHistory.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(24),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withOpacity(0.02)
                                : Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: theme.dividerColor,
                                style: BorderStyle.solid),
                          ),
                          child: Text('No payments recorded yet.',
                              style: TextStyle(
                                  color: theme.textTheme.bodyMedium?.color
                                      ?.withOpacity(0.4))),
                        )
                      else
                        ...expense.paymentHistory.reversed.map((p) => Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Theme.of(context).brightness ==
                                        Brightness.dark
                                    ? const Color(0xFF303134)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: theme.dividerColor),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(Icons.check_circle,
                                      color: Colors.green.shade400, size: 20),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                            '${DateFormat('MMM dd, yyyy').format(p.paidAt)} • ${CurrencyFormatter.format(p.amount)}',
                                            style: const TextStyle(
                                                fontWeight: FontWeight.bold)),
                                        const SizedBox(height: 4),
                                        Text('Paid by ${p.paidByName}',
                                            style: TextStyle(
                                                color: theme
                                                    .textTheme.bodyMedium?.color
                                                    ?.withOpacity(0.6),
                                                fontSize: 12)),
                                        if (p.notes != null &&
                                            p.notes!.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          Text(p.notes!,
                                              style: TextStyle(
                                                  color: theme.textTheme
                                                      .bodyLarge?.color
                                                      ?.withOpacity(0.9),
                                                  fontSize: 13)),
                                        ],
                                        if (p.attachments.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 4,
                                            runSpacing: 4,
                                            children: p.attachments
                                                .map((a) =>
                                                    _buildAttachmentChip(
                                                        context, a,
                                                        isSmall: true))
                                                .toList(),
                                          ),
                                        ]
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Tooltip(
                                    message: 'Export payment receipt PDF',
                                    child: IconButton(
                                      onPressed:
                                          _exportingPaymentIds.contains(p.id)
                                              ? null
                                              : () => _exportPaymentInvoice(p),
                                      icon: _exportingPaymentIds.contains(p.id)
                                          ? const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2),
                                            )
                                          : const Icon(
                                              Icons.picture_as_pdf_outlined,
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            )),
                    ],
                  ),
                ),

                // Footer Actions
                Divider(height: 1, color: theme.dividerColor),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _isDeleting || _isExportingInvoice
                              ? null
                              : _exportExpenseInvoice,
                          icon: _isExportingInvoice
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.print_rounded, size: 18),
                          label: Text(_isExportingInvoice
                              ? 'Preparing...'
                              : 'Print Invoice'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF8AB4F8),
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      _buildDestructiveAction(context, policy),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ));
  }

  Widget _buildPolicyNotice(
    BuildContext context,
    ExpenseMutationPolicy policy, {
    required bool canOpenPoSource,
    required bool canOpenPayrollSource,
  }) {
    final theme = Theme.of(context);
    final isProtectedSource = policy.isSourceLinked;
    final color = policy.isManagerReviewRequired
        ? Colors.orange
        : (policy.isCancelledOrVoided ? Colors.grey : const Color(0xFF8AB4F8));
    var message = policy.isManagerReviewRequired
        ? 'This linked payable has recorded payments and needs manager review before reversal.'
        : policy.isCancelledOrVoided
            ? 'This expense is kept for audit history and cannot be changed.'
            : policy.protectedActionLabel;
    if (policy.sourceType == ExpenseSourceType.purchaseOrder &&
        !canOpenPoSource) {
      message =
          'This is a purchase-order payable. Procurement is not enabled for this tier, so source actions are hidden.';
    }
    if (policy.sourceType == ExpenseSourceType.payroll && !canOpenPayrollSource) {
      message =
          'This is a payroll payable. Payroll is not enabled for this tier, so source actions are hidden.';
    }
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isProtectedSource ? Icons.lock_outline : Icons.info_outline,
            color: color,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  policy.sourceLabel,
                  style: TextStyle(
                    color: theme.textTheme.bodyLarge?.color,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  message,
                  style: TextStyle(
                    color: theme.textTheme.bodyMedium?.color?.withOpacity(0.75),
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDestructiveAction(
    BuildContext context,
    ExpenseMutationPolicy policy,
  ) {
    if (policy.canHardDelete) {
      return OutlinedButton.icon(
        onPressed: _isDeleting ? null : () => _confirmDelete(context),
        icon: _isDeleting
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.red))
            : const Icon(Icons.delete_outline, size: 18),
        label: Text(_isDeleting ? 'Deleting...' : 'Delete'),
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.red,
          side: BorderSide(color: Colors.red.withOpacity(0.5)),
        ),
      );
    }
    if (policy.canVoidFromExpenses) {
      return OutlinedButton.icon(
        onPressed: _isDeleting ? null : () => _confirmVoid(context),
        icon: _isDeleting
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.orange))
            : const Icon(Icons.block, size: 18),
        label: Text(_isDeleting ? 'Voiding...' : 'Void'),
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.orange.shade700,
          side: BorderSide(color: Colors.orange.withOpacity(0.6)),
        ),
      );
    }
    return Tooltip(
      message: policy.isSourceLinked
          ? policy.protectedActionLabel
          : 'This record is retained for audit history.',
      child: OutlinedButton.icon(
        onPressed: null,
        icon: const Icon(Icons.lock_outline, size: 18),
        label: Text(policy.destructiveActionLabel),
      ),
    );
  }

  Widget _buildMetaItem(BuildContext context, String label, String value,
      {bool isBold = false}) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
                fontSize: 12,
                fontWeight: FontWeight.w500)),
        const SizedBox(height: 4),
        Text(value,
            style: TextStyle(
                fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
                fontSize: 14)),
      ],
    );
  }

  Widget _buildAttachmentChip(
      BuildContext context, Map<String, dynamic> attachment,
      {bool isSmall = false}) {
    final isDark = context.watch<DashboardThemeService>().isDarkMode;
    final name = attachment['name'] ?? 'File';
    final url = attachment['url'] ?? '';
    final ext = (attachment['ext'] ?? '').toString().toLowerCase();
    final isImage = ['jpg', 'jpeg', 'png'].contains(ext);

    return InkWell(
      onTap: url.isNotEmpty ? () => launchUrl(Uri.parse(url)) : null,
      child: Container(
        padding: EdgeInsets.symmetric(
            horizontal: isSmall ? 8 : 12, vertical: isSmall ? 4 : 8),
        decoration: BoxDecoration(
          color: isDark
              ? const Color(0xFF8AB4F8).withOpacity(0.1)
              : Colors.deepPurple.shade50,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: isDark
                  ? const Color(0xFF8AB4F8).withOpacity(0.2)
                  : Colors.deepPurple.shade100),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isImage
                  ? Icons.image
                  : (ext == 'pdf'
                      ? Icons.picture_as_pdf
                      : Icons.insert_drive_file),
              size: isSmall ? 14 : 18,
              color: const Color(0xFF8AB4F8),
            ),
            const SizedBox(width: 8),
            Text(
              name,
              style: TextStyle(
                fontSize: isSmall ? 11 : 13,
                color: isDark
                    ? Colors.deepPurple[200]
                    : Colors.deepPurple.shade700,
                fontWeight: FontWeight.w500,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
