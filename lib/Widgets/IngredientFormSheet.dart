
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import '../constants.dart';
import '../Models/IngredientModel.dart';
import 'AppCachedImage.dart';
import 'AppErrorDialog.dart';
import 'TimeUtils.dart';
import '../services/ingredients/ingredient_service.dart';
import 'package:provider/provider.dart';
import '../Models/inventory/supplier.dart';
import '../services/inventory/purchase_order_service.dart';
import 'BarcodeScannerListener.dart';
import 'inventory_barcode_scanner.dart';
import 'SafeDropdown.dart';
import '../theme/app_theme_tokens.dart';
import '../utils/currency_formatter.dart';
import '../utils/perishable_batch_utils.dart';
import '../main.dart';
import 'Permissions.dart';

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
  TextEditingController? _autoCompleteCtr;

  void _onAutoCompleteChanged() {
    if (_autoCompleteCtr == null) return;
    if (_isExistingFromMaster && _selectedMasterId != null) {
      final matched = _masterIngredients.firstWhere(
        (m) => m.id == _selectedMasterId,
        orElse: () => IngredientModel(
          id: '',
          branchIds: [],
          name: '',
          category: '',
          unit: '',
          costPerUnit: 0.0,
          branchStocks: {},
          branchMinThresholds: {},
          supplierIds: [],
          allergenTags: [],
          isPerishable: false,
          isActive: true,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );
      if (matched.name.isNotEmpty &&
          _autoCompleteCtr!.text.trim().toLowerCase() != matched.name.toLowerCase()) {
        setState(() {
          _isExistingFromMaster = false;
          _selectedMasterId = null;
        });
      }
    }
    _nameCtr.text = _autoCompleteCtr!.text;
  }
  final _formKey = GlobalKey<FormState>();
  final _nameCtr = TextEditingController();
  final _nameArCtr = TextEditingController();
  final _costCtr = TextEditingController();
  final _stockCtr = TextEditingController();
  final _minThresholdCtr = TextEditingController();
  final _parLevelCtr = TextEditingController();
  final _shelfLifeCtr = TextEditingController();
  final _initialBatchIdCtr = TextEditingController();
  DateTime? _initialExpiryDate;
  final _skuCtr = TextEditingController();
  final _barcodeCtr = TextEditingController();
  final _yieldPercentageCtr = TextEditingController();
  final _purchaseUnitSizeCtr = TextEditingController();
  final _storageLocationCtr = TextEditingController();
  String? _purchaseUnitType;

  late String _category;
  late String _unit;
  late List<String> _allergenTags;
  late bool _isPerishable;
  late bool _isActive;
  late bool _isGlobal; // ✅ Apply to All Branches
  Uint8List? _pickedImageBytes;
  String _pickedImageExtension = 'jpg';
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
    _nameArCtr.text = e?.nameAr ?? '';
    _costCtr.text = e != null ? _formatUnitCostForInput(e.costPerUnit) : '';
    final targetBranch = _primaryBranchId();
    _stockCtr.text = e != null && targetBranch != null
        ? e.getStock(targetBranch).toString()
        : '';
    _minThresholdCtr.text = e != null && targetBranch != null
        ? e.getMinThreshold(targetBranch).toString()
        : '';
    _parLevelCtr.text = e != null && targetBranch != null
        ? e.getParLevel(targetBranch).toString()
        : '';
    _shelfLifeCtr.text = e?.shelfLifeDays?.toString() ?? '';
    _initialExpiryDate = e?.expiryDate;
    _skuCtr.text = e?.sku ?? '';
    _barcodeCtr.text = e?.barcode ?? widget.prefilledBarcode ?? '';
    _yieldPercentageCtr.text = _formatTrimmedNumber(e?.effectiveYieldPercent ?? 100.0);
    _purchaseUnitSizeCtr.text =
        (e?.purchaseUnitSize != null && e!.purchaseUnitSize! > 0)
            ? _formatTrimmedNumber(e.purchaseUnitSize!)
            : '';
    _storageLocationCtr.text = e?.storageZone ?? '';
    _purchaseUnitType = _canonicalPurchaseUnit(e?.purchaseUnit);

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
    _isGlobal = e?.isGlobal ?? true;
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
      _costCtr.text = _formatUnitCostForInput(master.costPerUnit);
      _skuCtr.text = master.sku ?? '';
      _barcodeCtr.text = master.barcode ?? '';

      final catValue = master.category;
      _category =
          IngredientModel.categories.contains(catValue) ? catValue : 'other';

      final unitValue = master.unit;
      _unit = IngredientModel.units.contains(unitValue) ? unitValue : 'pieces';

      _allergenTags = List.from(master.allergenTags);
      _isPerishable = master.isPerishable;
      _shelfLifeCtr.text = master.shelfLifeDays?.toString() ?? '';
      _existingImageUrl = master.imageUrl;
      _supplierIds = List.from(master.supplierIds);
      _yieldPercentageCtr.text =
          _formatTrimmedNumber(master.effectiveYieldPercent);
      _purchaseUnitSizeCtr.text =
          (master.purchaseUnitSize != null && master.purchaseUnitSize! > 0)
              ? _formatTrimmedNumber(master.purchaseUnitSize!)
              : '';
      _storageLocationCtr.text = master.storageZone ?? '';
      _purchaseUnitType = _canonicalPurchaseUnit(master.purchaseUnit);

      // Note: branchStocks and branchMinThresholds are NOT copied fully,
      // as they are branch-specific. We only care about linking the ID.
    });
  }

  @override
  void dispose() {
    _autoCompleteCtr?.removeListener(_onAutoCompleteChanged);
    _nameCtr.dispose();
    _nameArCtr.dispose();
    _costCtr.dispose();
    _stockCtr.dispose();
    _minThresholdCtr.dispose();
    _parLevelCtr.dispose();
    _shelfLifeCtr.dispose();
    _initialBatchIdCtr.dispose();
    _skuCtr.dispose();
    _barcodeCtr.dispose();
    _yieldPercentageCtr.dispose();
    _purchaseUnitSizeCtr.dispose();
    _storageLocationCtr.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      final xFile = await _imagePicker.pickImage(source: ImageSource.gallery);
      if (xFile == null) return;
      final bytes = await xFile.readAsBytes();
      final extension = _detectImageExtension(bytes);
      if (extension == null) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception('Please choose a valid JPG, PNG, or WebP image.'),
          );
        }
        return;
      }
      if (bytes.length > 5 * 1024 * 1024) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception('Image is too large. Please choose an image under 5 MB.'),
          );
        }
        return;
      }
      setState(() {
        _pickedImageBytes = bytes;
        _pickedImageExtension = extension;
      });
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Could not read this image. Please choose another file.'),
        );
      }
    }
  }

  Future<String?> _uploadImage(String ingredientId) async {
    if (_pickedImageBytes == null) return _existingImageUrl;
    final ref = FirebaseStorage.instance
        .ref()
        .child('ingredients/$ingredientId.$_pickedImageExtension');
    await ref.putData(
      _pickedImageBytes!,
      SettableMetadata(contentType: _contentTypeFor(_pickedImageExtension)),
    );
    return await ref.getDownloadURL();
  }

  String? _detectImageExtension(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    return null;
  }

  String _contentTypeFor(String extension) {
    switch (extension.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      default:
        return 'image/jpeg';
    }
  }

  String? _primaryBranchId() {
    for (final raw in widget.branchIds) {
      final id = raw.trim();
      if (id.isNotEmpty) return id;
    }
    return null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);

    try {
      final userScope = context.read<UserScopeService>();
      final recordedBy = userScope.userIdentifier.isNotEmpty
          ? userScope.userIdentifier
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');
      final recordedByName = userScope.displayName.isNotEmpty
          ? userScope.displayName
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : recordedBy);
      final String docId =
          widget.existing?.id ?? _selectedMasterId ?? FirebaseFirestore.instance.collection(AppConstants.collectionIngredients).doc().id;

      // If we are "creating" but actually linking to a master, fetch its latest state first
      // to ensure we don't overwrite other branches' data.
      IngredientModel? baseIngredient = widget.existing;
      if (baseIngredient == null && _selectedMasterId != null) {
        baseIngredient = await widget.service.getIngredient(_selectedMasterId!);
      }

      final barcode = _barcodeCtr.text.trim().isEmpty
          ? ''
          : (InventoryBarcodeInput.normalizeAndValidate(_barcodeCtr.text) ??
              (throw Exception('Enter a valid barcode.')));
      if (barcode.isNotEmpty) {
        final existingBarcodeOwner =
            await widget.service.findByBarcode(barcode, widget.branchIds);
        if (existingBarcodeOwner != null &&
            existingBarcodeOwner.id != widget.existing?.id &&
            existingBarcodeOwner.id != baseIngredient?.id) {
          throw Exception(
              'Barcode already assigned to ${existingBarcodeOwner.name}.');
        }
      }

      final String? finalImageUrl = await _uploadImage(docId);
      final now = DateTime.now();

      final targetBranch = _primaryBranchId();
      if (targetBranch == null) {
        throw Exception('Select a branch before saving ingredient stock.');
      }
      final parsedStock = _parseNonNegativeDouble(_stockCtr.text);
      final parsedMin = _parseNonNegativeDouble(_minThresholdCtr.text);
      final parsedCost = _parseNonNegativeDouble(_costCtr.text);
      final parsedPar = _parLevelCtr.text.trim().isEmpty ? 0.0 : _parseNonNegativeDouble(_parLevelCtr.text);
      final parsedShelfLife =
          _isPerishable ? int.tryParse(_shelfLifeCtr.text.trim()) : null;
      if (_isPerishable && (parsedShelfLife == null || parsedShelfLife <= 0)) {
        throw Exception('Shelf life must be a positive number of days.');
      }

      final existingStocks =
          Map<String, double>.from(baseIngredient?.branchStocks ?? {});
      existingStocks[targetBranch] = parsedStock;

      final existingMins =
          Map<String, double>.from(baseIngredient?.branchMinThresholds ?? {});
      existingMins[targetBranch] = parsedMin;

      final existingPars =
          Map<String, double>.from(baseIngredient?.branchParLevels ?? {});
      existingPars[targetBranch] = parsedPar;

      final existingReserved =
          Map<String, double>.from(baseIngredient?.branchReservedStocks ?? {});
      final existingInTransit =
          Map<String, double>.from(baseIngredient?.branchInTransitStocks ?? {});

      final existingBatchSource = baseIngredient ?? widget.existing;
      var branchExpiryBatches = <String, List<Map<String, dynamic>>>{
        for (final entry
            in (existingBatchSource?.branchExpiryBatches ?? const {}).entries)
          entry.key: entry.value
              .map((batch) => Map<String, dynamic>.from(batch))
              .toList(),
      };
      if (_isPerishable) {
        final previousStock =
            existingBatchSource?.getStock(targetBranch) ?? 0.0;
        final stockDelta = parsedStock - previousStock;
        final currentBatches = branchExpiryBatches[targetBranch] ?? const [];
        if (stockDelta > 0.0001) {
          final mutation = PerishableBatchUtils.addBatch(
            currentBatches,
            quantity: stockDelta,
            branchId: targetBranch,
            unit: _unit,
            costPerUnit: parsedCost,
            receivedAt: TimeUtils.nowQatar(),
            sourceType: widget.existing == null
                ? 'ingredient_initial_stock'
                : 'ingredient_edit_stock_in',
            sourceId: docId,
            batchId: _initialBatchIdCtr.text.trim().isNotEmpty
                ? _initialBatchIdCtr.text.trim()
                : null,
            expiryDate: _initialExpiryDate,
            shelfLifeDaysSnapshot: parsedShelfLife,
          );
          branchExpiryBatches[targetBranch] = mutation.batches;
        } else if (stockDelta < -0.0001) {
          final mutation = PerishableBatchUtils.consumeFifo(
            currentBatches,
            quantity: stockDelta.abs(),
            includeExpired: true,
            includeUnknown: true,
          );
          branchExpiryBatches[targetBranch] = mutation.batches;
        } else if (currentBatches.isNotEmpty) {
          branchExpiryBatches[targetBranch] = currentBatches.map((batch) {
            final copy = Map<String, dynamic>.from(batch);
            if (_initialExpiryDate != null) {
              final exp = copy['expiryDate'];
              if (exp == null ||
                  copy['status'] == PerishableBatchUtils.statusUnknownExpiry) {
                copy['expiryDate'] =
                    Timestamp.fromDate(_initialExpiryDate!);
                copy['status'] = PerishableBatchUtils.statusActive;
                copy.remove('warning');
              }
            }
            return copy;
          }).toList();
        } else if (parsedStock > 0 && _initialExpiryDate != null) {
          final mutation = PerishableBatchUtils.addBatch(
            const [],
            quantity: parsedStock,
            branchId: targetBranch,
            unit: _unit,
            costPerUnit: parsedCost,
            receivedAt: TimeUtils.nowQatar(),
            sourceType: 'ingredient_initial_stock',
            sourceId: docId,
            batchId: _initialBatchIdCtr.text.trim().isNotEmpty
                ? _initialBatchIdCtr.text.trim()
                : null,
            expiryDate: _initialExpiryDate,
            shelfLifeDaysSnapshot: parsedShelfLife,
          );
          branchExpiryBatches[targetBranch] = mutation.batches;
        }
      } else {
        branchExpiryBatches = {};
      }

      final Set<String> allBranchIds =
          Set.from(baseIngredient?.branchIds ?? []);
      allBranchIds.addAll(
        widget.branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
      );

      final parsedYieldText = _yieldPercentageCtr.text.trim();
      final parsedYield =
          parsedYieldText.isEmpty ? 100.0 : double.tryParse(parsedYieldText);
      if (parsedYield == null ||
          !parsedYield.isFinite ||
          parsedYield <= 0 ||
          parsedYield > 100) {
        throw Exception('Yield percentage must be between 0.01% and 100%.');
      }
      final parsedPurchaseSizeText = _purchaseUnitSizeCtr.text.trim();
      final double? parsedPurchaseUnitSize = parsedPurchaseSizeText.isEmpty
          ? null
          : double.tryParse(parsedPurchaseSizeText);
      if (parsedPurchaseSizeText.isNotEmpty &&
          (parsedPurchaseUnitSize == null ||
              !parsedPurchaseUnitSize.isFinite ||
              parsedPurchaseUnitSize <= 0)) {
        throw Exception('Purchase unit size must be greater than 0.');
      }

      final nameArVal = _nameArCtr.text.trim();
      final i = IngredientModel(
        id: docId,
        name: _nameCtr.text.trim(),
        nameAr: nameArVal.isNotEmpty ? nameArVal : null,
        category: _category,
        unit: _unit,
        costPerUnit: parsedCost,
        branchStocks: existingStocks,
        branchMinThresholds: existingMins,
        branchParLevels: existingPars,
        branchReservedStocks: existingReserved,
        branchInTransitStocks: existingInTransit,
        branchExpiryBatches: branchExpiryBatches,
        isPerishable: _isPerishable,
        shelfLifeDays: parsedShelfLife,
        expiryDate: _initialExpiryDate ??
            baseIngredient?.expiryDate ??
            widget.existing?.expiryDate,
        allergenTags: _allergenTags,
        supplierIds: _supplierIds,
        branchIds: allBranchIds.toList(),
        imageUrl: finalImageUrl,
        isActive: _isActive,
        isGlobal: _isGlobal,
        sku: _skuCtr.text.trim(),
        barcode: barcode,
        yieldPercent: parsedYield,
        purchaseUnitSize: parsedPurchaseUnitSize,
        purchaseUnit: _purchaseUnitType,
        storageZone: _storageLocationCtr.text.trim().isNotEmpty
            ? _storageLocationCtr.text.trim()
            : null,
        createdAt:
            baseIngredient?.createdAt ?? widget.existing?.createdAt ?? now,
        updatedAt: now,
      );

      bool isCreate = widget.existing == null && baseIngredient == null;
      try {
        if (isCreate) {
          await widget.service.addIngredient(
            i,
            recordedBy: recordedBy,
            recordedByName: recordedByName,
            recordedByEmail: userScope.userEmail,
            recordedByUid: userScope.userIdentifier,
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                  content: Text('Ingredient Added'),
                  backgroundColor: Colors.green),
            );
          }
        } else {
          await widget.service.updateIngredient(
            i,
            _previousSupplierIds,
            recordedBy: recordedBy,
            recordedByName: recordedByName,
            recordedByEmail: userScope.userEmail,
            recordedByUid: userScope.userIdentifier,
          );
        // Propagate unit change to all linked recipes
        final oldUnit = widget.existing?.unit;
        if (oldUnit != null && oldUnit != _unit) {
          try {
            await widget.service.propagateUnitChange(
              ingredientId: widget.existing!.id,
              oldUnit: oldUnit,
              newUnit: _unit,
            );
          } catch (e) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Ingredient updated, but some linked recipes or POs could not sync units.'),
                  backgroundColor: Colors.orange,
                ),
              );
            }
          }
        }
        if (mounted) {
          final previousCost = widget.existing?.costPerUnit ?? 0.0;
          final previousYield = widget.existing?.effectiveYieldPercent ?? 100.0;
          final costOrYieldChanged =
              (previousCost - i.costPerUnit).abs() > 0.000001 ||
                  (previousYield - i.effectiveYieldPercent).abs() > 0.01;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(costOrYieldChanged
                  ? 'Ingredient updated. Recalculating recipe costs in the background...'
                  : 'Ingredient Updated'),
              backgroundColor:
                  costOrYieldChanged ? Colors.blue.shade700 : Colors.green,
              duration: Duration(seconds: costOrYieldChanged ? 4 : 2),
            ),
          );
        }
      }
      if (mounted) Navigator.pop(context);
      } catch (e) {
        if (finalImageUrl != null && finalImageUrl != _existingImageUrl && finalImageUrl != baseIngredient?.imageUrl) {
          try {
            await FirebaseStorage.instance.ref().child('ingredients/$docId.$_pickedImageExtension').delete();
          } catch (_) {}
        }
        rethrow;
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception(_friendlySaveError(e)));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _friendlySaveError(dynamic error) {
    final message = error.toString();
    final lower = message.toLowerCase();
    if (lower.contains('permission-denied')) {
      return 'Your current access does not allow this ingredient change.';
    }
    if (lower.contains('unavailable') ||
        lower.contains('network') ||
        lower.contains('offline')) {
      return 'Ingredient could not be saved because the connection is unavailable. Please reconnect and try again.';
    }
    if (lower.contains('dart exception') ||
        lower.contains('firebase internal') ||
        lower.contains('internal')) {
      return 'Ingredient could not be saved right now. Refresh the screen and try again.';
    }
    return message
        .replaceFirst('Exception: ', '')
        .replaceFirst('Invalid argument(s): ', '');
  }

  Future<void> _confirmDelete() async {
    final existing = widget.existing;
    if (existing == null) return;

    final userScope = Provider.of<UserScopeService>(context, listen: false);
    if (!userScope.can(Permissions.canManageIngredients)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You do not have permission to delete ingredients.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete Ingredient?'),
        content: Text(
          '"${existing.name}" will be deactivated and hidden from all active inventory lists.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      setState(() => _isLoading = true);
      try {
        await widget.service.deleteIngredient(
          existing.id,
          existing.supplierIds,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('"${existing.name}" deleted.'),
              backgroundColor: Colors.green,
            ),
          );
          Navigator.pop(context);
        }
      } catch (e) {
        if (mounted) {
          showAppErrorDialog(context, Exception(_friendlySaveError(e)));
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  double _parseNonNegativeDouble(String value) {
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed.isNaN || parsed.isInfinite || parsed < 0) {
      throw Exception('Please enter valid non-negative numbers.');
    }
    return parsed;
  }

  Widget _buildPhotoField() {
    final colors = context.appColors;
    return GestureDetector(
      onTap: _pickImage,
      child: Center(
        child: ClipOval(
          child: SizedBox(
            width: 80,
            height: 80,
            child: _pickedImageBytes != null
                ? Image.memory(
                    _pickedImageBytes!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => _photoFallback(colors),
                  )
                : AppCachedImage(
                    imageUrl: _existingImageUrl,
                    width: 80,
                    height: 80,
                    fallbackIcon: Icons.add_a_photo,
                    fallbackIconSize: 30,
                    fallbackColor: colors.primary,
                    backgroundColor: colors.primary.withValues(alpha: 0.1),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _photoFallback(AppThemeColors colors) {
    return Container(
      color: colors.primary.withValues(alpha: 0.1),
      alignment: Alignment.center,
      child: Icon(Icons.add_a_photo, size: 30, color: colors.primary),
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

  Future<void> _applyScannedBarcode(String rawBarcode) async {
    final barcode = InventoryBarcodeInput.normalizeAndValidate(rawBarcode);
    if (barcode == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'That barcode is not valid. Try scanning again or enter it manually.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final existingIngredient =
        await widget.service.findByBarcode(barcode, widget.branchIds);
    if (!mounted) return;

    if (existingIngredient != null &&
        existingIngredient.id != widget.existing?.id &&
        existingIngredient.id != _selectedMasterId) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text('Barcode already assigned to: ${existingIngredient.name}'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() {
      _barcodeCtr.text = barcode;
    });
  }

  Future<void> _openBarcodeCameraScanner() async {
    final barcode = await InventoryCameraBarcodeScanner.open(
      context,
      title: 'Ingredient Barcode Scanner',
      helperText: 'Scan the product barcode to attach it to this ingredient.',
    );
    if (!mounted || barcode == null) return;
    await _applyScannedBarcode(barcode);
  }

  @override
  Widget build(BuildContext context) {
    return BarcodeScannerListener(
      onBarcodeScanned: (barcode) {
        _applyScannedBarcode(barcode);
      },
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Container(
            padding: EdgeInsets.only(
              left: 24,
              right: 24,
              top: 24,
              bottom: MediaQuery.of(context).viewInsets.bottom + 24,
            ),
            decoration: BoxDecoration(
              color: context.appColors.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(24)),
            ),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (widget.existing != null)
                      IconButton(
                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                        tooltip: 'Delete Ingredient',
                        onPressed: _isLoading ? null : _confirmDelete,
                      )
                    else
                      const SizedBox(width: 48),
                    Expanded(
                      child: Text(
                        widget.existing == null
                            ? 'Add Ingredient'
                            : 'Edit Ingredient',
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: context.appColors.textPrimary),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                _buildPhotoField(),
                const SizedBox(height: 16),

                // Active Toggle (Only on Edit)
                if (widget.existing != null)
                  SwitchListTile(
                    title: Text('Active Ingredient',
                        style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: context.appColors.textPrimary)),
                    value: _isActive,
                    activeColor: Theme.of(context).colorScheme.primary,
                    onChanged: (v) => setState(() => _isActive = v),
                  ),

                // ✅ Apply to All Branches toggle
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: _isGlobal
                        ? Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.06)
                        : Colors.grey.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _isGlobal
                          ? Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.25)
                          : Colors.grey.withValues(alpha: 0.15),
                    ),
                  ),
                  child: SwitchListTile(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    secondary: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: (_isGlobal
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey)
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        _isGlobal ? Icons.public : Icons.store_outlined,
                        color: _isGlobal
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey,
                        size: 20,
                      ),
                    ),
                    title: Text(
                      _isGlobal ? 'All Branches' : 'Branch-Specific',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: _isGlobal
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                    subtitle: Text(
                      _isGlobal
                          ? 'This ingredient is shared across all branches. New branches will inherit it automatically.'
                          : 'Only available to the current branch.',
                      style: TextStyle(
                          fontSize: 12,
                          color: _isGlobal
                              ? Theme.of(context).colorScheme.primary
                              : Colors.grey.shade600),
                    ),
                    value: _isGlobal,
                    activeColor: Theme.of(context).colorScheme.primary,
                    onChanged: (v) => setState(() => _isGlobal = v),
                  ),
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
                  optionsViewBuilder: (context, onSelected, options) {
                    final isDark = Theme.of(context).brightness == Brightness.dark;
                    return Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 4.0,
                        color: isDark ? const Color(0xFF34363A) : Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          width: MediaQuery.of(context).size.width - 48,
                          constraints: const BoxConstraints(maxHeight: 200),
                          child: ListView.builder(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            itemCount: options.length,
                            itemBuilder: (BuildContext context, int index) {
                              final IngredientModel option = options.elementAt(index);
                              return InkWell(
                                onTap: () => onSelected(option),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                  child: Text(
                                    option.name,
                                    style: TextStyle(
                                      color: isDark ? Colors.white : Colors.black87,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                  fieldViewBuilder:
                      (context, controller, focusNode, onFieldSubmitted) {
                    // Sync our controller with the autocomplete controller
                    if (_nameCtr.text != controller.text &&
                        _nameCtr.text.isNotEmpty &&
                        controller.text.isEmpty) {
                      controller.text = _nameCtr.text;
                    }
                    if (_autoCompleteCtr != controller) {
                      _autoCompleteCtr?.removeListener(_onAutoCompleteChanged);
                      _autoCompleteCtr = controller;
                      _autoCompleteCtr!.addListener(_onAutoCompleteChanged);
                    }

                    return TextFormField(
                      controller: controller,
                      focusNode: focusNode,
                      style: TextStyle(color: context.appColors.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Ingredient Name *',
                        hintText: 'Search or enter new name...',
                        prefixIcon: const Icon(Icons.egg_alt_outlined),
                        suffixIcon: _isExistingFromMaster
                            ? IconButton(
                                icon: const Icon(Icons.clear,
                                    color: Colors.orange),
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
                          color: _isExistingFromMaster
                              ? Colors.orange.shade700
                              : Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      validator: (v) => v!.trim().isEmpty ? 'Required' : null,
                    );
                  },
                ),
                const SizedBox(height: 12),

                // Arabic Name (Optional)
                TextFormField(
                  controller: _nameArCtr,
                  textDirection: TextDirection.rtl,
                  style: TextStyle(color: context.appColors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Ingredient Name (Arabic - اختياري)',
                    hintText: 'اسم المكوّن بالعربية',
                    hintTextDirection: TextDirection.rtl,
                    prefixIcon: const Icon(Icons.translate),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _skuCtr,
                        style: TextStyle(color: context.appColors.textPrimary),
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
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Barcode (Optional)',
                          prefixIcon: const Icon(Icons.qr_code_2),
                          suffixIcon: widget.prefilledBarcode != null
                              ? null
                              : IconButton(
                                  tooltip: 'Scan with camera',
                                  onPressed: _openBarcodeCameraScanner,
                                  icon:
                                      const Icon(Icons.qr_code_scanner_rounded),
                                ),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Category & Unit Row
                Builder(builder: (context) {
                  final categoryItems = SafeDropdown.uniqueItems(
                    IngredientModel.categories.map(
                      (c) => DropdownMenuItem<String>(
                        value: c,
                        child: Text(IngredientModel.categoryLabel(c)),
                      ),
                    ),
                  );
                  final unitItems = SafeDropdown.uniqueItems(
                    IngredientModel.units.map(
                      (u) => DropdownMenuItem<String>(value: u, child: Text(u)),
                    ),
                  );
                  return Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: SafeDropdown.value(
                            _category,
                            categoryItems,
                            fallback: SafeDropdown.fallbackValue(categoryItems),
                          ),
                          style: TextStyle(color: context.appColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'Category *',
                            prefixIcon: const Icon(Icons.category_outlined),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          items: categoryItems,
                          onChanged: (v) => setState(() => _category = v!),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: SafeDropdown.value(
                            _unit,
                            unitItems,
                            fallback: SafeDropdown.fallbackValue(unitItems),
                          ),
                          style: TextStyle(color: context.appColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'Unit *',
                            prefixIcon: const Icon(Icons.scale_outlined),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          items: unitItems,
                          onChanged: (v) => setState(() => _unit = v!),
                        ),
                      ),
                    ],
                  );
                }),
                const SizedBox(height: 16),

                // Cost & Initial Stock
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
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Cost/Unit *',
                          prefixIcon: const Icon(Icons.attach_money),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) return 'Required';
                          final val = double.tryParse(v.trim());
                          if (val == null || val < 0) return 'Invalid cost';
                          return null;
                        },
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextFormField(
                        controller: _stockCtr,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                        ],
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: widget.existing == null
                              ? 'Initial Stock *'
                              : 'Current Stock *',
                          prefixIcon: const Icon(Icons.inventory_2_outlined),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) return 'Required';
                          final val = double.tryParse(v.trim());
                          if (val == null || val < 0) return 'Invalid stock';
                          return null;
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Min Alert & PAR Level
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _minThresholdCtr,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                        ],
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Min Alert *',
                          prefixIcon: const Icon(Icons.warning_amber_outlined),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) return 'Required';
                          final val = double.tryParse(v.trim());
                          if (val == null || val < 0) return 'Invalid threshold';
                          return null;
                        },
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextFormField(
                        controller: _parLevelCtr,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                        ],
                        style: TextStyle(color: context.appColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'PAR Level (Optimal)',
                          prefixIcon: const Icon(Icons.flag_outlined),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        validator: (v) {
                          if (v == null || v.trim().isEmpty) return null;
                          final val = double.tryParse(v.trim());
                          if (val == null || val < 0) return 'Invalid PAR level';
                          return null;
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Perishable handling
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Is Perishable?',
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: context.appColors.textPrimary)),
                  subtitle: Text('Requires expiration tracking (FIFO)',
                      style: TextStyle(color: context.appColors.textSecondary)),
                  value: _isPerishable,
                  activeColor: Theme.of(context).colorScheme.primary,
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
                    style: TextStyle(color: context.appColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Expected Shelf Life (Days) *',
                      prefixIcon: const Icon(Icons.timer_outlined),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    validator: (v) {
                      if (!_isPerishable) return null;
                      if (v == null || v.trim().isEmpty) {
                        return 'Required for perishable';
                      }
                      final val = int.tryParse(v.trim());
                      if (val == null || val <= 0) {
                        return 'Enter a positive number of days';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.18),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 18,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Changing shelf life affects future stock batches only. Existing batches keep the expiry date they had when received.',
                            style: TextStyle(
                              color:
                                  Theme.of(context).textTheme.bodyMedium?.color,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _initialBatchIdCtr,
                          style: TextStyle(color: context.appColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'Initial Lot / Batch # (Optional)',
                            prefixIcon: const Icon(Icons.qr_code_2_outlined),
                            hintText: 'e.g. LOT-01',
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            final now = TimeUtils.nowQatar();
                            final shelfDays =
                                int.tryParse(_shelfLifeCtr.text.trim()) ?? 7;
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: _initialExpiryDate ??
                                  now.add(Duration(days: shelfDays)),
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null) {
                              setState(() => _initialExpiryDate = picked);
                            }
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: 'Initial Lot Expiry Date',
                              prefixIcon: const Icon(Icons.event_outlined),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Text(
                              _initialExpiryDate != null
                                  ? '${_initialExpiryDate!.day}/${_initialExpiryDate!.month}/${_initialExpiryDate!.year}'
                                  : 'Auto from shelf life',
                              style: TextStyle(
                                color: _initialExpiryDate != null
                                    ? context.appColors.textPrimary
                                    : context.appColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 24),

                // Preferred Suppliers Selection
                Text('Preferred Suppliers',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: context.appColors.textPrimary)),
                const SizedBox(height: 8),
                StreamBuilder<List<Supplier>>(
                  stream:
                      Provider.of<PurchaseOrderService>(context, listen: false)
                          .streamSuppliers(widget.branchIds, isActive: true),
                  builder: (context, snapshot) {
                    if (!snapshot.hasData) {
                      return const Text('Loading suppliers...');
                    }
                    final suppliers = snapshot.data!;
                    if (suppliers.isEmpty) {
                      return const Text(
                          'No active suppliers found. Add them in Procurement.',
                          style: TextStyle(
                              color: Colors.grey, fontStyle: FontStyle.italic));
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
                          selectedColor: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.18),
                          labelStyle: TextStyle(
                            color: isSelected
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).textTheme.bodyLarge?.color,
                            fontWeight: isSelected
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
                const SizedBox(height: 24),

                // Allergens Selection
                Text('Allergen Tags',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: context.appColors.textPrimary)),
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
                        color: isSelected
                            ? Colors.red.shade900
                            : context.appColors.textPrimary,
                        fontWeight:
                            isSelected ? FontWeight.bold : FontWeight.normal,
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 24),
                _buildAdvancedSettingsSection(),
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
                                backgroundColor:
                                    Theme.of(context).colorScheme.primary,
                                foregroundColor:
                                    Theme.of(context).colorScheme.onPrimary,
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
    ),
  ),
);
  }

  static const List<String> _purchaseUnitOptions = [
    'kg',
    'g',
    'L',
    'mL',
    'pieces',
    'dozen',
    'bunch',
    'box',
    'bag',
    'bottle',
  ];

  String? _canonicalPurchaseUnit(String? raw) {
    final clean = (raw ?? '').trim();
    if (clean.isEmpty) return null;
    if (_purchaseUnitOptions.contains(clean)) return clean;
    final normalized = IngredientService.normalizeUnit(clean);
    if (_purchaseUnitOptions.contains(normalized)) return normalized;
    return null;
  }

  /// Preserves sub-cent unit costs like `0.005` QAR/g instead of rounding to `0.01`.
  String _formatUnitCostForInput(double value) {
    if (!value.isFinite || value <= 0) return '0.00';
    final fixed = value.toStringAsFixed(6);
    final trimmed = fixed.replaceFirst(RegExp(r'0+$'), '');
    if (trimmed.endsWith('.')) return '${trimmed}00';
    final dotIdx = trimmed.indexOf('.');
    if (dotIdx >= 0 && trimmed.length - dotIdx - 1 < 2) {
      return value.toStringAsFixed(2);
    }
    return trimmed;
  }

  String _formatTrimmedNumber(double value) {
    if (!value.isFinite) return '';
    return value
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'\.?0+$'), '');
  }

  Widget _buildAdvancedSettingsSection() {
    final colors = context.appColors;
    final costValue = double.tryParse(_costCtr.text.trim()) ?? 0.0;
    final yieldValue = double.tryParse(_yieldPercentageCtr.text.trim()) ?? 100.0;
    final hasValidYield = yieldValue.isFinite && yieldValue > 0 && yieldValue <= 100;
    final effectiveCost =
        (costValue.isFinite && costValue > 0 && hasValidYield)
            ? costValue / (yieldValue / 100.0)
            : 0.0;
    final purchaseItems = SafeDropdown.uniqueItems(
      _purchaseUnitOptions.map(
        (u) => DropdownMenuItem<String>(value: u, child: Text(u)),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Advanced Specifications',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextFormField(
                controller: _yieldPercentageCtr,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                ],
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Yield Percentage (%)',
                  hintText: 'e.g. 85',
                  prefixIcon: const Icon(Icons.percent, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return null;
                  final val = double.tryParse(v.trim());
                  if (val == null || !val.isFinite || val <= 0 || val > 100) {
                    return 'Enter 0.01–100';
                  }
                  return null;
                },
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: TextFormField(
                controller: _storageLocationCtr,
                decoration: InputDecoration(
                  labelText: 'Storage Location',
                  hintText: 'e.g. Walk-in Fridge A',
                  prefixIcon: const Icon(Icons.kitchen, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          ],
        ),
        if (costValue > 0 && hasValidYield && yieldValue < 100) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border),
            ),
            child: Text(
              'Effective usable cost after ${(100 - yieldValue).toStringAsFixed(1)}% trim loss: ${CurrencyFormatter.format(effectiveCost)} / $_unit',
              style: TextStyle(
                fontSize: 12,
                color: colors.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextFormField(
                controller: _purchaseUnitSizeCtr,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                ],
                decoration: InputDecoration(
                  labelText: 'Purchase Unit Size',
                  hintText: 'e.g. 25',
                  prefixIcon: const Icon(Icons.straighten, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return null;
                  final val = double.tryParse(v.trim());
                  if (val == null || !val.isFinite || val <= 0) {
                    return 'Must be > 0';
                  }
                  return null;
                },
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: DropdownButtonFormField<String>(
                value: SafeDropdown.value(_purchaseUnitType, purchaseItems),
                decoration: InputDecoration(
                  labelText: 'Purchase Unit Type',
                  prefixIcon: const Icon(Icons.shopping_bag_outlined, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                items: purchaseItems,
                onChanged: (v) => setState(() => _purchaseUnitType = v),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
