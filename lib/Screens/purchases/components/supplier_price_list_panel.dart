import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../Models/IngredientModel.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../Models/inventory/supplier_item_price.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/app_form_components.dart';
import '../../../Widgets/qore_shimmer.dart';
import '../../../main.dart';
import '../../../services/ingredients/ingredient_service.dart';
import '../../../services/inventory/supplier_price_pdf_service.dart';
import '../../../services/inventory/supplier_price_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../utils/currency_formatter.dart';
import '../../../utils/unit_utils.dart';

class SupplierPriceListPanel extends StatefulWidget {
  final Supplier supplier;
  final List<String> branchIds;
  final List<IngredientModel>? ingredients;

  const SupplierPriceListPanel({
    super.key,
    required this.supplier,
    required this.branchIds,
    this.ingredients,
  });

  @override
  State<SupplierPriceListPanel> createState() => _SupplierPriceListPanelState();
}

class _SupplierPriceListPanelState extends State<SupplierPriceListPanel> {
  final SupplierPriceService _service = SupplierPriceService();
  List<IngredientModel> _ingredients = const [];
  bool _loadingIngredients = true;
  bool _importing = false;
  bool _exportingPdf = false;
  bool _mutating = false;
  Stream<List<SupplierItemPrice>>? _pricesStream;
  String _pricesStreamKey = '';

  Stream<List<SupplierItemPrice>> _pricesStreamFor() {
    final sorted = widget.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final key = '${widget.supplier.id}|${sorted.join('|')}';
    if (_pricesStream == null || _pricesStreamKey != key) {
      _pricesStreamKey = key;
      _pricesStream = _service.streamSupplierPrices(
        widget.supplier.id,
        widget.branchIds,
      );
    }
    return _pricesStream!;
  }

  String _friendlyError(Object error, String fallback) {
    final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    if (raw.isEmpty ||
        raw.contains('cloud_firestore') ||
        raw.contains('package:') ||
        raw.contains('permission-denied')) {
      return fallback;
    }
    return raw;
  }

  @override
  void initState() {
    super.initState();
    _loadIngredients();
  }

