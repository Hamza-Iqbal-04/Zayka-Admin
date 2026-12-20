import 'package:flutter/material.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/expense_model.dart';
import '../../utils/currency_formatter.dart';
import '../SafeDropdown.dart';
import '../../theme/app_theme_tokens.dart';

class PurchasedIngredientPicker extends StatefulWidget {
  final List<IngredientModel> availableIngredients;
  final List<ExpensePurchasedIngredient> items;
  final ValueChanged<List<ExpensePurchasedIngredient>> onChanged;
  final bool enabled;

  const PurchasedIngredientPicker({
    super.key,
    required this.availableIngredients,
    required this.items,
    required this.onChanged,
    this.enabled = true,
  });

  @override
  State<PurchasedIngredientPicker> createState() =>
      _PurchasedIngredientPickerState();
}

class _PurchasedIngredientPickerState
    extends State<PurchasedIngredientPicker> {
  Future<void> _addItem() async {
    if (widget.availableIngredients.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No active ingredients available for this branch.'),
        ),
      );
      return;
    }

    final result = await showDialog<ExpensePurchasedIngredient>(
      context: context,
      builder: (_) => _AddPurchasedIngredientDialog(
        availableIngredients: widget.availableIngredients,
      ),
    );

    if (result != null && mounted) {
      final updated = List<ExpensePurchasedIngredient>.from(widget.items);
      final existingIndex =
          updated.indexWhere((i) => i.ingredientId == result.ingredientId);
      if (existingIndex >= 0) {
        updated[existingIndex] = updated[existingIndex].copyWith(
          quantity: updated[existingIndex].quantity + result.quantity,
          unitCost: result.unitCost ?? updated[existingIndex].unitCost,
          expiryDate: result.expiryDate ?? updated[existingIndex].expiryDate,
          batchNumber: result.batchNumber ?? updated[existingIndex].batchNumber,
        );
      } else {
        updated.add(result);
      }
      widget.onChanged(updated);
    }
  }

  void _removeItem(int index) {
    final updated = List<ExpensePurchasedIngredient>.from(widget.items)
      ..removeAt(index);
    widget.onChanged(updated);
  }

  Future<void> _editQty(int index) async {
    if (!widget.enabled) return;
    final item = widget.items[index];

    final newQty = await showDialog<double>(
      context: context,
      builder: (_) => _EditIngredientQuantityDialog(item: item),
    );

    if (newQty != null && mounted && newQty > 0) {
      final updated = List<ExpensePurchasedIngredient>.from(widget.items);
      updated[index] = item.copyWith(quantity: newQty);
      widget.onChanged(updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final isDark = theme.brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.inventory_2_outlined,
                          size: 18, color: colors.primary),
                      const SizedBox(width: 6),
                      const Flexible(
                        child: Text(
                          'Purchased Ingredients',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 15),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Updates inventory stock directly when expense is saved',
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.textTheme.bodyMedium?.color
                          ?.withValues(alpha: 0.65),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.enabled)
              TextButton.icon(
                onPressed: _addItem,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add Ingredient'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (widget.items.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
            width: double.infinity,
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.03)
                  : Colors.grey.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.dividerColor),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline,
                    size: 16,
                    color: theme.textTheme.bodyMedium?.color
                        ?.withValues(alpha: 0.5)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'No ingredients linked to this expense (Optional)',
                    style: TextStyle(
                      fontSize: 13,
                      color: theme.textTheme.bodyMedium?.color
                          ?.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.02)
                  : Colors.grey.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.dividerColor),
            ),
            child: ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: widget.items.length,
              separatorBuilder: (context, index) =>
                  Divider(height: 1, color: theme.dividerColor),
              itemBuilder: (context, index) {
                final item = widget.items[index];
                return ListTile(
                  dense: true,
                  title: Text(
                    item.ingredientName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.unitCost != null && item.unitCost! > 0
                            ? 'Unit cost: ${CurrencyFormatter.format(item.unitCost!)}'
                            : 'Unit: ${item.unit}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      if (item.expiryDate != null || item.batchNumber != null)
                        Text(
                          [
                            if (item.expiryDate != null)
                              'Exp: ${item.expiryDate!.year}-${item.expiryDate!.month.toString().padLeft(2, '0')}-${item.expiryDate!.day.toString().padLeft(2, '0')}',
                            if (item.batchNumber != null)
                              'Batch: ${item.batchNumber}',
                          ].join(' | '),
                          style:
                              const TextStyle(fontSize: 10, color: Colors.grey),
                        ),
                    ],
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: widget.enabled ? () => _editQty(index) : null,
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '+${item.quantity.toStringAsFixed(item.quantity.truncateToDouble() == item.quantity ? 0 : 2)} ${item.unit}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: colors.primary,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                      if (widget.enabled) ...[
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.delete_outline,
                              size: 18, color: Colors.redAccent),
                          onPressed: () => _removeItem(index),
                          tooltip: 'Remove',
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _AddPurchasedIngredientDialog extends StatefulWidget {
  final List<IngredientModel> availableIngredients;

  const _AddPurchasedIngredientDialog({
    required this.availableIngredients,
  });

  @override
  State<_AddPurchasedIngredientDialog> createState() =>
      _AddPurchasedIngredientDialogState();
}

class _AddPurchasedIngredientDialogState
    extends State<_AddPurchasedIngredientDialog> {
  final _formKey = GlobalKey<FormState>();
  late IngredientModel? _selectedIngredient;
  late final TextEditingController _qtyController;
  late final TextEditingController _costController;
  late final TextEditingController _batchController;
  DateTime? _expiryDate;

  @override
  void initState() {
    super.initState();
    _selectedIngredient = widget.availableIngredients.isNotEmpty
        ? widget.availableIngredients.first
        : null;
    _qtyController = TextEditingController(text: '1.0');
    _costController = TextEditingController();
    _batchController = TextEditingController();
  }

  @override
  void dispose() {
    _qtyController.dispose();
    _costController.dispose();
    _batchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final dropdownItems = SafeDropdown.uniqueItems(
      widget.availableIngredients.map(
        (ing) => DropdownMenuItem<IngredientModel>(
          value: ing,
          child: Text(
            '${ing.name} (${ing.unit})',
            style: TextStyle(color: colors.textPrimary),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );

    return AlertDialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.border),
      ),
      title: Text(
        'Add Purchased Ingredient',
        style: TextStyle(
          color: colors.textPrimary,
          fontWeight: FontWeight.bold,
        ),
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
              children: [
                DropdownButtonFormField<IngredientModel>(
                  value: SafeDropdown.value(
                    _selectedIngredient,
                    dropdownItems,
                  ),
                  isExpanded: true,
                  dropdownColor: colors.surface,
                  decoration: InputDecoration(
                    labelText: 'Ingredient *',
                    labelStyle: TextStyle(color: colors.textMuted),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                  ),
                  items: dropdownItems,
                  onChanged: (val) {
                    if (val != null) {
                      setState(() => _selectedIngredient = val);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _qtyController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  style: TextStyle(color: colors.textPrimary),
                  decoration: InputDecoration(
                    labelText:
                        'Quantity (${_selectedIngredient?.unit ?? ''}) *',
                    labelStyle: TextStyle(color: colors.textMuted),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                  ),
                  validator: (v) {
                    final qty =
                        double.tryParse((v ?? '').replaceAll(',', '').trim());
                    if (qty == null || qty.isNaN || qty.isInfinite) {
                      return 'Enter a valid number';
                    }
                    if (qty <= 0) return 'Quantity must be > 0';
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _costController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  style: TextStyle(color: colors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Unit Cost (Optional)',
                    labelStyle: TextStyle(color: colors.textMuted),
                    hintText: 'e.g. 15.50',
                    hintStyle: TextStyle(color: colors.textMuted),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                  ),
                  validator: (v) {
                    final raw = (v ?? '').replaceAll(',', '').trim();
                    if (raw.isEmpty) return null;
                    final cost = double.tryParse(raw);
                    if (cost == null || cost.isNaN || cost.isInfinite) {
                      return 'Enter a valid cost';
                    }
                    if (cost < 0) return 'Cost cannot be negative';
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () async {
                    final now = DateTime.now();
                    final today = DateTime(now.year, now.month, now.day);
                    final date = await showDatePicker(
                      context: context,
                      initialDate:
                          _expiryDate ?? today.add(const Duration(days: 30)),
                      firstDate: today,
                      lastDate: today.add(const Duration(days: 3650)),
                    );
                    if (date != null && mounted) {
                      setState(() => _expiryDate = date);
                    }
                  },
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: 'Expiry Date (Optional)',
                      labelStyle: TextStyle(color: colors.textMuted),
                      border: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            _expiryDate != null
                                ? "${_expiryDate!.year}-${_expiryDate!.month.toString().padLeft(2, '0')}-${_expiryDate!.day.toString().padLeft(2, '0')}"
                                : 'Select Expiry Date',
                            style: TextStyle(
                              color: _expiryDate != null
                                  ? colors.textPrimary
                                  : colors.textMuted,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Icon(Icons.calendar_today,
                            size: 16, color: colors.textMuted),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _batchController,
                  style: TextStyle(color: colors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Batch Number (Optional)',
                    labelStyle: TextStyle(color: colors.textMuted),
                    hintText: 'e.g. BATCH-001',
                    hintStyle: TextStyle(color: colors.textMuted),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
        ),
        ElevatedButton(
          onPressed: () {
            if (_selectedIngredient == null) return;
            if (!_formKey.currentState!.validate()) return;
            final qty =
                double.parse(_qtyController.text.replaceAll(',', '').trim());
            final rawCost = _costController.text.replaceAll(',', '').trim();
            final unitCost = rawCost.isEmpty ? null : double.parse(rawCost);

            Navigator.pop(
              context,
              ExpensePurchasedIngredient(
                ingredientId: _selectedIngredient!.id,
                ingredientName: _selectedIngredient!.name,
                unit: _selectedIngredient!.unit,
                quantity: qty,
                unitCost: unitCost,
                expiryDate: _expiryDate,
                batchNumber: _batchController.text.trim().isEmpty
                    ? null
                    : _batchController.text.trim(),
              ),
            );
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: colors.buttonText,
          ),
          child: const Text('Add'),
        ),
      ],
    );
  }
}

class _EditIngredientQuantityDialog extends StatefulWidget {
  final ExpensePurchasedIngredient item;

  const _EditIngredientQuantityDialog({required this.item});

  @override
  State<_EditIngredientQuantityDialog> createState() =>
      _EditIngredientQuantityDialogState();
}

class _EditIngredientQuantityDialogState
    extends State<_EditIngredientQuantityDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.item.quantity.toString());
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AlertDialog(
      backgroundColor: colors.surface,
      title: Text(
        'Edit ${widget.item.ingredientName} Quantity',
        style: TextStyle(color: colors.textPrimary),
      ),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration:
              InputDecoration(labelText: 'Quantity (${widget.item.unit})'),
          validator: (v) {
            final qty = double.tryParse((v ?? '').replaceAll(',', '').trim());
            if (qty == null || qty.isNaN || qty.isInfinite) {
              return 'Enter a valid number';
            }
            if (qty <= 0) return 'Must be > 0 (use trash icon to remove)';
            return null;
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            final v = double.parse(_ctrl.text.replaceAll(',', '').trim());
            Navigator.pop(context, v);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
