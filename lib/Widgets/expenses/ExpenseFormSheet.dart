import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Models/expense_model.dart';
import '../../Models/IngredientModel.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../services/expenses/expense_service.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/inventory/inventory_service.dart';
import '../../main.dart'; // UserScopeService
import 'package:intl/intl.dart';
import '../../services/upload/document_upload_service.dart';
import '../../constants.dart';
import 'PurchasedIngredientPicker.dart';
import '../../theme/app_theme_tokens.dart';

class ExpenseFormSheet extends StatefulWidget {
  final ExpenseModel? expenseToEdit;
  const ExpenseFormSheet({super.key, this.expenseToEdit});

  @override
  State<ExpenseFormSheet> createState() => _ExpenseFormSheetState();
}

class _ExpenseFormSheetState extends State<ExpenseFormSheet> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _titleController;
  late TextEditingController _amountController;
  late TextEditingController _vendorController;
  late TextEditingController _vendorContactController;
  late TextEditingController _descriptionController;
  late TextEditingController _taxInvoiceNumberController;

  static const List<String> _paymentMethodOptions = [
    'Cash',
    'Bank Transfer',
    'Company Card',
    'Cheque',
    'Petty Cash',
    'Online / UPI',
  ];
  String _paymentMethod = 'Cash';

  ExpenseCategory _category = ExpenseCategory.other;
  ExpenseFrequency _frequency = ExpenseFrequency.oneTime;
  ExpenseStatus _status = ExpenseStatus.active;
  DateTime _startDate = DateTime.now();
  List<String> _selectedBranchIds = [];
  List<UploadedDocument> _attachments = [];

  List<ExpensePurchasedIngredient> _purchasedIngredients = [];
  List<IngredientModel> _availableIngredients = [];

  bool _isLoading = false;
  bool _branchSelectionInitialized = false;

  @override
  void initState() {
    super.initState();
    final e = widget.expenseToEdit;
    final extra = e?.extraFields ?? {};
    _titleController = TextEditingController(text: e?.title ?? '');
    _amountController =
        TextEditingController(text: e != null ? e.amount.toString() : '');
    _vendorController = TextEditingController(text: e?.vendorName ?? '');
    _vendorContactController =
        TextEditingController(text: e?.vendorContact ?? '');
    _descriptionController = TextEditingController(text: e?.description ?? '');
    _taxInvoiceNumberController = TextEditingController(
      text: extra['taxInvoiceNumber']?.toString() ?? '',
    );
    _paymentMethod = extra['paymentMethod']?.toString() ?? 'Cash';
    if (!_paymentMethodOptions.contains(_paymentMethod)) {
      _paymentMethod = 'Cash';
    }

    if (e != null) {
      _category = e.category;
      _frequency = e.frequency;
      _status = e.status;
      _startDate = e.startDate;
      _attachments =
          e.attachments.map((a) => UploadedDocument.fromMap(a)).toList();
      _purchasedIngredients = List.from(e.purchasedIngredients);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_branchSelectionInitialized) return;
    _branchSelectionInitialized = true;

    final e = widget.expenseToEdit;
    if (e != null && e.branchIds.isNotEmpty) {
      _selectedBranchIds = _normalizeBranchIds(e.branchIds);
    } else {
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final selectedBranchId = branchFilter.selectedBranchId;
      if (selectedBranchId != null &&
          selectedBranchId != BranchFilterService.allBranchesValue) {
        _selectedBranchIds = [selectedBranchId];
      } else if (userScope.branchIds.length == 1) {
        _selectedBranchIds = [userScope.branchIds.first];
      } else {
        _selectedBranchIds = _normalizeBranchIds(userScope.branchIds);
      }
    }
    _fetchAvailableIngredients(_selectedBranchIds);
  }

  Future<void> _fetchAvailableIngredients(List<String> branchIds) async {
    if (branchIds.isEmpty) return;
    try {
      final inventoryService = InventoryService();
      final list = await inventoryService.getIngredients(branchIds);
      if (mounted) {
        setState(() {
          _availableIngredients = list;
        });
      }
    } catch (e) {
      debugPrint('Error fetching ingredients for branch: $e');
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _amountController.dispose();
    _vendorController.dispose();
    _vendorContactController.dispose();
    _descriptionController.dispose();
    _taxInvoiceNumberController.dispose();
    super.dispose();
  }

  Future<void> _pickStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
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
      setState(() => _startDate = picked);
    }
  }

  DateTime? _calculateInitialNextDueDate(
      DateTime start, ExpenseFrequency freq) {
    if (freq == ExpenseFrequency.oneTime) return null;
    return start; // if it starts today, the next due date is today.
  }

  String _friendlyFormError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    if (text.contains('permission-denied') || text.contains('PERMISSION')) {
      return 'You do not have permission to save this expense.';
    }
    if (text.contains('unavailable') || text.contains('offline')) {
      return 'Network unavailable. Please check your connection and try again.';
    }
    if (text.isEmpty || text.contains('FirebaseException')) {
      return 'Could not save this expense right now. Please try again.';
    }
    return text;
  }

  void _save() async {
    if (_isLoading) return;
    final editPolicy = widget.expenseToEdit == null
        ? null
        : ExpenseMutationPolicy.fromExpense(widget.expenseToEdit!);
    if (editPolicy?.canEditNotesAndAttachments == false) {
      showAppErrorDialog(
        context,
        Exception('This expense is cancelled or voided and cannot be edited.'),
      );
      return;
    }
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      final userScope = context.read<UserScopeService>();
      final service = context.read<ExpenseService>();

      final amount =
          double.tryParse(_amountController.text.replaceAll(',', '').trim()) ??
              0.0;
      final selectedBranchIds = _resolveSelectedBranchIds(userScope);

      if (_purchasedIngredients.isNotEmpty && selectedBranchIds.length > 1) {
        throw Exception(
          'Ingredient stock update requires selecting a single branch for this expense. Please select one branch.',
        );
      }

      if (widget.expenseToEdit == null) {
        // Create
        final newExpense = ExpenseModel(
          id: '',
          title: _titleController.text.trim(),
          description: _descriptionController.text.trim(),
          category: _category,
          frequency: _frequency,
          amount: amount,
          status: _frequency == ExpenseFrequency.oneTime
              ? ExpenseStatus.active
              : _status,
          startDate: _startDate,
          nextDueDate: _calculateInitialNextDueDate(_startDate, _frequency),
          branchIds: selectedBranchIds,
          createdBy: userScope.userIdentifier,
          createdByName: userScope.userEmail.isNotEmpty
              ? userScope.userEmail
              : userScope.userIdentifier,
          createdAt: DateTime.now(),
          vendorName: _vendorController.text.trim().isEmpty
              ? null
              : _vendorController.text.trim(),
          vendorContact: _vendorContactController.text.trim().isEmpty
              ? null
              : _vendorContactController.text.trim(),
          attachments: _attachments.map((a) => a.toMap()).toList(),
          isRecurring: _frequency != ExpenseFrequency.oneTime,
          purchasedIngredients: _purchasedIngredients,
          extraFields: {
            'paymentMethod': _paymentMethod,
            'taxInvoiceNumber': _taxInvoiceNumberController.text.trim(),
          },
        );

        if (_purchasedIngredients.isNotEmpty) {
          final shouldProceed = await showDialog<bool>(
            context: context,
            builder: (ctx) {
              final colors = ctx.appColors;
              return AlertDialog(
                backgroundColor: colors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: colors.border),
                ),
                title: Row(
                  children: [
                    Icon(Icons.inventory_2_outlined, color: colors.primary),
                    const SizedBox(width: 8),
                    Text('Update Inventory Stock?',
                        style: TextStyle(color: colors.textPrimary)),
                  ],
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Saving this expense will directly add the following purchased ingredients to inventory stock:',
                      style: TextStyle(color: colors.textSecondary),
                    ),
                    const SizedBox(height: 12),
                    ..._purchasedIngredients.map(
                      (item) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• ${item.ingredientName}: +${item.quantity.toStringAsFixed(item.quantity.truncateToDouble() == item.quantity ? 0 : 2)} ${item.unit}',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text('Cancel',
                        style: TextStyle(color: colors.textMuted)),
                  ),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.primary,
                      foregroundColor: colors.buttonText,
                    ),
                    child: const Text('Confirm & Save'),
                  ),
                ],
              );
            },
          );
          if (shouldProceed != true) {
            if (mounted) setState(() => _isLoading = false);
            return;
          }
          if (!mounted) return;

          final ingService = context.read<IngredientService>();
          final stockErrors = await service.addExpenseWithStockUpdate(
            newExpense,
            ingredientService: ingService,
            recordedBy: userScope.userIdentifier,
            recordedByName: userScope.displayName.isNotEmpty
                ? userScope.displayName
                : userScope.userEmail,
            recordedByEmail: userScope.userEmail,
            recordedByUid: userScope.userIdentifier,
          );
          if (stockErrors.isNotEmpty && mounted) {
            await showDialog<void>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.orange),
                    SizedBox(width: 8),
                    Expanded(child: Text('Expense Saved — Stock Warning')),
                  ],
                ),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'The expense was saved, but some ingredient stock updates failed. Please review inventory manually:',
                      ),
                      const SizedBox(height: 10),
                      ...stockErrors.map((err) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text('• $err',
                                style: const TextStyle(fontSize: 13)),
                          )),
                    ],
                  ),
                ),
                actions: [
                  ElevatedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK'),
                  ),
                ],
              ),
            );
          }
        } else {
          await service.addExpense(newExpense);
        }
      } else {
        // Update
        final oldExpense = widget.expenseToEdit!;
        final isOneTime = _frequency == ExpenseFrequency.oneTime;
        DateTime? nextDueDate = oldExpense.nextDueDate;
        bool clearNextDueDate = false;
        if (isOneTime) {
          nextDueDate = null;
          clearNextDueDate = true;
        } else if (oldExpense.startDate != _startDate ||
            oldExpense.frequency != _frequency) {
          nextDueDate = _calculateInitialNextDueDate(_startDate, _frequency);
        }
        final trimmedVendor = _vendorController.text.trim();
        final trimmedContact = _vendorContactController.text.trim();
        final trimmedDesc = _descriptionController.text.trim();
        final updated = oldExpense.copyWith(
          title: _titleController.text.trim(),
          description: trimmedDesc.isEmpty ? null : trimmedDesc,
          clearDescription: trimmedDesc.isEmpty,
          category: _category,
          frequency: _frequency,
          amount: amount,
          status: _status,
          startDate: _startDate,
          nextDueDate: nextDueDate,
          clearNextDueDate: clearNextDueDate,
          vendorName: trimmedVendor.isEmpty ? null : trimmedVendor,
          clearVendorName: trimmedVendor.isEmpty,
          vendorContact: trimmedContact.isEmpty ? null : trimmedContact,
          clearVendorContact: trimmedContact.isEmpty,
          attachments: _attachments.map((a) => a.toMap()).toList(),
          branchIds: selectedBranchIds,
          isRecurring: !isOneTime,
          purchasedIngredients: _purchasedIngredients,
          extraFields: {
            ...oldExpense.extraFields,
            'paymentMethod': _paymentMethod,
            'taxInvoiceNumber': _taxInvoiceNumberController.text.trim(),
          },
        );
        await service.updateExpense(
          oldExpense.id,
          updated,
          updatedBy: userScope.userIdentifier,
          updatedByName: userScope.displayName.isNotEmpty
              ? userScope.displayName
              : (userScope.userEmail.isNotEmpty
                  ? userScope.userEmail
                  : userScope.userIdentifier),
        );
      }

      if (mounted) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception(_friendlyFormError(e)));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  String _capitalize(String value) =>
      value.isNotEmpty ? '${value[0].toUpperCase()}${value.substring(1)}' : '';

  List<String> _resolveSelectedBranchIds(UserScopeService userScope) {
    final selected = _normalizeBranchIds(_selectedBranchIds);
    if (selected.isNotEmpty) return selected;

    final branchFilter = context.read<BranchFilterService>();
    final selectedBranchId = branchFilter.selectedBranchId;
    if (selectedBranchId != null &&
        selectedBranchId != BranchFilterService.allBranchesValue) {
      return _normalizeBranchIds([selectedBranchId]);
    }
    return _normalizeBranchIds(userScope.branchIds);
  }

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  Widget _buildBranchSelector(
    UserScopeService userScope,
    BranchFilterService branchFilter,
    {bool enabled = true}
  ) {
    final availableIds = {
      ...userScope.branchIds,
      if (userScope.isSuperAdmin && userScope.branchIds.isEmpty)
        ...branchFilter.branchNames.keys,
      ..._selectedBranchIds,
    };
    final branchIds = _normalizeBranchIds(availableIds);
    final selectedValue = _selectedBranchIds.isNotEmpty &&
            branchIds.contains(_selectedBranchIds.first)
        ? _selectedBranchIds.first
        : null;
    final colors = context.appColors;
    final branchItems = SafeDropdown.uniqueItems(
      branchIds.map(
        (branchId) => DropdownMenuItem<String>(
          value: branchId,
          child: Text(
            branchFilter.getBranchName(branchId),
            style: TextStyle(color: colors.textPrimary),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );

    return DropdownButtonFormField<String>(
      value: SafeDropdown.value(selectedValue, branchItems),
      isExpanded: true,
      dropdownColor: colors.surface,
      decoration: const InputDecoration(labelText: 'Branch *'),
      items: branchItems,
      validator: (value) =>
          value == null || value.isEmpty ? 'Select a branch' : null,
      onChanged: enabled
          ? (value) {
              setState(() {
                _selectedBranchIds = value == null ? [] : [value];
              });
              if (value != null) {
                _fetchAvailableIngredients([value]);
              }
            }
          : null,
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
            const Text('Attachments',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            TextButton.icon(
              onPressed: _isLoading || !enabled
                  ? null
                  : () async {
                      final doc =
                          await DocumentUploadService().pickAndUploadDocument(
                        context: context,
                        storageFolder: 'expenses/${userScope.userIdentifier}',
                      );
                      if (doc != null && mounted) {
                        setState(() => _attachments.add(doc));
                      }
                    },
              icon: const Icon(Icons.add_link),
              label: const Text('Add Document'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_attachments.isEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            width: double.infinity,
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? Colors.white.withOpacity(0.05)
                  : Colors.grey.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: Text('No documents attached.',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 13)),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _attachments.asMap().entries.map((entry) {
              final index = entry.key;
              final doc = entry.value;
              final isImage =
                  ['jpg', 'jpeg', 'png'].contains(doc.extension.toLowerCase());

              return Container(
                width: 140,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF303134)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                      color: const Color(0xFF8AB4F8).withOpacity(0.2)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        InkWell(
                          onTap: enabled
                              ? () =>
                                  setState(() => _attachments.removeAt(index))
                              : null,
                          child: Icon(Icons.cancel,
                              size: 18, color: Theme.of(context).hintColor),
                        ),
                      ],
                    ),
                    Icon(
                      isImage
                          ? Icons.image
                          : (doc.extension.toLowerCase() == 'pdf'
                              ? Icons.picture_as_pdf
                              : Icons.insert_drive_file),
                      color: const Color(0xFF8AB4F8),
                      size: 32,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      doc.fileName,
                      style: const TextStyle(fontSize: 11),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();

    final theme = Theme.of(context);
    final editPolicy = widget.expenseToEdit == null
        ? null
        : ExpenseMutationPolicy.fromExpense(widget.expenseToEdit!);
    final coreLocked = editPolicy != null && !editPolicy.canEditCoreFields;
    final readOnlyAll =
        editPolicy != null && !editPolicy.canEditNotesAndAttachments;

    final colors = context.appColors;

    return PopScope(
        canPop: !_isLoading,
        child: Drawer(
          width: MediaQuery.sizeOf(context).width.clamp(280.0, 520.0).toDouble(),
          backgroundColor: colors.surface,
          shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.horizontal(left: Radius.circular(20))),
          child: SafeArea(
            child: Column(
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.all(20.0),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                            color: colors.primary.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8)),
                        child: Icon(Icons.receipt_long,
                            color: colors.primary),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        widget.expenseToEdit == null
                            ? 'New Expense'
                            : (readOnlyAll ? 'Expense Details' : 'Edit Expense'),
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: colors.textPrimary),
                      ),
                      const Spacer(),
                      IconButton(
                          icon: Icon(Icons.close, color: colors.textMuted),
                          onPressed:
                              _isLoading ? null : () => Navigator.pop(context)),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),

                // Form Content
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (coreLocked || readOnlyAll) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.orange.withOpacity(0.10),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.orange.withOpacity(0.28),
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Icon(Icons.lock_outline,
                                      color: Colors.orange, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      readOnlyAll
                                          ? 'This expense is kept for audit history and cannot be changed.'
                                          : '${editPolicy.sourceLabel} is owned by its source module. Only notes and attachments can be updated here.',
                                      style: TextStyle(
                                        color: theme.textTheme.bodyMedium?.color,
                                        fontSize: 13,
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          TextFormField(
                            controller: _titleController,
                            enabled: !coreLocked && !readOnlyAll,
                            decoration: const InputDecoration(
                                labelText: 'Expense Title*',
                                hintText: 'e.g. Monthly Rent'),
                            validator: (v) =>
                                v == null || v.trim().isEmpty ? 'Required' : null,
                          ),
                          const SizedBox(height: 16),
                          _buildBranchSelector(userScope, branchFilter,
                              enabled: !coreLocked && !readOnlyAll),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  controller: _amountController,
                                  enabled: !coreLocked && !readOnlyAll,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                          decimal: true),
                                  decoration: InputDecoration(
                                      labelText: 'Amount (${AppConstants.currencySymbol.trim()})*',
                                      prefixText: AppConstants.currencySymbol),
                                  validator: (v) {
                                    if (v == null || v.trim().isEmpty)
                                      return 'Required';
                                    final amount = double.tryParse(
                                        v.replaceAll(',', '').trim());
                                    if (amount == null) return 'Invalid number';
                                    if (amount <= 0) return 'Must be > 0';
                                    return null;
                                  },
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child:
                                    DropdownButtonFormField<ExpenseFrequency>(
                                  value: _frequency,
                                  dropdownColor: colors.surface,
                                  decoration: const InputDecoration(
                                      labelText: 'Frequency'),
                                  items: ExpenseFrequency.values
                                      .map((f) => DropdownMenuItem(
                                          value: f,
                                          child: Text(_capitalize(f.name),
                                              style: TextStyle(
                                                  color: colors.textPrimary))))
                                      .toList(),
                                  onChanged: coreLocked || readOnlyAll
                                      ? null
                                      : (v) =>
                                          setState(() => _frequency = v!),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<ExpenseCategory>(
                                  value: _category,
                                  dropdownColor: colors.surface,
                                  decoration: const InputDecoration(
                                      labelText: 'Category'),
                                  items: ExpenseCategory.values
                                      .map((c) => DropdownMenuItem(
                                          value: c,
                                          child: Text(_capitalize(c.name),
                                              style: TextStyle(
                                                  color: colors.textPrimary))))
                                      .toList(),
                                  onChanged: coreLocked || readOnlyAll
                                      ? null
                                      : (v) =>
                                          setState(() => _category = v!),
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: InkWell(
                                  onTap: coreLocked || readOnlyAll
                                      ? null
                                      : _pickStartDate,
                                  child: InputDecorator(
                                    decoration: const InputDecoration(
                                        labelText: 'Start / Due Date'),
                                    child: Text(
                                        DateFormat('MMM dd, yyyy')
                                            .format(_startDate),
                                        style: TextStyle(
                                            color: colors.textPrimary)),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (widget.expenseToEdit != null) ...[
                            DropdownButtonFormField<ExpenseStatus>(
                              value: _status,
                              isExpanded: true,
                              dropdownColor: colors.surface,
                              decoration:
                                  const InputDecoration(labelText: 'Status'),
                              items: ExpenseStatus.values
                                  .where((s) =>
                                      s != ExpenseStatus.cancelled ||
                                      _status == ExpenseStatus.cancelled)
                                  .map((s) => DropdownMenuItem(
                                      value: s,
                                      child: Text(_capitalize(s.name),
                                          style: TextStyle(
                                              color: colors.textPrimary))))
                                  .toList(),
                              onChanged: coreLocked || readOnlyAll
                                  ? null
                                  : (v) => setState(() => _status = v!),
                            ),
                            const SizedBox(height: 16),
                          ],
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  controller: _vendorController,
                                  enabled: !coreLocked && !readOnlyAll,
                                  decoration: const InputDecoration(
                                    labelText: 'Vendor / Payee',
                                    hintText: 'e.g. Gulf Rentals Co.',
                                    prefixIcon:
                                        Icon(Icons.store_outlined, size: 18),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: TextFormField(
                                  controller: _vendorContactController,
                                  enabled: !coreLocked && !readOnlyAll,
                                  keyboardType: TextInputType.phone,
                                  decoration: const InputDecoration(
                                    labelText: 'Vendor Contact',
                                    hintText: 'e.g. +974 5555 0000',
                                    prefixIcon:
                                        Icon(Icons.phone_outlined, size: 18),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  value: _paymentMethod,
                                  isExpanded: true,
                                  dropdownColor: colors.surface,
                                  decoration: InputDecoration(
                                    labelText: 'Payment Method',
                                    prefixIcon: Icon(Icons.payment_outlined,
                                        size: 18, color: colors.primary),
                                  ),
                                  items: _paymentMethodOptions
                                      .map((m) => DropdownMenuItem(
                                            value: m,
                                            child: Text(m,
                                                style: TextStyle(
                                                    color: colors.textPrimary)),
                                          ))
                                      .toList(),
                                  onChanged: coreLocked || readOnlyAll
                                      ? null
                                      : (v) {
                                          if (v != null) {
                                            setState(() => _paymentMethod = v);
                                          }
                                        },
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: TextFormField(
                                  controller: _taxInvoiceNumberController,
                                  enabled: !coreLocked && !readOnlyAll,
                                  decoration: InputDecoration(
                                    labelText: 'Tax Invoice / Bill #',
                                    hintText: 'e.g. INV-2024-001',
                                    prefixIcon: Icon(Icons.tag,
                                        size: 18, color: colors.primary),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _descriptionController,
                            enabled: !readOnlyAll,
                            maxLines: 3,
                            decoration: const InputDecoration(
                                labelText: 'Description / Notes'),
                          ),
                          const SizedBox(height: 24),
                          Divider(color: theme.dividerColor),
                          const SizedBox(height: 16),
                          if (_purchasedIngredients.isNotEmpty &&
                              _selectedBranchIds.length > 1) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.amber.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                    color: Colors.amber.withOpacity(0.4)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.warning_amber_rounded,
                                      color: Colors.amber, size: 20),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Ingredient stock update requires selecting a single branch. Select one branch to update inventory.',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: theme.textTheme.bodyMedium?.color),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          PurchasedIngredientPicker(
                            availableIngredients: _availableIngredients,
                            items: _purchasedIngredients,
                            enabled: widget.expenseToEdit == null && !readOnlyAll,
                            onChanged: (newItems) {
                              setState(() {
                                _purchasedIngredients = newItems;
                              });
                            },
                          ),
                          const SizedBox(height: 24),
                          Divider(color: theme.dividerColor),
                          const SizedBox(height: 16),
                          _buildAttachmentsSection(userScope,
                              enabled: !readOnlyAll),
                        ],
                      ),
                    ),
                  ),
                ),

                // Footer
                Divider(height: 1, color: theme.dividerColor),
                Padding(
                  padding: const EdgeInsets.all(20.0),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _save,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.buttonText,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  color: Colors.white, strokeWidth: 2))
                          : Text(
                              widget.expenseToEdit == null
                                  ? 'Save Expense'
                                  : (readOnlyAll ? 'Read Only' : 'Update Expense'),
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.bold)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ));
  }
}