  @override
  void didUpdateWidget(covariant SupplierPriceListPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.ingredients, oldWidget.ingredients) &&
        widget.ingredients?.length != oldWidget.ingredients?.length) {
      _loadIngredients();
    }
  }

  Future<void> _loadIngredients() async {
    if (widget.ingredients != null) {
      setState(() {
        _ingredients = widget.ingredients!;
        _loadingIngredients = false;
      });
      return;
    }
    try {
      final service = context.read<IngredientService>();
      final ingredients = await service.getAllGlobalIngredients();
      if (!mounted) return;
      setState(() {
        _ingredients = ingredients;
        _loadingIngredients = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingIngredients = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Price List',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                _smallButton(
                  icon: Icons.add_rounded,
                  label: 'Add',
                  onPressed: _loadingIngredients ? null : () => _openForm(),
                ),
                _smallButton(
                  icon: Icons.upload_file_rounded,
                  label: _importing ? 'Importing...' : 'Import',
                  onPressed: _importing || _loadingIngredients ? null : _import,
                ),
                _smallButton(
                  icon: Icons.download_rounded,
                  label: 'Template',
                  onPressed: () {
                    try {
                      _service.downloadTemplate(supplier: widget.supplier);
                    } catch (_) {
                      showAppErrorDialog(
                        context,
                        Exception('Could not download template right now.'),
                      );
                    }
                  },
                ),
                _smallButton(
                  icon: Icons.picture_as_pdf_rounded,
                  label: _exportingPdf ? 'Exporting...' : 'PDF',
                  onPressed: _exportingPdf ? null : _exportPdf,
                ),
              ],
            ),
          ),
          StreamBuilder<List<SupplierItemPrice>>(
            stream: _pricesStreamFor(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return _emptyState('Could not load vendor prices.');
              }
              if (!snapshot.hasData || _loadingIngredients) {
                return const Padding(
                  padding: EdgeInsets.all(14),
                  child: QoreShimmer(
                    child: Column(
                      children: [
                        QoreSkeletonBox(height: 46, radius: 10),
                        SizedBox(height: 8),
                        QoreSkeletonBox(height: 46, radius: 10),
                      ],
                    ),
                  ),
                );
              }
              final prices = snapshot.data!;
              if (prices.isEmpty) {
                return _emptyState(
                  'No prices yet. Add or import vendor prices for comparison.',
                );
              }
              return ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                itemCount: prices.length,
                separatorBuilder: (_, __) => Divider(
                  height: 1,
                  color: colors.border,
                ),
                itemBuilder: (context, index) => _priceRow(prices[index]),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _priceRow(SupplierItemPrice price) {
    final colors = context.appColors;
    final validity = _validityLabel(price);
    final validityColor = validity == 'Active'
        ? colors.success
        : validity == 'Inactive'
            ? colors.textMuted
            : colors.warning;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  price.ingredientName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    _chip(
                      '${CurrencyFormatter.format(price.pricePerPurchaseUnit)} / ${price.purchaseUnit}',
                    ),
                    _chip(
                      '${CurrencyFormatter.format(price.normalizedUnitCost)} / ${price.stockUnit}',
                    ),
                    if (price.minOrderQty > 0)
                      _chip('MOQ ${_num(price.minOrderQty)}'),
                    if (price.leadTimeDays > 0)
                      _chip('${price.leadTimeDays}d lead'),
                    _chip(validity, color: validityColor),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Edit price',
            icon: Icon(Icons.edit_outlined, color: colors.primary),
            onPressed: () => _openForm(existing: price),
          ),
          IconButton(
            tooltip: 'Delete price',
            icon: Icon(Icons.delete_outline_rounded, color: colors.danger),
            onPressed: () => _delete(price),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, {Color? color}) {
    final colors = context.appColors;
    final chipColor = color ?? colors.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: chipColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: chipColor.withValues(alpha: 0.18)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color ?? colors.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _smallButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
    );
  }

  Widget _emptyState(String text) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Text(
        text,
        style: TextStyle(color: colors.textMuted, fontSize: 12),
      ),
    );
  }

  Future<void> _openForm({SupplierItemPrice? existing}) async {
    if (_mutating) return;
    final result = await showDialog<SupplierItemPrice>(
      context: context,
      builder: (_) => _SupplierPriceDialog(
        supplier: widget.supplier,
        branchIds: widget.branchIds,
        ingredients: _ingredients,
        existing: existing,
      ),
    );
    if (result == null || !mounted) return;
    _mutating = true;
    try {
      final scope = context.read<UserScopeService>();
      await _service.savePrice(
        result,
        updatedBy:
            scope.userEmail.isNotEmpty ? scope.userEmail : scope.userIdentifier,
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception(_friendlyError(e, 'Could not save vendor price.')),
      );
    } finally {
      _mutating = false;
    }
  }

  Future<void> _delete(SupplierItemPrice price) async {
    if (_mutating) return;
    final confirm = await showDialog<bool>(
          context: context,
          builder: (dialogContext) {
            final colors = dialogContext.appColors;
            return AlertDialog(
              backgroundColor: colors.surface,
              title: Text('Delete vendor price?',
                  style: TextStyle(color: colors.textPrimary)),
              content: Text(
                '${price.ingredientName} price from ${widget.supplier.companyName} will be removed.',
                style: TextStyle(color: colors.textSecondary),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.danger,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Delete'),
                ),
              ],
            );
          },
        ) ??
        false;
    if (!confirm || !mounted) return;
    _mutating = true;
    try {
      await _service.deletePrice(price.id);
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception(_friendlyError(e, 'Could not delete vendor price.')),
      );
    } finally {
      _mutating = false;
    }
  }

  Future<void> _import() async {
    setState(() => _importing = true);
    try {
      final scope = context.read<UserScopeService>();
      final result = await _service.pickAndImportPriceList(
        branchIds: widget.branchIds,
        suppliers: [widget.supplier],
        ingredients: _ingredients,
        defaultSupplier: widget.supplier,
        updatedBy:
            scope.userEmail.isNotEmpty ? scope.userEmail : scope.userIdentifier,
        onProgress: (_) {},
      );
      if (!mounted || result == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported prices: ${result.createdCount} created, ${result.updatedCount} updated, ${result.skippedCount} skipped.',
          ),
          backgroundColor: context.appColors.success,
        ),
      );
      if (result.warnings.isNotEmpty && mounted) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Import Warnings'),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: SingleChildScrollView(
                child: Text(result.warnings.take(12).join('\n')),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception(_friendlyError(e, 'Could not import price list.')),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _exportPdf() async {
    setState(() => _exportingPdf = true);
    try {
      final prices = await _service.getSupplierPrices(
        widget.supplier.id,
        widget.branchIds,
      );
      await SupplierPricePdfService.downloadPriceListPdf(
        supplier: widget.supplier,
        prices: prices,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Exported ${prices.length} price row(s) to PDF.'),
          backgroundColor: context.appColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception(_friendlyError(e, 'Could not export price list PDF.')),
      );
    } finally {
      if (mounted) setState(() => _exportingPdf = false);
    }
  }

  String _validityLabel(SupplierItemPrice price) {
    if (!price.isActive) return 'Inactive';
    final now = DateTime.now();
    if (!price.isDateValid(now)) return 'Expired';
    if (!price.hasValidConversion) return 'Bad conversion';
    return 'Active';
  }

  String _num(double value) => value.truncateToDouble() == value
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);
}

