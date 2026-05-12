import 'package:flutter/material.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../Models/IngredientModel.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../services/ingredients/ingredient_service.dart';
import '../../../services/inventory/purchase_order_service.dart';
import 'package:provider/provider.dart';

class SupplierFormSheet extends StatefulWidget {
  final Supplier? existingSupplier;
  final List<String> branchIds;
  final List<String> availableCategories;

  const SupplierFormSheet({
    super.key,
    this.existingSupplier,
    required this.branchIds,
    required this.availableCategories,
  });

  @override
  State<SupplierFormSheet> createState() => _SupplierFormSheetState();
}

class _SupplierFormSheetState extends State<SupplierFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _companyCtrl;
  late TextEditingController _contactCtrl;
  late TextEditingController _phoneCtrl;
  late TextEditingController _emailCtrl;
  late TextEditingController _addressCtrl;
  late TextEditingController _notesCtrl;

  late List<String> _selectedCategories;
  late String _paymentTerms;
  late bool _isActive;
  late int _rating;
  bool _isSaving = false;

  List<IngredientModel> _allIngredients = [];
  late List<String> _selectedIngredientIds;
  bool _isLoadingIngredients = true;
  TextEditingController? _autoCompleteCtrl;

  @override
  void initState() {
    super.initState();
    final s = widget.existingSupplier;
    _companyCtrl = TextEditingController(text: s?.companyName ?? '');
    _contactCtrl = TextEditingController(text: s?.contactPerson ?? '');
    _phoneCtrl = TextEditingController(text: s?.phone ?? '');
    _emailCtrl = TextEditingController(text: s?.email ?? '');
    _addressCtrl = TextEditingController(text: s?.address ?? '');
    _notesCtrl = TextEditingController(text: s?.notes ?? '');

    _selectedCategories = List<String>.from(s?.supplierCategories ?? []);
    _paymentTerms = s?.paymentTerms ?? 'Net 30';
    _isActive = s?.isActive ?? true;
    _rating = s?.rating ?? 0;
    _selectedIngredientIds = List<String>.from(s?.ingredientIds ?? []);

    _fetchIngredients();
  }

  Future<void> _fetchIngredients() async {
    try {
      final service = Provider.of<IngredientService>(context, listen: false);
      final list = await service.getAllGlobalIngredients();
      if (mounted) {
        setState(() {
          _allIngredients = list;
          _isLoadingIngredients = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingIngredients = false);
      }
    }
  }

  @override
  void dispose() {
    _companyCtrl.dispose();
    _contactCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _addressCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSaving = true);
    try {
      final poService =
          Provider.of<PurchaseOrderService>(context, listen: false);
      final supplier = Supplier(
        id: widget.existingSupplier?.id ?? '',
        companyName: _companyCtrl.text.trim(),
        contactPerson: _contactCtrl.text.trim(),
        phone: _phoneCtrl.text.trim(),
        email: _emailCtrl.text.trim(),
        address: _addressCtrl.text.trim(),
        notes: _notesCtrl.text.trim(),
        branchIds: widget.branchIds,
        supplierCategories: _selectedCategories,
        paymentTerms: _paymentTerms,
        isActive: _isActive,
        rating: _rating,
        ingredientIds: _selectedIngredientIds,
      );

      await poService.saveSupplier(supplier);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Error saving supplier: $e'));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existingSupplier != null;

    return Container(
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 24,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    isEdit ? 'Edit Supplier' : 'Add New Supplier',
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).primaryColor),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                    color: Colors.grey,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _buildTextInput(
                controller: _companyCtrl,
                label: 'Company Name',
                icon: Icons.business_outlined,
                required: true,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _buildTextInput(
                      controller: _contactCtrl,
                      label: 'Contact Person',
                      icon: Icons.person_outline,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _buildTextInput(
                      controller: _phoneCtrl,
                      label: 'Phone Number',
                      icon: Icons.phone_outlined,
                      keyboardType: TextInputType.phone,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _buildTextInput(
                controller: _emailCtrl,
                label: 'Email Address',
                icon: Icons.email_outlined,
                keyboardType: TextInputType.emailAddress,
              ),
              const SizedBox(height: 16),
              _buildTextInput(
                controller: _addressCtrl,
                label: 'Physical Address',
                icon: Icons.location_on_outlined,
                maxLines: 2,
              ),
              const SizedBox(height: 16),
              _buildPaymentTermsSelector(),
              const SizedBox(height: 24),
              Text('Supplier Categories',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).primaryColor)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: widget.availableCategories
                    .map((cat) {
                      final isSelected = _selectedCategories.contains(cat);
                      return FilterChip(
                        label: Text(cat),
                        selected: isSelected,
                        onSelected: (selected) {
                          setState(() {
                            if (selected) {
                              _selectedCategories.add(cat);
                            } else {
                              _selectedCategories.remove(cat);
                            }
                          });
                        },
                        selectedColor: Theme.of(context).colorScheme.primary,
                        checkmarkColor: Colors.white,
                        labelStyle: TextStyle(
                          color:
                              isSelected ? Colors.white : Colors.grey.shade700,
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.normal,
                          fontSize: 13,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                              color: isSelected
                                  ? Theme.of(context).colorScheme.primary
                                  : Colors.grey.shade300),
                        ),
                      );
                    })
                    .toList()
                    .cast<Widget>(),
              ),
              const SizedBox(height: 24),
              _buildIngredientSelector(),
              const SizedBox(height: 24),
              Row(
                children: [
                  Text('Rating',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).primaryColor)),
                  const SizedBox(width: 16),
                  Wrap(
                    children: List.generate(5, (i) {
                      return IconButton(
                        onPressed: () => setState(() => _rating = i + 1),
                        icon: Icon(
                          i < _rating ? Icons.star : Icons.star_border,
                          color: Colors.amber,
                          size: 28,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      );
                    }),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _buildTextInput(
                controller: _notesCtrl,
                label: 'Notes / Internal Remarks',
                icon: Icons.notes_outlined,
                maxLines: 3,
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Account Status',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(
                    _isActive ? 'Supplier is active' : 'Supplier is inactive'),
                value: _isActive,
                onChanged: (val) => setState(() => _isActive = val),
                activeColor: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 32),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  onPressed: _isSaving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                  ),
                  child: _isSaving
                      ? const CircularProgressIndicator(color: Colors.white)
                      : Text(isEdit ? 'Update Supplier' : 'Create Supplier',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextInput({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    TextInputType? keyboardType,
    int maxLines = 1,
    bool required = false,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: Colors.grey.shade400, size: 20),
        filled: true,
        fillColor: Colors.grey.shade50,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide:
              BorderSide(color: Theme.of(context).primaryColor, width: 1.5),
        ),
      ),
      validator: required
          ? (v) => (v == null || v.isEmpty) ? 'This field is required' : null
          : null,
    );
  }

  Widget _buildPaymentTermsSelector() {
    const terms = ['Net 15', 'Net 30', 'COD', 'Prepaid'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Payment Terms',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          children: terms
              .map((t) {
                final isSelected = _paymentTerms == t;
                return ChoiceChip(
                  label: Text(t),
                  selected: isSelected,
                  onSelected: (selected) {
                    if (selected) setState(() => _paymentTerms = t);
                  },
                  selectedColor: Theme.of(context).colorScheme.primary,
                  labelStyle: TextStyle(
                    color: isSelected
                        ? Colors.white
                        : Theme.of(context).textTheme.bodyLarge?.color,
                    fontWeight:
                        isSelected ? FontWeight.bold : FontWeight.normal,
                  ),
                );
              })
              .toList()
              .cast<Widget>(),
        ),
      ],
    );
  }

  Widget _buildIngredientSelector() {
    if (_isLoadingIngredients) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Assigned Ingredients',
            style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).primaryColor)),
        const SizedBox(height: 12),
        if (_selectedIngredientIds.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _selectedIngredientIds.map((id) {
              final ing = _allIngredients
                  .cast<IngredientModel?>()
                  .firstWhere((i) => i?.id == id, orElse: () => null);
              final name = ing?.name ?? 'Unknown ($id)';
              return InputChip(
                label: Text(name),
                onDeleted: () {
                  setState(() => _selectedIngredientIds.remove(id));
                },
                backgroundColor:
                    Theme.of(context).colorScheme.primary.withOpacity(0.1),
                labelStyle: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontSize: 13,
                    fontWeight: FontWeight.bold),
                deleteIconColor: Theme.of(context).colorScheme.primary,
              );
            }).toList(),
          ),
        if (_selectedIngredientIds.isNotEmpty) const SizedBox(height: 12),
        Autocomplete<IngredientModel>(
          displayStringForOption: (i) => i.name,
          optionsBuilder: (TextEditingValue textEditingValue) {
            if (textEditingValue.text.isEmpty) {
              return const Iterable<IngredientModel>.empty();
            }
            return _allIngredients.where((i) {
              return i.name
                      .toLowerCase()
                      .contains(textEditingValue.text.toLowerCase()) &&
                  !_selectedIngredientIds.contains(i.id);
            });
          },
          onSelected: (IngredientModel selection) {
            setState(() {
              if (!_selectedIngredientIds.contains(selection.id)) {
                _selectedIngredientIds.add(selection.id);
              }
            });
            _autoCompleteCtrl?.clear();
          },
          fieldViewBuilder:
              (context, textEditingController, focusNode, onFieldSubmitted) {
            _autoCompleteCtrl = textEditingController;
            return TextField(
              controller: textEditingController,
              focusNode: focusNode,
              decoration: InputDecoration(
                hintText: 'Search & assign ingredient...',
                prefixIcon: const Icon(Icons.add_shopping_cart,
                    size: 20, color: Colors.grey),
                filled: true,
                fillColor: Colors.grey.shade50,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey.shade200),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey.shade200),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: Theme.of(context).primaryColor, width: 1.5),
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onSubmitted: (v) {
                onFieldSubmitted();
              },
            );
          },
        ),
      ],
    );
  }
}
