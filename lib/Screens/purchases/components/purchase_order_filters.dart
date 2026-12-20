import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/SafeDropdown.dart';

class PurchaseFilterSelection {
  final String status;
  final String? supplierId;
  final DateTimeRange? dateRange;

  const PurchaseFilterSelection({
    required this.status,
    required this.supplierId,
    required this.dateRange,
  });

  const PurchaseFilterSelection.all()
      : status = 'all',
        supplierId = null,
        dateRange = null;

  bool get isActive =>
      status != 'all' || supplierId != null || dateRange != null;
}

class PurchaseOrderFilters extends StatelessWidget {
  final PurchaseFilterSelection selection;
  final List<Map<String, String>> supplierOptions;
  final Function(PurchaseFilterSelection) onFilterChanged;

  const PurchaseOrderFilters({
    super.key,
    required this.selection,
    required this.supplierOptions,
    required this.onFilterChanged,
  });

  @override
  Widget build(BuildContext context) {
    final selectedSupplierName = selection.supplierId == null
        ? null
        : supplierOptions
            .cast<Map<String, String>?>()
            .firstWhere(
              (s) => s?['id'] == selection.supplierId,
              orElse: () => null,
            )?['name'];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _FilterChip(
          label: 'Status: ${selection.status.toUpperCase()}',
          isActive: selection.status != 'all',
          onTap: () => _showFilterDialog(context),
        ),
        _FilterChip(
          label: selection.supplierId == null
              ? 'All Suppliers'
              : (selectedSupplierName?.trim().isNotEmpty == true
                  ? selectedSupplierName!.trim()
                  : 'Supplier Filtered'),
          isActive: selection.supplierId != null,
          onTap: () => _showFilterDialog(context),
        ),
        _FilterChip(
          label: selection.dateRange == null
              ? 'All Dates'
              : '${DateFormat('MMM dd').format(selection.dateRange!.start)} - ${DateFormat('MMM dd').format(selection.dateRange!.end)}',
          isActive: selection.dateRange != null,
          onTap: () => _showFilterDialog(context),
        ),
        if (selection.isActive)
          TextButton(
            onPressed: () =>
                onFilterChanged(const PurchaseFilterSelection.all()),
            child: const Text('Clear All',
                style: TextStyle(color: Colors.red, fontSize: 13)),
          ),
      ],
    );
  }

  void _showFilterDialog(BuildContext context) async {
    String tempStatus = selection.status;
    String? tempSupplierId = selection.supplierId;
    DateTimeRange? tempDateRange = selection.dateRange;

    final result = await showDialog<PurchaseFilterSelection>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final statusItems = SafeDropdown.uniqueItems(
              const <DropdownMenuItem<String>>[
                DropdownMenuItem(value: 'all', child: Text('All Statuses')),
                DropdownMenuItem(value: 'draft', child: Text('Draft')),
                DropdownMenuItem(value: 'submitted', child: Text('Submitted')),
                DropdownMenuItem(value: 'partial', child: Text('Partial')),
                DropdownMenuItem(value: 'received', child: Text('Received')),
                DropdownMenuItem(value: 'cancelled', child: Text('Cancelled')),
              ],
            );
            final supplierItems = SafeDropdown.uniqueItems(
              <DropdownMenuItem<String?>>[
                const DropdownMenuItem(
                    value: null, child: Text('All Suppliers')),
                ...supplierOptions.map((s) => DropdownMenuItem<String?>(
                    value: s['id'], child: Text(s['name'] ?? '-'))),
              ],
            );
            return AlertDialog(
              title: const Text('Filter Orders'),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420, minWidth: 260),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<String>(
                        value: SafeDropdown.value(
                          tempStatus,
                          statusItems,
                          fallback: 'all',
                        ),
                        isExpanded: true,
                        decoration: const InputDecoration(
                            labelText: 'Order Status',
                            border: OutlineInputBorder()),
                        items: statusItems,
                        onChanged: (val) =>
                            setDialogState(() => tempStatus = val ?? 'all'),
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String?>(
                        value: SafeDropdown.value<String?>(
                            tempSupplierId, supplierItems),
                        isExpanded: true,
                        decoration: const InputDecoration(
                            labelText: 'Supplier',
                            border: OutlineInputBorder()),
                        items: supplierItems,
                        onChanged: (val) =>
                            setDialogState(() => tempSupplierId = val),
                      ),
                      const SizedBox(height: 16),
                      InkWell(
                        onTap: () async {
                          final picked = await showDateRangePicker(
                            context: context,
                            firstDate: DateTime(2020),
                            lastDate:
                                DateTime.now().add(const Duration(days: 365)),
                            initialDateRange: tempDateRange,
                          );
                          if (picked != null) {
                            setDialogState(() => tempDateRange = picked);
                          }
                        },
                        child: InputDecorator(
                          decoration: const InputDecoration(
                              labelText: 'Order Date',
                              border: OutlineInputBorder()),
                          child: Text(
                            tempDateRange == null
                                ? 'All Dates'
                                : '${DateFormat('MMM dd').format(tempDateRange!.start)} - ${DateFormat('MMM dd').format(tempDateRange!.end)}',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel')),
                ElevatedButton(
                  onPressed: () => Navigator.pop(
                      context,
                      PurchaseFilterSelection(
                          status: tempStatus,
                          supplierId: tempSupplierId,
                          dateRange: tempDateRange)),
                  child: const Text('Apply Filters'),
                ),
              ],
            );
          },
        );
      },
    );

    if (result != null) {
      onFilterChanged(result);
    }
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  const _FilterChip(
      {required this.label, required this.isActive, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      label: Text(label),
      selected: isActive,
      onSelected: (_) => onTap(),
      selectedColor: Theme.of(context).colorScheme.primary,
      checkmarkColor: Colors.white,
      labelStyle: TextStyle(
        color: isActive
            ? Colors.white
            : (Theme.of(context).brightness == Brightness.dark
                ? Colors.white60
                : Colors.grey.shade700),
        fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
        fontSize: 12,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
            color: isActive
                ? Theme.of(context).colorScheme.primary
                : Colors.grey.shade300),
      ),
    );
  }
}
