import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import '../Models/IngredientModel.dart';
import '../services/ingredients/IngredientService.dart';
import 'package:provider/provider.dart';
import '../Models/inventory/supplier.dart';
import '../services/inventory/PurchaseOrderService.dart';
import 'BarcodeScannerListener.dart';

class IngredientFormSheet extends StatefulWidget {
  final IngredientModel? existing;
  final List<String> branchIds;
  final IngredientService service;
  final String? prefilledBarcode;

  const IngredientFormSheet({
    super.key,
    required this.existing,
    required this.branchIds,
    required this.service,
    this.prefilledBarcode,
  });

  @override
  State<IngredientFormSheet> createState() => _IngredientFormSheetState();
}

class _IngredientFormSheetState extends State<IngredientFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtr = TextEditingController();
  final _costCtr = TextEditingController();
  final _stockCtr = TextEditingController();
  final _minThresholdCtr = TextEditingController();
  final _shelfLifeCtr = TextEditingController();
  final _skuCtr = TextEditingController();
  final _barcodeCtr = TextEditingController();

  late String _category;
  late String _unit;
  late List<String> _allergenTags;
  late bool _isPerishable;
  late bool _isActive;
  File? _pickedImage;
  String? _existingImageUrl;
  bool _isLoading = false;
  final _imagePicker = ImagePicker();

  late List<String> _previousSupplierIds;
  late List<String> _supplierIds;
  List<IngredientModel> _masterIngredients = [];
  bool _isExistingFromMaster = false;
  String? _selectedMasterId;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtr.text = e?.name ?? '';
    _costCtr.text = e != null ? e.costPerUnit.toString() : '';
    final targetBranch =
        widget.branchIds.isNotEmpty ? widget.branchIds.first : "default";
    _stockCtr.text = e != null ? e.getStock(targetBranch).toString() : '';
    _minThresholdCtr.text =
        e != null ? e.getMinThreshold(targetBranch).toString() : '';
    _shelfLifeCtr.text = e?.shelfLifeDays?.toString() ?? '';
    _skuCtr.text = e?.sku ?? '';
    _barcodeCtr.text = e?.barcode ?? widget.prefilledBarcode ?? '';

    // Fix for assertion error: value must be in items.
    // If the database has an unknown value like "Burger", we fallback to "other".
    final catValue = e?.category ?? IngredientModel.categories.first;
    _category =
        IngredientModel.categories.contains(catValue) ? catValue : 'other';

    final unitValue = e?.unit ?? IngredientModel.units.first;
    _unit = IngredientModel.units.contains(unitValue) ? unitValue : 'pieces';

    _allergenTags = List.from(e?.allergenTags ?? []);
    _isPerishable = e?.isPerishable ?? false;
    _isActive = e?.isActive ?? true;
    _existingImageUrl = e?.imageUrl;
    _supplierIds = List.from(e?.supplierIds ?? []);
    _previousSupplierIds = List.from(e?.supplierIds ?? []);
    
    if (widget.existing == null) {
      _loadMasterIngredients();
    }
  }

  Future<void> _loadMasterIngredients() async {
    try {
      final list = await widget.service.getAllGlobalIngredients();
      if (mounted) {
        setState(() {
          _masterIngredients = list;
        });
      }
    } catch (e) {
      debugPrint('Error loading master ingredients: $e');
    }
  }

  void _onMasterIngredientSelected(IngredientModel master) {
    setState(() {
      _isExistingFromMaster = true;
      _selectedMasterId = master.id;
      _nameCtr.text = master.name;
      _costCtr.text = master.costPerUnit.toString();
      _skuCtr.text = master.sku ?? '';
      _barcodeCtr.text = master.barcode ?? '';
      
      final catValue = master.category;
      _category = IngredientModel.categories.contains(catValue) ? catValue : 'other';
      
      final unitValue = master.unit;
      _unit = IngredientModel.units.contains(unitValue) ? unitValue : 'pieces';
      
      _allergenTags = List.from(master.allergenTags);
      _isPerishable = master.isPerishable;
      _shelfLifeCtr.text = master.shelfLifeDays?.toString() ?? '';
      _existingImageUrl = master.imageUrl;
      _supplierIds = List.from(master.supplierIds);
      
      // Note: branchStocks and branchMinThresholds are NOT copied fully,
      // as they are branch-specific. We only care about linking the ID.
    });
  }

  @override
  void dispose() {
    _nameCtr.dispose();
    _costCtr.dispose();
    _stockCtr.dispose();
    _minThresholdCtr.dispose();
    _shelfLifeCtr.dispose();
    _skuCtr.dispose();
    _barcodeCtr.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final xFile = await _imagePicker.pickImage(source: ImageSource.gallery);
    if (xFile != null) {
      setState(() => _pickedImage = File(xFile.path));
    }
  }

  Future<String?> _uploadImage(String ingredientId) async {
    if (_pickedImage == null) return _existingImageUrl;
    final ref =
        FirebaseStorage.instance.ref().child('ingredients/$ingredientId.jpg');
    await ref.putFile(_pickedImage!);
    return await ref.getDownloadURL();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);

    try {
      final String docId = widget.existing?.id ?? _selectedMasterId ?? _nameCtr.text.trim();
      
      // If we are "creating" but actually linking to a master, fetch its latest state first
      // to ensure we don't overwrite other branches' data.
      IngredientModel? baseIngredient = widget.existing;
      if (baseIngredient == null && _selectedMasterId != null) {
        baseIngredient = await widget.service.getIngredient(_selectedMasterId!);
      }

      final String? finalImageUrl = await _uploadImage(docId);
      final now = DateTime.now();

      final targetBranch =
          widget.branchIds.isNotEmpty ? widget.branchIds.first : "default";
      final parsedStock = double.parse(_stockCtr.text.trim());
      final parsedMin = double.parse(_minThresholdCtr.text.trim());

      final existingStocks =
          Map<String, double>.from(baseIngredient?.branchStocks ?? {});
      existingStocks[targetBranch] = parsedStock;

      final existingMins =
          Map<String, double>.from(baseIngredient?.branchMinThresholds ?? {});
      existingMins[targetBranch] = parsedMin;
      
      final Set<String> allBranchIds = Set.from(baseIngredient?.branchIds ?? []);
      allBranchIds.addAll(widget.branchIds);

      final i = IngredientModel(
        id: docId,
        name: _nameCtr.text.trim(),
        category: _category,
        unit: _unit,
        costPerUnit: double.parse(_costCtr.text.trim()),
        branchStocks: existingStocks,
        branchMinThresholds: existingMins,
        isPerishable: _isPerishable,
        shelfLifeDays: _isPerishable && _shelfLifeCtr.text.isNotEmpty
            ? int.parse(_shelfLifeCtr.text.trim())
            : null,
        allergenTags: _allergenTags,
        supplierIds: _supplierIds,
        branchIds: allBranchIds.toList(),
        imageUrl: finalImageUrl,
        isActive: _isActive,
        sku: _skuCtr.text.trim(),
        barcode: _barcodeCtr.text.trim(),
        createdAt: widget.existing?.createdAt ?? now,
        updatedAt: now,
      );

      if (widget.existing == null) {
        await widget.service.addIngredient(i);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Ingredient Added'),
                backgroundColor: Colors.green),
          );
        }
      } else {
        await widget.service.updateIngredient(i, _previousSupplierIds);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Ingredient Updated'),
                backgroundColor: Colors.green),
          );
        }
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Error saving: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _buildPhotoField() {
    return GestureDetector(
      onTap: _pickImage,
      child: Center(
        child: CircleAvatar(
          radius: 40,
          backgroundColor: Colors.deepPurple.shade50,
          backgroundImage: _pickedImage != null
              ? FileImage(_pickedImage!)
              : (_existingImageUrl != null
                  ? NetworkImage(_existingImageUrl!)
                  : null) as ImageProvider?,
          child: _pickedImage == null && _existingImageUrl == null
              ? Icon(Icons.add_a_photo,
                  size: 30, color: Colors.deepPurple.shade300)
              : null,
        ),
      ),
    );
  }

  void _toggleAllergen(String tag) {
    setState(() {
      if (_allergenTags.contains(tag)) {
        _allergenTags.remove(tag);
      } else {
        _allergenTags.add(tag);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return BarcodeScannerListener(
      onBarcodeScanned: (barcode) async {
        if (!mounted) return;
        final existingIngredient =
            await widget.service.findByBarcode(barcode, widget.branchIds);
        if (existingIngredient != null &&
            existingIngredient.id != widget.existing?.id) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                    'Barcode already assigned to: ${existingIngredient.name}'),
                backgroundColor: Colors.orange,
              ),
            );
          }
        } else {
          setState(() {
            _barcodeCtr.text = barcode;
          });
        }
      },
      child: Container(
        padding: EdgeInsets.only(
          left: 24,
          right: 24,
          top: 24,
          bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        ),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.existing == null
                      ? 'Add Ingredient'
                      : 'Edit Ingredient',
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),

                _buildPhotoField(),
                const SizedBox(height: 16),

                // Active Toggle (Only on Edit)
                if (widget.existing != null)
                  SwitchListTile(
                    title: const Text('Active Ingredient',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    value: _isActive,
                    activeThumbColor: Theme.of(context).colorScheme.primary,
                    onChanged: (v) => setState(() => _isActive = v),
                  ),

                // Name with Autocomplete
                Autocomplete<IngredientModel>(
                  displayStringForOption: (option) => option.name,
                  initialValue: TextEditingValue(text: _nameCtr.text),
                  optionsBuilder: (TextEditingValue textEditingValue) {
                    if (textEditingValue.text.isEmpty) {
                      return const Iterable<IngredientModel>.empty();
                    }
                    return _masterIngredients.where((IngredientModel option) {
                      return option.name
                          .toLowerCase()
                          .contains(textEditingValue.text.toLowerCase());
                    });
                  },
                  onSelected: _onMasterIngredientSelected,
                  fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                    // Sync our controller with the autocomplete controller
                    if (_nameCtr.text != controller.text && _nameCtr.text.isNotEmpty && controller.text.isEmpty) {
                       controller.text = _nameCtr.text;
                    }
                    controller.addListener(() {
                      _nameCtr.text = controller.text;
                    });
                    
                    return TextFormField(
                      controller: controller,
                      focusNode: focusNode,
                      decoration: InputDecoration(
                        labelText: 'Ingredient Name *',
                        hintText: 'Search or enter new name...',
                        prefixIcon: const Icon(Icons.egg_alt_outlined),
                        suffixIcon: _isExistingFromMaster 
                          ? IconButton(
                              icon: const Icon(Icons.clear, color: Colors.orange),
                              onPressed: () {
                                setState(() {
                                  _isExistingFromMaster = false;
                                  _selectedMasterId = null;
                                  controller.clear();
                                  _nameCtr.clear();
                                });
                              },
                              tooltip: 'Clear Selection',
                            )
                          : null,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                        helperText: _isExistingFromMaster 
                          ? 'Linked to existing database item' 
                          : 'New ingredient will be added to catalog',
                        helperStyle: TextStyle(
                          color: _isExistingFromMaster ? Colors.orange.shade700 : Colors.blue.shade700,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      validator: (v) => v!.trim().isEmpty ? 'Required' : null,
                    );
                  },
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _skuCtr,
                        decoration: InputDecoration(
                          labelText: 'SKU (Optional)',
                          prefixIcon: const Icon(Icons.code),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextFormField(
                        controller: _barcodeCtr,
                        readOnly: widget.prefilledBarcode != null,
                        decoration: InputDecoration(
                          labelText: 'Barcode (Optional)',
                          prefixIcon: const Icon(Icons.qr_code_2),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Category & Unit Row
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _category,
                        decoration: InputDecoration(
                          labelText: 'Category *',
                          prefixIcon: const Icon(Icons.category_outlined),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        items: IngredientModel.categories.map((c) {
                          return DropdownMenuItem(
                            value: c,
                            child: Text(IngredientModel.categoryLabel(c)),
                          );
                        }).toList(),
                        onChanged: (v) => setState(() => _category = v!),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _unit,
                        decoration: InputDecoration(
                          labelText: 'Unit *',
                          prefixIcon: const Icon(Icons.scale_outlined),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        items: IngredientModel.units.map((u) {
                          return DropdownMenuItem(value: u, child: Text(u));
                        }).toList(),
                        onChanged: (v) => setState(() => _unit = v!),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Cost & Initial Stock & Min Threshold
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _costCtr,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                        ],
                        decoration: InputDecoration(
                          labelText: 'Cost/Unit *',
                          prefixIcon: const Icon(Icons.attach_money),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) => v!.trim().isEmpty ? 'Required' : null,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _stockCtr,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                        ],
                        decoration: InputDecoration(
                          labelText: widget.existing == null
                              ? 'Initial Stock'
                              : 'Current Stock',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) => v!.trim().isEmpty ? 'Required' : null,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _minThresholdCtr,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                        ],
                        decoration: InputDecoration(
                          labelText: 'Min Alert',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) => v!.trim().isEmpty ? 'Required' : null,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Perishable handling
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Is Perishable?',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: const Text('Requires expiration tracking (FIFO)'),
                  value: _isPerishable,
                  activeThumbColor: Theme.of(context).colorScheme.primary,
                  onChanged: (v) {
                    setState(() {
                      _isPerishable = v;
                      if (!v) _shelfLifeCtr.clear();
                    });
                  },
                ),

                if (_isPerishable) ...[
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _shelfLifeCtr,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Expected Shelf Life (Days) *',
                      prefixIcon: const Icon(Icons.timer_outlined),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    validator: (v) {
                      if (_isPerishable && v!.trim().isEmpty) {
                        return 'Required for perishable';
                      }
                      return null;
                    },
                  ),
                ],
                const SizedBox(height: 24),
                
                // Preferred Suppliers Selection
                const Text('Preferred Suppliers',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                StreamBuilder<List<Supplier>>(
                  stream: Provider.of<PurchaseOrderService>(context, listen: false)
                      .streamSuppliers([], isActive: true),
                  builder: (context, snapshot) {
                    if (!snapshot.hasData) {
                      return const Text('Loading suppliers...');
                    }
                    final suppliers = snapshot.data!;
                    if (suppliers.isEmpty) {
                      return const Text('No active suppliers found. Add them in the Purchases section.',
                          style: TextStyle(color: Colors.grey, fontStyle: FontStyle.italic));
                    }
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: suppliers.map((supplier) {
                        final isSelected = _supplierIds.contains(supplier.id);
                        return ChoiceChip(
                          label: Text(supplier.companyName),
                          selected: isSelected,
                          onSelected: (selected) {
                            setState(() {
                              if (selected) {
                                _supplierIds.add(supplier.id);
                              } else {
                                _supplierIds.remove(supplier.id);
                              }
                            });
                          },
                          selectedColor: Colors.deepPurple.shade100,
                          labelStyle: TextStyle(
                            color: isSelected ? Colors.deepPurple.shade900 : Colors.black87,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
                const SizedBox(height: 24),

                // Allergens Selection
                const Text('Allergen Tags',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: IngredientModel.allergens.map((tag) {
                    final isSelected = _allergenTags.contains(tag);
                    return ChoiceChip(
                      label: Text(IngredientModel.allergenLabel(tag)),
                      selected: isSelected,
                      onSelected: (_) => _toggleAllergen(tag),
                      selectedColor: Colors.red.shade100,
                      labelStyle: TextStyle(
                        color:
                            isSelected ? Colors.red.shade900 : Colors.black87,
                        fontWeight:
                            isSelected ? FontWeight.bold : FontWeight.normal,
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 32),

                // Buttons
                _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.pop(context),
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const Text('Cancel',
                                  style: TextStyle(fontSize: 16)),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: ElevatedButton(
                              onPressed: _save,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF8AB4F8),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: Text(
                                widget.existing == null
                                    ? 'Add'
                                    : 'Save Changes',
                                style: const TextStyle(
                                    fontSize: 16,
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        ],
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
