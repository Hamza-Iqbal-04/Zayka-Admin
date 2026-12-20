import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Models/expense_model.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../services/expenses/expense_service.dart';
import '../../main.dart'; // UserScopeService
import 'package:intl/intl.dart';
import '../../services/upload/document_upload_service.dart';
import '../../constants.dart';
import '../../utils/currency_formatter.dart';

class ExpensePaymentDialog extends StatefulWidget {
  final ExpenseModel expense;
  const ExpensePaymentDialog({super.key, required this.expense});

  @override
  State<ExpensePaymentDialog> createState() => _ExpensePaymentDialogState();
}

class _ExpensePaymentDialogState extends State<ExpensePaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _amountController;
  late TextEditingController _notesController;
  DateTime _paymentDate = DateTime.now();
  bool _isLoading = false;
  static const List<String> _paymentMethodOptions = [
    'Cash',
    'Bank Transfer',
    'Company Card',
    'Cheque',
    'Petty Cash',
    'Online / UPI',
  ];
  String _paymentMethod = 'Cash';
  int _cycles = 1;
  final List<UploadedDocument> _attachments = [];

  DateTime _simulateNextDate(DateTime baseDate, ExpenseFrequency frequency) {
    return ExpenseService.nextDueDateForFrequency(baseDate, frequency);
  }

  String _generateCoverageNotes(int cycles) {
    if (widget.expense.frequency == ExpenseFrequency.oneTime || cycles <= 0)
      return '';

    List<String> covered = [];
    DateTime current = widget.expense.nextDueDate ?? widget.expense.startDate;

    for (int i = 0; i < cycles; i++) {
      covered.add(DateFormat('MMM yyyy').format(current));
      current = _simulateNextDate(current, widget.expense.frequency);
    }

    return 'Covers: ${covered.join(', ')}';
  }

  @override
  void initState() {
    super.initState();
    final balanceDue =
        _doubleFromValue(widget.expense.extraFields['balanceDue']);
    final defaultAmount = balanceDue > 0 ? balanceDue : widget.expense.amount;
    _amountController =
        TextEditingController(text: defaultAmount.toStringAsFixed(2));
    _notesController = TextEditingController();
    final existingMethod =
        widget.expense.extraFields['paymentMethod']?.toString() ?? 'Cash';
    _paymentMethod = _paymentMethodOptions.contains(existingMethod)
        ? existingMethod
        : 'Cash';
  }

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _paymentDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      builder: (context, child) => Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).brightness == Brightness.dark
                ? const ColorScheme.dark(
                    primary: Color(0xFF8AB4F8),
                    onPrimary: Colors.white,
                    surface: Color(0xFF1E1E1E),
                    onSurface: Colors.white,
                  )
                : const ColorScheme.light(
                    primary: Color(0xFF8AB4F8),
                    onPrimary: Colors.white,
                    onSurface: Color(0xFF8AB4F8),
                  ),
          ),
          child: child!),
    );
    if (picked != null) {
      setState(() => _paymentDate = picked);
    }
  }

  String _friendlyPaymentError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    if (text.contains('permission-denied') || text.contains('PERMISSION')) {
      return 'You do not have permission to record this payment.';
    }
    if (text.contains('unavailable') || text.contains('offline')) {
      return 'Network unavailable. Please check your connection and try again.';
    }
    if (text.isEmpty || text.contains('FirebaseException')) {
      return 'Could not record payment right now. Please try again.';
    }
    return text;
  }

  void _submit() async {
    if (_isLoading) return;
    if (!ExpenseService.canRecordPayment(widget.expense)) {
      showAppErrorDialog(
        context,
        Exception('This expense cannot receive another payment.'),
      );
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    final amount =
        double.tryParse(_amountController.text.replaceAll(',', '').trim());
    if (amount == null || amount <= 0 || amount.isNaN || amount.isInfinite) {
      showAppErrorDialog(
        context,
        Exception('Please enter a valid payment amount greater than zero.'),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final userScope = context.read<UserScopeService>();
      final service = context.read<ExpenseService>();

      final cyclesText = _generateCoverageNotes(_cycles);
      final userNotes = _notesController.text.trim();
      final finalNotes = cyclesText.isNotEmpty
          ? (userNotes.isNotEmpty ? '$cyclesText. $userNotes' : cyclesText)
          : (userNotes.isEmpty ? null : userNotes);

      final payment = ExpensePayment(
        id: FirebaseFirestore.instance
            .collection(AppConstants.collectionExpenses)
            .doc()
            .id,
        amount: amount,
        paidAt: _paymentDate,
        paidBy: userScope.userIdentifier,
        paidByName: userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : userScope.userIdentifier,
        paymentMethod: _paymentMethod,
        notes: finalNotes,
        attachments: _attachments.map((a) => a.toMap()).toList(),
      );

      await service.recordPayment(widget.expense.id, payment,
          cyclesPaid: _cycles);

      if (mounted) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception(_friendlyPaymentError(e)));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  double _doubleFromValue(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final canRecordPayment = ExpenseService.canRecordPayment(widget.expense);

    return PopScope(
      canPop: !_isLoading,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.payment, color: Color(0xFF8AB4F8)),
            const SizedBox(width: 8),
            const Text('Record Payment'),
          ],
        ),
        content: SizedBox(
          width: (MediaQuery.sizeOf(context).width - 64)
              .clamp(280.0, 420.0)
              .toDouble(),
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                Text('Paying: ${widget.expense.title}',
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).textTheme.bodyLarge?.color)),
                const SizedBox(height: 12),
                if (!canRecordPayment) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.withOpacity(0.3)),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.lock_outline,
                            color: Colors.orange, size: 18),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'This expense is closed, voided, or needs manager review.',
                            style: TextStyle(fontSize: 12, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (widget.expense.branchIds.length > 1) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.withOpacity(0.3)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline, color: Colors.orange, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'This expense is shared across ${widget.expense.branchIds.length} branches. Please enter the TOTAL payment amount. It will automatically be split/prorated.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).brightness == Brightness.dark
                                  ? Colors.orange.shade300
                                  : Colors.orange.shade800,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                _buildAttachmentsSection(userScope,
                    enabled: canRecordPayment && !_isLoading),
                const SizedBox(height: 16),
                if (widget.expense.frequency != ExpenseFrequency.oneTime) ...[
                  Row(children: [
                    const Text('Cycles Paid: '),
                    const SizedBox(width: 8),
                    DropdownButton<int>(
                      value: _cycles,
                      isDense: true,
                      items: List.generate(
                          12,
                          (i) => DropdownMenuItem(
                              value: i + 1, child: Text('${i + 1}'))),
                      onChanged: !canRecordPayment || _isLoading
                          ? null
                          : (v) {
                              if (v != null) {
                                setState(() {
                                  _cycles = v;
                                  final balanceDue = _doubleFromValue(
                                      widget.expense.extraFields['balanceDue']);
                                  final cycleAmount = widget.expense.amount;
                                  final totalToPay = _cycles == 1
                                      ? (balanceDue > 0
                                          ? balanceDue
                                          : cycleAmount)
                                      : ((balanceDue > 0
                                              ? balanceDue
                                              : cycleAmount) +
                                          (cycleAmount * (_cycles - 1)));
                                  _amountController.text =
                                      totalToPay.toStringAsFixed(2);
                                });
                              }
                            },
                      dropdownColor:
                          Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF303134)
                              : Colors.white,
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Text(_generateCoverageNotes(_cycles),
                      style: const TextStyle(
                          color: Color(0xFF8AB4F8),
                          fontSize: 13,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 16),
                ],
                TextFormField(
                  controller: _amountController,
                  enabled: canRecordPayment && !_isLoading,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'Amount Paid (${AppConstants.currencySymbol.trim()})',
                    prefixText: AppConstants.currencySymbol,
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return 'Required';
                    final val = double.tryParse(v.replaceAll(',', '').trim());
                    if (val == null || val.isNaN || val.isInfinite) {
                      return 'Invalid number';
                    }
                    if (val <= 0) return 'Must be > 0';
                    final policy = ExpenseMutationPolicy.fromExpense(widget.expense);
                    final isBalanceTracked = policy.isSourceLinked ||
                        widget.expense.frequency == ExpenseFrequency.oneTime;
                    if (isBalanceTracked) {
                      if (val > policy.balanceDue + 0.01) {
                        return 'Exceeds remaining balance of ${CurrencyFormatter.format(policy.balanceDue)}';
                      }
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  value: _paymentMethod,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Payment Method',
                    prefixIcon: Icon(Icons.account_balance_wallet_outlined, size: 18),
                  ),
                  items: _paymentMethodOptions
                      .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                      .toList(),
                  onChanged: !canRecordPayment || _isLoading
                      ? null
                      : (v) {
                          if (v != null) setState(() => _paymentMethod = v);
                        },
                ),
                const SizedBox(height: 16),
                InkWell(
                  onTap: canRecordPayment && !_isLoading ? _pickDate : null,
                  child: InputDecorator(
                    decoration:
                        const InputDecoration(labelText: 'Payment Date'),
                    child: Text(DateFormat('MMM dd, yyyy').format(_paymentDate),
                        style: TextStyle(
                            color:
                                Theme.of(context).textTheme.bodyLarge?.color)),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _notesController,
                  enabled: canRecordPayment && !_isLoading,
                  maxLines: 2,
                  decoration: const InputDecoration(
                      labelText: 'Notes / Reference Number'),
                ),
              ],
            ),
          ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: _isLoading ? null : () => Navigator.pop(context),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: _isLoading || !canRecordPayment ? null : _submit,
            child: _isLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2))
                : const Text('Record'),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachmentsSection(UserScopeService userScope,
      {bool enabled = true}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Receipts',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            TextButton.icon(
              onPressed: _isLoading || !enabled
                  ? null
                  : () async {
                      final doc =
                          await DocumentUploadService().pickAndUploadDocument(
                        context: context,
                        storageFolder:
                            'expenses/${userScope.userIdentifier}/payments',
                      );
                      if (doc != null && mounted) {
                        setState(() => _attachments.add(doc));
                      }
                    },
              icon: const Icon(Icons.add_link, size: 18),
              label: Text('Attach',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(context).primaryColor)),
            ),
          ],
        ),
        if (_attachments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8.0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _attachments.asMap().entries.map((entry) {
                final index = entry.key;
                final doc = entry.value;
                return Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF8AB4F8).withOpacity(0.1)
                        : Colors.deepPurple.shade50,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                        color: const Color(0xFF8AB4F8).withOpacity(0.2)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        ['jpg', 'jpeg', 'png']
                                .contains(doc.extension.toLowerCase())
                            ? Icons.image
                            : (doc.extension.toLowerCase() == 'pdf'
                                ? Icons.picture_as_pdf
                                : Icons.insert_drive_file),
                        size: 14,
                        color: const Color(0xFF8AB4F8),
                      ),
                      const SizedBox(width: 4),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 80),
                        child: Text(
                          doc.fileName,
                          style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Colors.deepPurple[200]
                                  : Colors.black87),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: () =>
                            setState(() => _attachments.removeAt(index)),
                        child: const Icon(Icons.close,
                            size: 14, color: Colors.grey),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
      ],
    );
  }
}
