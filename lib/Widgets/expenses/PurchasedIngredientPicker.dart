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
  void _addItem() async {
    if (widget.availableIngredients.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No active ingredients available for this branch.'),
        ),
      );
      return;
    }

    IngredientModel? selectedIngredient = widget.availableIngredients.first;
    final qtyController = TextEditingController(text: '1.0');
    final costController = TextEditingController();
    DateTime? expiryDate;
    final batchController = TextEditingController();

    final result = await showDialog<ExpensePurchasedIngredient>(
      context: context,
      builder: (ctx) {
        final colors = ctx.appColors;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final dropdownItems = SafeDropdown.uniqueItems(
              widget.availableIngredients.map(
                (ing) => DropdownMenuItem<IngredientModel>(
                  value: ing,
                  child: Text(
                    '${ing.name} (${ing.unit})',
                    style: TextStyle(color: colors.textPrimary),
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
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<IngredientModel>(
                      value: SafeDropdown.value(
                        selectedIngredient,
                        dropdownItems,
                      ),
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
                          setDialogState(() {
                            selectedIngredient = val;
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: qtyController,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      style: TextStyle(color: colors.textPrimary),
                      decoration: InputDecoration(
                        labelText:
                            'Quantity (${selectedIngredient?.unit ?? ''}) *',
                        labelStyle: TextStyle(color: colors.textMuted),
                        enabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(color: colors.border),
                        ),
                        border: OutlineInputBorder(
                          borderSide: BorderSide(color: colors.border),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: costController,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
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
                    ),
                    const SizedBox(height: 12),
                    InkWell(
                      onTap: () async {
                        final date = await showDatePicker(
                          context: ctx,
                          initialDate: expiryDate ??
                              DateTime.now().add(const Duration(days: 30)),
                          firstDate: DateTime.now(),
                          lastDate:
                              DateTime.now().add(const Duration(days: 3650)),
                        );
                        if (date != null) {
                          setDialogState(() {
                            expiryDate = date;
                          });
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
                            Text(
                              expiryDate != null
                                  ? "${expiryDate!.year}-${expiryDate!.month.toString().padLeft(2, '0')}-${expiryDate!.day.toString().padLeft(2, '0')}"
                                  : 'Select Expiry Date',
                              style: TextStyle(
                                color: expiryDate != null
                                    ? colors.textPrimary
                                    : colors.textMuted,
                              ),
                            ),
                            Icon(Icons.calendar_today,
                                size: 16, color: colors.textMuted),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: batchController,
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
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('Cancel',
                      style: TextStyle(color: colors.textMuted)),
                ),
                ElevatedButton(
                  onPressed: () {
                    if (selectedIngredient == null) return;
                    final qty = double.tryParse(
                            qtyController.text.replaceAll(',', '').trim()) ??
                        0.0;
                    if (qty <= 0) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(
                          content: Text('Please enter a valid quantity > 0'),
                        ),
                      );
                      return;
                    }
                    final unitCost = double.tryParse(
                        costController.text.replaceAll(',', '').trim());

                    Navigator.pop(
                      ctx,
                      ExpensePurchasedIngredient(
                        ingredientId: selectedIngredient!.id,
                        ingredientName: selectedIngredient!.name,
                        unit: selectedIngredient!.unit,
                        quantity: qty,
                        unitCost: unitCost,
                        expiryDate: expiryDate,
                        batchNumber: batchController.text.trim().isEmpty
                            ? null
                            : batchController.text.trim(),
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
          },
        );
      },
    );

    if (result != null) {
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

  void _editQty(int index) async {
    if (!widget.enabled) return;
    final item = widget.items[index];
    final ctrl = TextEditingController(text: item.quantity.toString());

    final newQty = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Edit ${item.ingredientName} Quantity'),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration: InputDecoration(labelText: 'Quantity (${item.unit})'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final v =
                  double.tryParse(ctrl.text.replaceAll(',', '').trim()) ?? 0.0;
              Navigator.pop(ctx, v);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (newQty != null) {
      final updated = List<ExpensePurchasedIngredient>.from(widget.items);
      if (newQty <= 0) {
        updated.removeAt(index);
      } else {
        updated[index] = item.copyWith(quantity: newQty);
      }
      widget.onChanged(updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                      const Icon(Icons.inventory_2_outlined,
                          size: 18, color: Color(0xFF8AB4F8)),
                      const SizedBox(width: 6),
                      const Text(
                        'Purchased Ingredients',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Updates inventory stock directly when expense is saved',
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.textTheme.bodyMedium?.color
                          ?.withOpacity(0.65),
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
                  ? Colors.white.withOpacity(0.03)
                  : Colors.grey.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: theme.dividerColor,
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline,
                    size: 16,
                    color: theme.textTheme.bodyMedium?.color
                        ?.withOpacity(0.5)),
                const SizedBox(width: 8),
                Text(
                  'No ingredients linked to this expense (Optional)',
                  style: TextStyle(
                    fontSize: 13,
                    color: theme.textTheme.bodyMedium?.color
                        ?.withOpacity(0.6),
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withOpacity(0.02)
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
                            if (item.expiryDate != null) 'Exp: ${item.expiryDate!.year}-${item.expiryDate!.month.toString().padLeft(2, '0')}-${item.expiryDate!.day.toString().padLeft(2, '0')}',
                            if (item.batchNumber != null) 'Batch: ${item.batchNumber}',
                          ].join(' | '),
                          style: const TextStyle(fontSize: 10, color: Colors.grey),
                        ),
                    ],
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: widget.enabled ? () => _editQty(index) : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF8AB4F8).withOpacity(0.12),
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