class _SupplierPriceDialog extends StatefulWidget {
  final Supplier supplier;
  final List<String> branchIds;
  final List<IngredientModel> ingredients;
  final SupplierItemPrice? existing;

  const _SupplierPriceDialog({
    required this.supplier,
    required this.branchIds,
    required this.ingredients,
    this.existing,
  });

  @override
  State<_SupplierPriceDialog> createState() => _SupplierPriceDialogState();
}

class _SupplierPriceDialogState extends State<_SupplierPriceDialog> {
  final _formKey = GlobalKey<FormState>();
  late String _ingredientId;
  late String _purchaseUnit;
  late String _stockUnit;
  late final TextEditingController _conversionCtrl;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _minQtyCtrl;
  late final TextEditingController _leadCtrl;
  late final TextEditingController _validFromCtrl;
  late final TextEditingController _validToCtrl;
  late final TextEditingController _skuCtrl;
  late final TextEditingController _notesCtrl;
  late bool _active;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _ingredientId = existing?.ingredientId ??
        (widget.ingredients.isNotEmpty ? widget.ingredients.first.id : '');
    final ingredient = _selectedIngredient;
    final ingredientUnit = UnitUtils.normalize(ingredient?.unit) == ''
        ? 'pieces'
        : UnitUtils.normalize(ingredient?.unit);
    _stockUnit = UnitUtils.normalize(existing?.stockUnit) == ''
        ? ingredientUnit
        : UnitUtils.normalize(existing?.stockUnit);
    _purchaseUnit = UnitUtils.normalize(existing?.purchaseUnit) == ''
        ? _stockUnit
        : UnitUtils.normalize(existing?.purchaseUnit);
    final autoConversion = UnitUtils.conversionFactorToStockUnit(
          purchaseUnit: _purchaseUnit,
          stockUnit: _stockUnit,
        ) ??
        1.0;
    _conversionCtrl = TextEditingController(
        text: ((existing?.conversionFactorToStockUnit ?? 0) > 0
                ? existing!.conversionFactorToStockUnit
                : autoConversion)
            .toString());
    _priceCtrl = TextEditingController(
        text: existing == null ? '' : existing.pricePerPurchaseUnit.toString());
    _minQtyCtrl = TextEditingController(
        text: existing == null ? '' : existing.minOrderQty.toString());
    _leadCtrl = TextEditingController(
        text: existing == null ? '' : existing.leadTimeDays.toString());
    _validFromCtrl =
        TextEditingController(text: _dateText(existing?.validFrom));
    _validToCtrl = TextEditingController(text: _dateText(existing?.validTo));
    _skuCtrl = TextEditingController(text: existing?.vendorSku ?? '');
    _notesCtrl = TextEditingController(text: existing?.notes ?? '');
    _active = existing?.isActive ?? true;
    _syncIngredientUnits();
  }

  @override
  void dispose() {
    _conversionCtrl.dispose();
    _priceCtrl.dispose();
    _minQtyCtrl.dispose();
    _leadCtrl.dispose();
    _validFromCtrl.dispose();
    _validToCtrl.dispose();
    _skuCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AlertDialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.border),
      ),
      title: Text(
        widget.existing == null ? 'Add Vendor Price' : 'Edit Vendor Price',
        style: TextStyle(color: colors.textPrimary),
      ),
      content: SizedBox(
        width: 560,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: widget.ingredients.any((i) => i.id == _ingredientId)
                      ? _ingredientId
                      : null,
                  isExpanded: true,
                  items: widget.ingredients
                      .map(
                        (ingredient) => DropdownMenuItem(
                          value: ingredient.id,
                          child: Text(
                            ingredient.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    setState(() {
                      _ingredientId = value ?? '';
                      _syncIngredientUnits();
                    });
                  },
                  decoration: AppFormStyles.inputDecoration(
                    context,
                    label: 'Ingredient',
                    icon: Icons.inventory_2_outlined,
                  ),
                  validator: (value) =>
                      value == null || value.isEmpty ? 'Required' : null,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _unitDropdown(
                        label: 'Purchase unit',
                        value: _purchaseUnit,
                        onChanged: (value) {
                          setState(() {
                            _purchaseUnit = value;
                            _refreshConversion();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _unitDropdown(
                        label: 'Stock unit',
                        value: _stockUnit,
                        onChanged: (value) {
                          setState(() {
                            _stockUnit = value;
                            _refreshConversion();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _field(
                        _conversionCtrl,
                        'Conversion',
                        number: true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _field(
                        _priceCtrl,
                        'Price (${CurrencyFormatter.defaultSymbol.trim().isEmpty ? 'QAR' : CurrencyFormatter.defaultSymbol.trim()})',
                        number: true,
                        allowNegative: false,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _field(
                        _minQtyCtrl,
                        'Min qty',
                        number: true,
                        allowNegative: false,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _field(
                        _leadCtrl,
                        'Lead days',
                        number: true,
                        allowNegative: false,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                        child: _field(_validFromCtrl, 'Valid from yyyy-mm-dd')),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _field(_validToCtrl, 'Valid to yyyy-mm-dd')),
                  ],
                ),
                const SizedBox(height: 12),
                _field(_skuCtrl, 'Vendor SKU'),
                const SizedBox(height: 12),
                _field(_notesCtrl, 'Notes', maxLines: 2),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  value: _active,
                  onChanged: (value) => setState(() => _active = value),
                  contentPadding: EdgeInsets.zero,
                  title: Text('Active',
                      style: TextStyle(color: colors.textPrimary)),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submit,
          style: AppFormStyles.primaryButton(context),
          child: const Text('Save Price'),
        ),
      ],
    );
  }

  Widget _unitDropdown({
    required String label,
    required String value,
    required ValueChanged<String> onChanged,
  }) {
    final ingredientUnit = UnitUtils.normalize(_selectedIngredient?.unit);
    final allowedUnits = ingredientUnit.isEmpty
        ? UnitUtils.approvedUnits
        : UnitUtils.approvedUnits
            .where((unit) => UnitUtils.areCompatible(unit, ingredientUnit))
            .toList();
    final selected = allowedUnits.contains(value)
        ? value
        : (allowedUnits.isEmpty ? 'pieces' : allowedUnits.first);
    return DropdownButtonFormField<String>(
      value: selected,
      isExpanded: true,
      dropdownColor: context.appColors.surfaceRaised,
      style: TextStyle(color: context.appColors.textPrimary),
      decoration: AppFormStyles.inputDecoration(context, label: label),
      items: allowedUnits
          .map(
            (unit) => DropdownMenuItem<String>(
              value: unit,
              child: Text(unit),
            ),
          )
          .toList(),
      onChanged: (next) {
        if (next != null) onChanged(next);
      },
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool number = false,
    bool allowNegative = true,
    int maxLines = 1,
  }) {
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: number
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      style: TextStyle(color: context.appColors.textPrimary),
      decoration: AppFormStyles.inputDecoration(context, label: label),
      validator: (value) {
        if (!number) return null;
        final clean = value?.trim() ?? '';
        if (clean.isEmpty) return null;
        final parsed = double.tryParse(clean);
        if (parsed == null || !parsed.isFinite) return 'Invalid number';
        if (!allowNegative && parsed < 0) return 'Must be ≥ 0';
        return null;
      },
    );
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final ingredient = widget.ingredients.cast<IngredientModel?>().firstWhere(
          (item) => item?.id == _ingredientId,
          orElse: () => null,
        );
    if (ingredient == null) return;
    final purchaseUnit = UnitUtils.normalize(_purchaseUnit);
    final stockUnit = UnitUtils.normalize(_stockUnit);
    final autoConversion = UnitUtils.conversionFactorToStockUnit(
      purchaseUnit: purchaseUnit,
      stockUnit: stockUnit,
    );
    if (autoConversion == null) {
      showAppErrorDialog(
        context,
        Exception(
          'Purchase unit must be compatible with ${ingredient.name} stock unit (${ingredient.unit}). Use ${UnitUtils.describeCompatibleUnits(ingredient.unit)}.',
        ),
      );
      return;
    }
    final conversion =
        double.tryParse(_conversionCtrl.text.trim()) ?? autoConversion;
    final price = double.tryParse(_priceCtrl.text.trim()) ?? 0;
    if (conversion <= 0 || price <= 0) {
      showAppErrorDialog(
        context,
        Exception('Price and conversion must be greater than zero.'),
      );
      return;
    }
    final validFromRaw = _validFromCtrl.text.trim();
    final validToRaw = _validToCtrl.text.trim();
    final validFrom = _parseDate(validFromRaw);
    final validTo = _parseDate(validToRaw);
    if ((validFromRaw.isNotEmpty && validFrom == null) ||
        (validToRaw.isNotEmpty && validTo == null)) {
      showAppErrorDialog(
        context,
        Exception('Use yyyy-mm-dd format for valid from / valid to dates.'),
      );
      return;
    }
    if (validFrom != null && validTo != null && validTo.isBefore(validFrom)) {
      showAppErrorDialog(
        context,
        Exception('Valid to date cannot be earlier than valid from date.'),
      );
      return;
    }
    final mergedBranchIds = {
      ...?widget.existing?.branchIds,
      ...widget.branchIds,
    }.map((id) => id.trim()).where((id) => id.isNotEmpty).toList()
      ..sort();
    Navigator.pop(
      context,
      SupplierItemPrice(
        id: widget.existing?.id ?? '',
        supplierId: widget.supplier.id,
        supplierName: widget.supplier.companyName,
        ingredientId: ingredient.id,
        ingredientName: ingredient.name,
        branchIds: mergedBranchIds,
        purchaseUnit: purchaseUnit,
        stockUnit: stockUnit,
        conversionFactorToStockUnit: conversion,
        pricePerPurchaseUnit: price,
        normalizedUnitCost: price / conversion,
        minOrderQty: (double.tryParse(_minQtyCtrl.text.trim()) ?? 0).clamp(0, double.infinity).toDouble(),
        leadTimeDays: (int.tryParse(_leadCtrl.text.trim()) ??
                double.tryParse(_leadCtrl.text.trim())?.round() ??
                0)
            .clamp(0, 3650),
        validFrom: validFrom,
        validTo: validTo,
        isActive: _active,
        vendorSku: _skuCtrl.text.trim(),
        notes: _notesCtrl.text.trim(),
        source: widget.existing?.source ?? 'manual',
      ),
    );
  }

  void _syncIngredientUnits() {
    if (widget.existing != null) return;
    final ingredient = _selectedIngredient;
    if (ingredient == null) {
      return;
    }
    final unit = UnitUtils.normalize(ingredient.unit).isEmpty
        ? 'pieces'
        : UnitUtils.normalize(ingredient.unit);
    _purchaseUnit = unit;
    _stockUnit = unit;
    _refreshConversion();
  }

  IngredientModel? get _selectedIngredient {
    return widget.ingredients.cast<IngredientModel?>().firstWhere(
          (item) => item?.id == _ingredientId,
          orElse: () => null,
        );
  }

  void _refreshConversion() {
    final conversion = UnitUtils.conversionFactorToStockUnit(
      purchaseUnit: _purchaseUnit,
      stockUnit: _stockUnit,
    );
    if (conversion != null) {
      _conversionCtrl.text = conversion.toString();
    }
  }

  static DateTime? _parseDate(String value) {
    final clean = value.trim();
    if (clean.isEmpty) return null;
    return DateTime.tryParse(clean);
  }

  static String _dateText(DateTime? date) {
    if (date == null) return '';
    return DateFormat('yyyy-MM-dd').format(date);
  }
}
