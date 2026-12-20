import 'package:flutter/material.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../Models/IngredientModel.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/app_form_components.dart';
import '../../../services/ingredients/ingredient_service.dart';
import '../../../services/inventory/purchase_order_service.dart';
import '../../../theme/app_theme_tokens.dart';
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
  bool _isSaving = false;

  List<IngredientModel> _allIngredients = [];
  late List<String> _selectedIngredientIds;
  bool _isLoadingIngredients = true;
  String? _ingredientLoadError;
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
          _ingredientLoadError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoadingIngredients = false;
          _ingredientLoadError = e.toString();
        });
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
    if (widget.branchIds.isEmpty) {
      await showAppErrorDialog(
        context,
        Exception('Select a valid branch before saving this supplier.'),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final poService =
          Provider.of<PurchaseOrderService>(context, listen: false);
      final existingBranches = widget.existingSupplier?.branchIds ?? const [];
      final mergedBranchIds = {
        ...existingBranches.map((id) => id.trim()).where((id) => id.isNotEmpty),
        ...widget.branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
      }.toList()
        ..sort();
      final supplier = Supplier(
        id: widget.existingSupplier?.id ?? '',
        companyName: _companyCtrl.text.trim(),
        contactPerson: _contactCtrl.text.trim(),
        phone: _phoneCtrl.text.trim(),
        email: _emailCtrl.text.trim(),
        address: _addressCtrl.text.trim(),
        notes: _notesCtrl.text.trim(),
        branchIds: mergedBranchIds,
        supplierCategories: _selectedCategories.toSet().toList(),
        paymentTerms: _paymentTerms,
        isActive: _isActive,
        rating: widget.existingSupplier?.rating ?? 0,
        ratingAvg: widget.existingSupplier?.ratingAvg ?? 0,
        etaRatingAvg: widget.existingSupplier?.etaRatingAvg ?? 0,
        qualityRatingAvg: widget.existingSupplier?.qualityRatingAvg ?? 0,
        ratingCount: widget.existingSupplier?.ratingCount ?? 0,
        lastRatedAt: widget.existingSupplier?.lastRatedAt,
        ingredientIds: _selectedIngredientIds,
      );

      await poService.saveSupplier(supplier);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        final raw = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
        final friendly = raw.isEmpty ||
                raw.contains('cloud_firestore') ||
                raw.contains('permission-denied')
            ? 'Could not save supplier. Please check your connection and try again.'
            : raw;
        showAppErrorDialog(context, Exception(friendly));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.existingSupplier != null;
    final colors = context.appColors;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.9;

    return PopScope(
      canPop: !_isSaving,
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Container(
              constraints: BoxConstraints(maxHeight: maxHeight),
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: bottomInset + 24,
              ),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: colors.border)),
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
                          color: colors.primary),
                    ),
                    IconButton(
                      onPressed:
                          _isSaving ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                      color: colors.textSecondary,
                    ),
                  ],
                ),
                if (widget.branchIds.isEmpty) ...[
                  const SizedBox(height: 16),
                  AppFormInfoBanner(
                    icon: Icons.warning_amber_rounded,
                    color: colors.danger,
                    message:
                        'No branch is selected. Suppliers must be linked to at least one branch before they can be saved.',
                  ),
                ],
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
                        color: colors.primary)),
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
                            color: isSelected
                                ? AppThemeColors.readableOn(colors.primary)
                                : colors.textSecondary,
                            fontWeight: isSelected
                                ? FontWeight.bold
                                : FontWeight.normal,
                            fontSize: 13,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(
                                color: isSelected
                                    ? colors.primary
                                    : colors.border),
                          ),
                        );
                      })
                      .toList()
                      .cast<Widget>(),
                ),
                const SizedBox(height: 24),
                _buildIngredientSelector(),
                const SizedBox(height: 24),
                _buildReceiptRatingNotice(),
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
                  title: Text('Account Status',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      )),
                  subtitle: Text(
                    _isActive ? 'Supplier is active' : 'Supplier is inactive',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                  value: _isActive,
                  onChanged: (val) => setState(() => _isActive = val),
                  activeColor: colors.primary,
                ),
                const SizedBox(height: 32),
                SizedBox(
                  width: double.infinity,
                  height: 56,
                  child: ElevatedButton(
                    onPressed: _isSaving ? null : _save,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.primary,
                      foregroundColor:
                          AppThemeColors.readableOn(colors.primary),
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
            ),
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
    final colors = context.appColors;
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      style: TextStyle(color: colors.textPrimary),
      decoration: AppFormStyles.inputDecoration(
        context,
        label: label,
        icon: icon,
      ),
      validator: (v) {
        final value = v?.trim() ?? '';
        if (required && value.isEmpty) return 'This field is required';
        if (keyboardType == TextInputType.emailAddress && value.isNotEmpty) {
          final emailOk = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value);
          if (!emailOk) return 'Enter a valid email address';
        }
        return null;
      },
    );
  }

  Widget _buildReceiptRatingNotice() {
    final supplier = widget.existingSupplier;
    final hasRatings = supplier?.hasReceiptRatings == true;
    final text = hasRatings
        ? 'Current receipt rating: ${supplier!.ratingAvg.toStringAsFixed(3)}/5 from ${supplier.ratingCount} procurement receipt${supplier.ratingCount == 1 ? '' : 's'}.'
        : 'Supplier ratings are calculated only from procurement order receiving. Manual supplier profile edits cannot change vendor ratings.';
    return AppFormInfoBanner(
      icon: Icons.star_rate_rounded,
      color: context.appColors.warning,
      message: text,
    );
  }

  Widget _buildPaymentTermsSelector() {
    const terms = ['Net 15', 'Net 30', 'COD', 'Prepaid'];
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Payment Terms',
            style: TextStyle(
                fontWeight: FontWeight.bold, color: colors.textPrimary)),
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
                        ? AppThemeColors.readableOn(colors.primary)
                        : colors.textPrimary,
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
    final colors = context.appColors;
    if (_isLoadingIngredients) {
      return Center(child: CircularProgressIndicator(color: colors.primary));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Assigned Ingredients',
            style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: colors.primary)),
        const SizedBox(height: 12),
        if (_ingredientLoadError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppFormInfoBanner(
              icon: Icons.warning_amber_rounded,
              color: colors.warning,
              message:
                  'Ingredients could not be loaded. You can still save supplier details and assign ingredients later.',
            ),
          ),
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
                    color: colors.primary,
                    fontSize: 13,
                    fontWeight: FontWeight.bold),
                deleteIconColor: colors.primary,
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
              style: TextStyle(color: colors.textPrimary),
              decoration: AppFormStyles.inputDecoration(
                context,
                label: 'Assign ingredient',
                hint: 'Search & assign ingredient...',
                icon: Icons.add_shopping_cart,
              ),
              onSubmitted: (v) {
                onFieldSubmitted();
              },
            );
          },
          optionsViewBuilder: (context, onSelected, options) {
            final list = options.toList();
            return Align(
              alignment: Alignment.topLeft,
              child: Material(
                color: colors.surfaceRaised,
                elevation: 8,
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(maxWidth: 520, maxHeight: 260),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    shrinkWrap: true,
                    itemCount: list.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: colors.border),
                    itemBuilder: (context, index) {
                      final ingredient = list[index];
                      return ListTile(
                        dense: true,
                        title: Text(
                          ingredient.name,
                          style: TextStyle(color: colors.textPrimary),
                        ),
                        subtitle: Text(
                          ingredient.unit,
                          style: TextStyle(color: colors.textMuted),
                        ),
                        onTap: () => onSelected(ingredient),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
