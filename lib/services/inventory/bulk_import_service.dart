import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Models/inventory/supplier.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../ingredients/ingredient_service.dart';

import 'package:archive/archive.dart';

import 'bulk_import_image_uploader.dart';
import 'bulk_import_models.dart';

class _IngredientImportDraft {
  final String name;
  final double costPerUnit;
  final String category;
  final String unit;
  final String? sku;
  final String? barcode;
  final double? stock;
  final double? minStock;
  final double? parLevel;
  final bool? isPerishable;
  final int? shelfLifeDays;
  final DateTime? expiryDate;
  final List<String> allergenTags;
  final List<String> supplierIds;
  final bool? isActive;
  final String? imageUrl;

  const _IngredientImportDraft({
    required this.name,
    required this.costPerUnit,
    required this.category,
    required this.unit,
    this.sku,
    this.barcode,
    this.stock,
    this.minStock,
    this.parLevel,
    this.isPerishable,
    this.shelfLifeDays,
    this.expiryDate,
    this.allergenTags = const [],
    this.supplierIds = const [],
    this.isActive,
    this.imageUrl,
  });
}

class _RecipeImportDraft {
  final String name;
  final String description;
  final String difficultyLevel;
  final int prepTimeMinutes;
  final String servingSize;
  final String yield_;
  final List<String> instructions;
  final List<RecipeIngredientLine> ingredients;
  final String? linkedMenuItemName;
  final String? imageUrl;
  final bool? isActive;

  const _RecipeImportDraft({
    required this.name,
    required this.description,
    required this.difficultyLevel,
    required this.prepTimeMinutes,
    required this.servingSize,
    required this.yield_,
    required this.instructions,
    required this.ingredients,
    this.linkedMenuItemName,
    this.imageUrl,
    this.isActive,
  });
}

class _MenuItemImportDraft {
  final String name;
  final double price;
  final double? discountedPrice;
  final String categoryName;
  final String description;
  final bool? isAvailable;
  final bool? isPopular;
  final bool? isVeg;
  final int? sortOrder;
  final int? calories;
  final String? imageUrl;
  final List<String> tags;
  final String? estimatedTime;
  final String? linkedRecipeName;
  final Map<String, Map<String, dynamic>>? variants;
  final List<String> allergens;

  const _MenuItemImportDraft({
    required this.name,
    required this.price,
    this.discountedPrice,
    required this.categoryName,
    required this.description,
    this.isAvailable,
    this.isPopular,
    this.isVeg,
    this.sortOrder,
    this.calories,
    this.imageUrl,
    this.tags = const [],
    this.estimatedTime,
    this.linkedRecipeName,
    this.variants,
    this.allergens = const [],
  });
}

class _StaffImportDraft {
  final String name;
  final String email;
  final String phone;
  final String role;
  final double? salary;
  final String? qid;
  final String? passportNumber;
  final DateTime? joiningDate;
  final bool? isActive;
  final String? imageUrl;

  const _StaffImportDraft({
    required this.name,
    required this.email,
    required this.phone,
    required this.role,
    this.salary,
    this.qid,
    this.passportNumber,
    this.joiningDate,
    this.isActive,
    this.imageUrl,
  });
}

class BulkImportService {
  final FirebaseFirestore _firestore;
  final BulkImportImageUploader _imageUploader;

  BulkImportService({
    FirebaseFirestore? firestore,
    BulkImportImageUploader? imageUploader,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _imageUploader = imageUploader ?? BulkImportImageUploader();

  static const int maxFileBytes = 10 * 1024 * 1024; // 10 MB limit
  static const int maxRowsPerEntity = 2500;

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _firestore.collection(AppConstants.collectionIngredients);
  CollectionReference<Map<String, dynamic>> get _recipesCol =>
      _firestore.collection(AppConstants.collectionRecipes);
  CollectionReference<Map<String, dynamic>> get _menuItemsCol =>
      _firestore.collection(AppConstants.collectionMenuItems);
  CollectionReference<Map<String, dynamic>> get _categoriesCol =>
      _firestore.collection(AppConstants.collectionMenuCategories);
  CollectionReference<Map<String, dynamic>> get _suppliersCol =>
      _firestore.collection(AppConstants.collectionSuppliers);

  // ─── Preview Engine ────────────────────────────────────────────────────────
  Future<BulkImportSessionPreview> previewImportSession({
    required String sessionId,
    required List<String> branchIds,
    required String fileName,
    required Uint8List bytes,
    List<BulkImportPickedImage> pickedImages = const [],
    required void Function(String progress) onProgress,
  }) async {
    await ConnectionUtils.requireOnline(action: 'preview bulk import');

    if (bytes.lengthInBytes > maxFileBytes) {
      throw FormatException(
        'File size (${(bytes.lengthInBytes / (1024 * 1024)).toStringAsFixed(1)}MB) exceeds the ${maxFileBytes ~/ (1024 * 1024)}MB limit.',
      );
    }

    List<BulkImportPickedImage> finalImages = List.from(pickedImages);
    String targetFileName = fileName;
    Uint8List targetBytes = bytes;

    if (fileName.toLowerCase().endsWith('.zip')) {
      onProgress('Extracting ZIP archive...');
      final archive = ZipDecoder().decodeBytes(bytes);
      bool spreadsheetFound = false;
      for (final file in archive) {
        if (file.isFile && !file.name.contains('__MACOSX') && !file.name.startsWith('.')) {
          final ext = file.name.split('.').last.toLowerCase();
          final contentBytes = file.content is Uint8List
              ? file.content as Uint8List
              : Uint8List.fromList(file.content as List<int>);
          if (!spreadsheetFound && (ext == 'xlsx' || ext == 'csv')) {
             targetFileName = file.name.split('/').last;
             targetBytes = contentBytes;
             spreadsheetFound = true;
          } else if (ext == 'png' || ext == 'jpg' || ext == 'jpeg' || ext == 'webp' || ext == 'gif') {
             final shortName = file.name.split('/').last;
             final cleanName = BulkImportImageUploader.normalizeName(shortName);
             finalImages.add(BulkImportPickedImage(
                fileName: shortName,
                cleanName: cleanName,
                bytes: contentBytes,
             ));
          }
        }
      }
      if (!spreadsheetFound) {
        throw const FormatException('ZIP archive must contain an .xlsx or .csv spreadsheet file.');
      }
    }

    onProgress('Reading spreadsheet...');
    final sheets = _parseSpreadsheet(targetFileName, targetBytes);
    if (sheets.isEmpty) {
      throw const FormatException('The selected file contains no usable data sheets.');
    }

    onProgress('Fetching existing ingredients, recipes, categories & suppliers...');
    final existingIngredients = await _fetchExistingIngredients(branchIds);
    final existingRecipes = await _fetchExistingRecipes(branchIds);
    final existingCategories = await _fetchExistingCategories();
    final existingSuppliers = await _fetchSuppliers();
    final existingStaff = await _fetchExistingStaff(branchIds);

    final ingLookup = _IngredientLookup(existingIngredients);
    final recipeLookup = _RecipeLookup(existingRecipes);
    final categoryLookup = _CategoryLookup(existingCategories);
    final supplierLookup = _SupplierLookup(existingSuppliers);
    final staffLookup = _StaffLookup(existingStaff);

    final entityPreviews = <BulkImportEntityType, BulkImportEntityPreview>{};

    // 1. Ingredients Pass
    if (sheets.containsKey(BulkImportEntityType.ingredients)) {
      onProgress('Validating Ingredients sheet...');
      final ingRows = sheets[BulkImportEntityType.ingredients]!;
      entityPreviews[BulkImportEntityType.ingredients] = _parseIngredients(
        rows: ingRows,
        branchIds: branchIds,
        ingredientLookup: ingLookup,
        supplierLookup: supplierLookup,
        pickedImages: finalImages,
      );
    }

    // Register newly drafted ingredients into lookup for recipe cross-ref
    final draftedIngNames = <String>{};
    if (entityPreviews.containsKey(BulkImportEntityType.ingredients)) {
      for (final r in entityPreviews[BulkImportEntityType.ingredients]!.rows) {
        if (r.canCommit && r.draft is _IngredientImportDraft) {
          draftedIngNames.add(BulkImportImageUploader.normalizeName(r.displayName));
        }
      }
    }

    // 2. Recipes Pass
    if (sheets.containsKey(BulkImportEntityType.recipes)) {
      onProgress('Validating Recipes sheet...');
      final recRows = sheets[BulkImportEntityType.recipes]!;
      entityPreviews[BulkImportEntityType.recipes] = _parseRecipes(
        rows: recRows,
        recipeLookup: recipeLookup,
        ingredientLookup: ingLookup,
        draftedIngredientNames: draftedIngNames,
        pickedImages: finalImages,
      );
    }

    // Register drafted recipes into lookup for menu item cross-ref
    final draftedRecipeNames = <String>{};
    if (entityPreviews.containsKey(BulkImportEntityType.recipes)) {
      for (final r in entityPreviews[BulkImportEntityType.recipes]!.rows) {
        if (r.canCommit && r.draft is _RecipeImportDraft) {
          draftedRecipeNames.add(BulkImportImageUploader.normalizeName(r.displayName));
        }
      }
    }

    // 3. Menu Items Pass
    if (sheets.containsKey(BulkImportEntityType.menuItems)) {
      onProgress('Validating Menu Items sheet...');
      final menuRows = sheets[BulkImportEntityType.menuItems]!;
      entityPreviews[BulkImportEntityType.menuItems] = _parseMenuItems(
        rows: menuRows,
        branchIds: branchIds,
        categoryLookup: categoryLookup,
        recipeLookup: recipeLookup,
        draftedRecipeNames: draftedRecipeNames,
        pickedImages: finalImages,
      );
    }

    // 4. Staff Pass
    if (sheets.containsKey(BulkImportEntityType.staff)) {
      onProgress('Validating Staff sheet...');
      final staffRows = sheets[BulkImportEntityType.staff]!;
      entityPreviews[BulkImportEntityType.staff] = _parseStaff(
        rows: staffRows,
        staffLookup: staffLookup,
        pickedImages: finalImages,
      );
    }

    return BulkImportSessionPreview(
      sessionId: sessionId,
      branchIds: branchIds,
      fileName: fileName,
      entityPreviews: entityPreviews,
      uploadedImages: finalImages,
    );
  }

  // ─── Parsing & Validation Helpers ──────────────────────────────────────────
  Map<BulkImportEntityType, List<List<dynamic>>> _parseSpreadsheet(
    String fileName,
    Uint8List bytes,
  ) {
    final ext = fileName.split('.').last.toLowerCase();
    final result = <BulkImportEntityType, List<List<dynamic>>>{};

    if (ext == 'csv') {
      final text = utf8.decode(bytes, allowMalformed: true).replaceFirst('\u{feff}', '');
      final eol = text.contains('\r\n') ? '\r\n' : text.contains('\n') ? '\n' : '\r';
      final rows = CsvToListConverter(eol: eol, shouldParseNumbers: false).convert(text);
      if (rows.isNotEmpty) {
        // Auto-detect CSV type by header
        final headerRow = rows.first.map((e) => e.toString().toLowerCase().trim()).toList();
        if (headerRow.contains('cost_per_unit') || headerRow.contains('cost')) {
          result[BulkImportEntityType.ingredients] = rows;
        } else if (headerRow.contains('ingredient_name_1') || headerRow.contains('instructions')) {
          result[BulkImportEntityType.recipes] = rows;
        } else if (headerRow.contains('price') || headerRow.contains('category')) {
          result[BulkImportEntityType.menuItems] = rows;
        } else if (headerRow.contains('email') || headerRow.contains('role')) {
          result[BulkImportEntityType.staff] = rows;
        } else {
          result[BulkImportEntityType.ingredients] = rows;
        }
      }
      return result;
    }

    if (ext == 'xlsx' || ext == 'xls') {
      final excel = Excel.decodeBytes(bytes);
      for (final tableName in excel.tables.keys) {
        final norm = tableName.toLowerCase().trim();
        final sheet = excel.tables[tableName]!;
        final rows = sheet.rows.map((r) => r.map((cell) => cell?.value).toList()).toList();
        if (rows.length < 2) continue;

        if (norm.contains('ingredient')) {
          result[BulkImportEntityType.ingredients] = rows;
        } else if (norm.contains('recipe')) {
          result[BulkImportEntityType.recipes] = rows;
        } else if (norm.contains('menu') || norm.contains('item') || norm.contains('dish')) {
          result[BulkImportEntityType.menuItems] = rows;
        } else if (norm.contains('staff') || norm.contains('employee')) {
          result[BulkImportEntityType.staff] = rows;
        }
      }

      // If no sheet matches by name, check first non-instruction sheet by header
      if (result.isEmpty && excel.tables.isNotEmpty) {
        for (final sheetName in excel.tables.keys) {
          if (sheetName.toLowerCase().contains('instruction') ||
              sheetName.toLowerCase().contains('accepted')) {
            continue;
          }
          final sheet = excel.tables[sheetName]!;
          final rows = sheet.rows.map((r) => r.map((cell) => cell?.value).toList()).toList();
          if (rows.length >= 2) {
            final headerRow = rows.first.map((e) => _cellToString(e).toLowerCase().trim()).toList();
            if (headerRow.contains('cost_per_unit') || headerRow.contains('cost')) {
              result[BulkImportEntityType.ingredients] = rows;
            } else if (headerRow.contains('ingredient_name_1') || headerRow.contains('instructions')) {
              result[BulkImportEntityType.recipes] = rows;
            } else if (headerRow.contains('price') || headerRow.contains('category')) {
              result[BulkImportEntityType.menuItems] = rows;
            } else if (headerRow.contains('email') || headerRow.contains('role')) {
              result[BulkImportEntityType.staff] = rows;
            } else {
              result[BulkImportEntityType.ingredients] = rows;
            }
            break;
          }
        }
      }
      return result;
    }

    throw const FormatException('Unsupported file format. Please use CSV or XLSX.');
  }

  // ─── Ingredients Parser ───────────────────────────────────────────────────
  BulkImportEntityPreview _parseIngredients({
    required List<List<dynamic>> rows,
    required List<String> branchIds,
    required _IngredientLookup ingredientLookup,
    required _SupplierLookup supplierLookup,
    required List<BulkImportPickedImage> pickedImages,
  }) {
    if (rows.length < 2) {
      return const BulkImportEntityPreview(
        entityType: BulkImportEntityType.ingredients,
        totalRows: 0,
        rows: [],
      );
    }

    if (rows.length > maxRowsPerEntity + 1) {
      throw FormatException('Ingredients sheet contains ${rows.length - 1} rows, exceeding the $maxRowsPerEntity limit.');
    }

    final headers = _buildHeaderMap(rows.first);
    final results = <BulkImportRowResult>[];
    final seenNames = <String, int>{};
    final seenSkus = <String, int>{};
    final seenBarcodes = <String, int>{};

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;
      final issues = <BulkImportIssue>[];

      final name = _readString(row, _resolveHeader(headers, ['name']));
      final normName = normalizeEntityName(name);

      if (name.isEmpty) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'name',
          message: 'Ingredient name is required.',
          severity: BulkImportIssueSeverity.error,
        ));
      } else {
        if (seenNames.containsKey(normName)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'name',
            message: 'Duplicate ingredient name in spreadsheet (Row ${seenNames[normName]}).',
            severity: BulkImportIssueSeverity.error,
          ));
        } else {
          seenNames[normName] = rowNum;
        }
      }

      final cost = _readRequiredNumber(row, _resolveHeader(headers, ['cost_per_unit', 'cost']), rowNum, 'cost_per_unit', issues);
      final category = _readOptionalCategory(row, headers, rowNum, issues);
      final unit = _readOptionalUnit(row, headers, rowNum, issues);
      final sku = _readOptionalString(row, headers, ['sku']);
      if (sku != null && sku.isNotEmpty) {
        final normSku = sku.toLowerCase();
        if (seenSkus.containsKey(normSku)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'sku',
            message: 'Duplicate SKU in spreadsheet (Row ${seenSkus[normSku]}).',
            severity: BulkImportIssueSeverity.error,
          ));
        } else {
          seenSkus[normSku] = rowNum;
        }
      }

      final barcode = _readOptionalString(row, headers, ['barcode']);
      if (barcode != null && barcode.isNotEmpty) {
        final normBarcode = barcode.toLowerCase();
        if (seenBarcodes.containsKey(normBarcode)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'barcode',
            message: 'Duplicate barcode in spreadsheet (Row ${seenBarcodes[normBarcode]}).',
            severity: BulkImportIssueSeverity.error,
          ));
        } else {
          seenBarcodes[normBarcode] = rowNum;
        }
      }
      final stock = _readOptionalNonNegativeNumber(row, headers, ['stock', 'current_stock'], rowNum, 'stock', issues);
      final minStock = _readOptionalNonNegativeNumber(row, headers, ['min_stock', 'minimum_stock'], rowNum, 'min_stock', issues);
      final parLevel = _readOptionalNonNegativeNumber(row, headers, ['par_level', 'par'], rowNum, 'par_level', issues);
      final isPerishable = _readOptionalBool(row, headers, ['is_perishable', 'perishable'], rowNum, 'is_perishable', issues);
      final shelfLifeDays = _readOptionalPositiveInt(row, headers, ['shelf_life_days', 'shelf_life'], rowNum, 'shelf_life_days', issues);
      final expiryDate = _readOptionalDate(row, headers, ['expiry_date', 'expiry'], rowNum, 'expiry_date', issues);
      final allergenTags = _readAllergens(row, headers, rowNum, issues);
      final supplierIds = _readSuppliers(row, headers, rowNum, issues, supplierLookup);
      final isActive = _readOptionalBool(row, headers, ['is_active', 'active'], rowNum, 'is_active', issues);
      final imageUrlCol = _readOptionalString(row, headers, ['image_url', 'image']);

      // Check matched uploaded image file
      BulkImportPickedImage? matchedImage;
      if (name.isNotEmpty && pickedImages.isNotEmpty) {
        matchedImage = pickedImages.where((img) => img.cleanName == normName).firstOrNull;
      }

      final existing = ingredientLookup.find(name: name, sku: sku ?? '', barcode: barcode ?? '');
      final action = issues.any((i) => i.isError) ? 'blocked' : (existing != null ? 'update' : 'create');

      final draft = issues.any((i) => i.isError)
          ? null
          : _IngredientImportDraft(
              name: name,
              costPerUnit: cost ?? 0.0,
              category: category,
              unit: unit,
              sku: sku,
              barcode: barcode,
              stock: stock,
              minStock: minStock,
              parLevel: parLevel,
              isPerishable: isPerishable,
              shelfLifeDays: shelfLifeDays,
              expiryDate: expiryDate,
              allergenTags: allergenTags,
              supplierIds: supplierIds,
              isActive: isActive,
              imageUrl: matchedImage != null ? null : imageUrlCol,
            );

      results.add(BulkImportRowResult(
        rowNumber: rowNum,
        entityType: BulkImportEntityType.ingredients,
        action: action,
        displayName: name.isEmpty ? 'Row $rowNum' : name,
        existingId: existing?.id,
        issues: issues,
        pendingImageFileName: matchedImage?.fileName,
        pendingImageBytes: matchedImage?.bytes,
        draft: draft,
      ));
    }

    return BulkImportEntityPreview(
      entityType: BulkImportEntityType.ingredients,
      totalRows: results.length,
      rows: results,
    );
  }

  // ─── Recipes Parser ───────────────────────────────────────────────────────
  BulkImportEntityPreview _parseRecipes({
    required List<List<dynamic>> rows,
    required _RecipeLookup recipeLookup,
    required _IngredientLookup ingredientLookup,
    required Set<String> draftedIngredientNames,
    required List<BulkImportPickedImage> pickedImages,
  }) {
    if (rows.length < 2) {
      return const BulkImportEntityPreview(
        entityType: BulkImportEntityType.recipes,
        totalRows: 0,
        rows: [],
      );
    }

    if (rows.length > maxRowsPerEntity + 1) {
      throw FormatException('Recipes sheet contains ${rows.length - 1} rows, exceeding the $maxRowsPerEntity limit.');
    }

    final headers = _buildHeaderMap(rows.first);
    final results = <BulkImportRowResult>[];
    final seenNames = <String, int>{};

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;
      final issues = <BulkImportIssue>[];

      final name = _readString(row, _resolveHeader(headers, ['name']));
      final normName = normalizeEntityName(name);

      if (name.isEmpty) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'name',
          message: 'Recipe name is required.',
          severity: BulkImportIssueSeverity.error,
        ));
      } else {
        if (seenNames.containsKey(normName)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'name',
            message: 'Duplicate recipe name in spreadsheet (Row ${seenNames[normName]}).',
            severity: BulkImportIssueSeverity.error,
          ));
        } else {
          seenNames[normName] = rowNum;
        }
      }

      final description = _readOptionalString(row, headers, ['description']) ?? '';
      final difficulty = _readOptionalString(row, headers, ['difficulty']) ?? 'medium';
      final prepTime = _readOptionalPositiveInt(row, headers, ['prep_time_minutes', 'prep_time'], rowNum, 'prep_time_minutes', issues) ?? 15;
      final servingSize = _readOptionalString(row, headers, ['serving_size']) ?? '';
      final yield_ = _readOptionalString(row, headers, ['yield']) ?? '';
      final rawInstructions = _readOptionalString(row, headers, ['instructions']) ?? '';
      final instructions = rawInstructions.split('|').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      final linkedMenuItemName = _readOptionalString(row, headers, ['linked_menu_item', 'linked_item']);
      final imageUrlCol = _readOptionalString(row, headers, ['image_url', 'image']);
      final isActive = _readOptionalBool(row, headers, ['is_active', 'active'], rowNum, 'is_active', issues);

      // Parse ingredient triplets (ingredient_name_N, ingredient_qty_N, ingredient_unit_N)
      final recipeLines = <RecipeIngredientLine>[];
      for (var i = 1; i <= 15; i++) {
        final ingName = _readOptionalString(row, headers, ['ingredient_name_$i', 'ing_name_$i']);
        if (ingName == null || ingName.isEmpty) continue;

        final qty = _readRequiredNumber(row, _resolveHeader(headers, ['ingredient_qty_$i', 'ing_qty_$i']), rowNum, 'ingredient_qty_$i', issues) ?? 0.0;
        final unit = _readOptionalString(row, headers, ['ingredient_unit_$i', 'ing_unit_$i']) ?? 'kg';

        final cleanIngNorm = BulkImportImageUploader.normalizeName(ingName);
        final existingIng = ingredientLookup.find(name: ingName, sku: '', barcode: '');
        final ingId = existingIng?.id ?? '';

        if (existingIng == null && !draftedIngredientNames.contains(cleanIngNorm)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'ingredient_name_$i',
            message: 'Ingredient "$ingName" not found in Firestore or Ingredients sheet.',
            severity: BulkImportIssueSeverity.warning,
            suggestedFix: 'Add "$ingName" to Ingredients sheet to enable inventory tracking.',
          ));
        }

        recipeLines.add(RecipeIngredientLine(
          ingredientId: ingId,
          ingredientName: ingName,
          quantity: qty,
          unit: unit,
        ));
      }

      if (recipeLines.isEmpty) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'ingredient_name_1',
          message: 'Recipe must have at least one ingredient line (ingredient_name_1).',
          severity: BulkImportIssueSeverity.error,
        ));
      }

      BulkImportPickedImage? matchedImage;
      if (name.isNotEmpty && pickedImages.isNotEmpty) {
        matchedImage = pickedImages.where((img) => img.cleanName == normName).firstOrNull;
      }

      final existing = recipeLookup.find(name: name);
      final action = issues.any((i) => i.isError) ? 'blocked' : (existing != null ? 'update' : 'create');

      final draft = issues.any((i) => i.isError)
          ? null
          : _RecipeImportDraft(
              name: name,
              description: description,
              difficultyLevel: difficulty,
              prepTimeMinutes: prepTime,
              servingSize: servingSize,
              yield_: yield_,
              instructions: instructions,
              ingredients: recipeLines,
              linkedMenuItemName: linkedMenuItemName,
              imageUrl: matchedImage != null ? null : imageUrlCol,
              isActive: isActive,
            );

      results.add(BulkImportRowResult(
        rowNumber: rowNum,
        entityType: BulkImportEntityType.recipes,
        action: action,
        displayName: name.isEmpty ? 'Row $rowNum' : name,
        existingId: existing?.id,
        issues: issues,
        pendingImageFileName: matchedImage?.fileName,
        pendingImageBytes: matchedImage?.bytes,
        draft: draft,
      ));
    }

    return BulkImportEntityPreview(
      entityType: BulkImportEntityType.recipes,
      totalRows: results.length,
      rows: results,
    );
  }

  // ─── Menu Items Parser ────────────────────────────────────────────────────
  BulkImportEntityPreview _parseMenuItems({
    required List<List<dynamic>> rows,
    required List<String> branchIds,
    required _CategoryLookup categoryLookup,
    required _RecipeLookup recipeLookup,
    required Set<String> draftedRecipeNames,
    required List<BulkImportPickedImage> pickedImages,
  }) {
    if (rows.length < 2) {
      return const BulkImportEntityPreview(
        entityType: BulkImportEntityType.menuItems,
        totalRows: 0,
        rows: [],
      );
    }

    if (rows.length > maxRowsPerEntity + 1) {
      throw FormatException('Menu Items sheet contains ${rows.length - 1} rows, exceeding the $maxRowsPerEntity limit.');
    }

    final headers = _buildHeaderMap(rows.first);
    final results = <BulkImportRowResult>[];
    final seenNames = <String, int>{};

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;
      final issues = <BulkImportIssue>[];

      final name = _readString(row, _resolveHeader(headers, ['name']));
      final normName = normalizeEntityName(name);

      if (name.isEmpty) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'name',
          message: 'Menu item name is required.',
          severity: BulkImportIssueSeverity.error,
        ));
      } else {
        if (seenNames.containsKey(normName)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'name',
            message: 'Duplicate menu item name in spreadsheet (Row ${seenNames[normName]}).',
            severity: BulkImportIssueSeverity.error,
          ));
        } else {
          seenNames[normName] = rowNum;
        }
      }

      final price = _readRequiredNumber(row, _resolveHeader(headers, ['price']), rowNum, 'price', issues) ?? 0.0;
      final discountedPrice = _readOptionalNonNegativeNumber(row, headers, ['discounted_price', 'discount_price'], rowNum, 'discounted_price', issues);
      final categoryName = _readOptionalString(row, headers, ['category', 'category_name']) ?? 'General';
      final description = _readOptionalString(row, headers, ['description']) ?? '';
      final isAvailable = _readOptionalBool(row, headers, ['is_available', 'available'], rowNum, 'is_available', issues);
      final isPopular = _readOptionalBool(row, headers, ['is_popular', 'popular'], rowNum, 'is_popular', issues);
      final isVeg = _readOptionalBool(row, headers, ['is_veg', 'veg'], rowNum, 'is_veg', issues);
      final sortOrder = _readOptionalPositiveInt(row, headers, ['sort_order', 'sort'], rowNum, 'sort_order', issues);
      final calories = _readOptionalPositiveInt(row, headers, ['calories'], rowNum, 'calories', issues);
      final imageUrlCol = _readOptionalString(row, headers, ['image_url', 'image']);
      final rawTags = _readOptionalString(row, headers, ['tags']) ?? '';
      final tags = rawTags.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      final estimatedTime = _readOptionalString(row, headers, ['estimated_time', 'prep_time']);
      final linkedRecipeName = _readOptionalString(row, headers, ['linked_recipe', 'recipe']);
      final rawVariants = _readOptionalString(row, headers, ['variants']);
      final allergens = _readAllergens(row, headers, rowNum, issues);

      // Parse variants (Small:8.00|Large:16.00)
      Map<String, Map<String, dynamic>>? variantsMap;
      if (rawVariants != null && rawVariants.trim().isNotEmpty) {
        variantsMap = {};
        final pairs = rawVariants.split('|');
        for (var idx = 0; idx < pairs.length; idx++) {
          final parts = pairs[idx].split(':');
          if (parts.length == 2) {
            final vName = parts[0].trim();
            final vPrice = double.tryParse(parts[1].trim()) ?? price;
            if (vName.isNotEmpty) {
              variantsMap['var_$idx'] = {
                'name': vName,
                'variantprice': vPrice,
              };
            }
          }
        }
      }

      // Check category existence (auto-create note)
      final existingCat = categoryLookup.find(categoryName);
      if (existingCat == null) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'category',
          message: 'Category "$categoryName" will be auto-created in menu_categories.',
          severity: BulkImportIssueSeverity.info,
        ));
      }

      // Check recipe link
      if (linkedRecipeName != null && linkedRecipeName.isNotEmpty) {
        final normRec = BulkImportImageUploader.normalizeName(linkedRecipeName);
        final existingRec = recipeLookup.find(name: linkedRecipeName);
        if (existingRec == null && !draftedRecipeNames.contains(normRec)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'linked_recipe',
            message: 'Linked recipe "$linkedRecipeName" not found in Recipes sheet or Firestore.',
            severity: BulkImportIssueSeverity.warning,
            suggestedFix: 'Dish will be created without a recipe link until the recipe is created.',
          ));
        }
      }

      BulkImportPickedImage? matchedImage;
      if (name.isNotEmpty && pickedImages.isNotEmpty) {
        matchedImage = pickedImages.where((img) => img.cleanName == normName).firstOrNull;
      }

      final existingDocId = name; // menu item doc ID is item name in this codebase
      final action = issues.any((i) => i.isError) ? 'blocked' : 'create'; // menu items upsert seamlessly

      final draft = issues.any((i) => i.isError)
          ? null
          : _MenuItemImportDraft(
              name: name,
              price: price,
              discountedPrice: discountedPrice,
              categoryName: categoryName,
              description: description,
              isAvailable: isAvailable,
              isPopular: isPopular,
              isVeg: isVeg,
              sortOrder: sortOrder,
              calories: calories,
              imageUrl: matchedImage != null ? null : imageUrlCol,
              tags: tags,
              estimatedTime: estimatedTime,
              linkedRecipeName: linkedRecipeName,
              variants: variantsMap,
              allergens: allergens,
            );

      results.add(BulkImportRowResult(
        rowNumber: rowNum,
        entityType: BulkImportEntityType.menuItems,
        action: action,
        displayName: name.isEmpty ? 'Row $rowNum' : name,
        existingId: existingDocId,
        issues: issues,
        pendingImageFileName: matchedImage?.fileName,
        pendingImageBytes: matchedImage?.bytes,
        draft: draft,
      ));
    }

    return BulkImportEntityPreview(
      entityType: BulkImportEntityType.menuItems,
      totalRows: results.length,
      rows: results,
    );
  }

  // ─── Staff Parser ─────────────────────────────────────────────────────────
  BulkImportEntityPreview _parseStaff({
    required List<List<dynamic>> rows,
    required _StaffLookup staffLookup,
    required List<BulkImportPickedImage> pickedImages,
  }) {
    if (rows.length < 2) {
      return const BulkImportEntityPreview(
        entityType: BulkImportEntityType.staff,
        totalRows: 0,
        rows: [],
      );
    }

    if (rows.length > maxRowsPerEntity + 1) {
      throw FormatException('Staff sheet contains ${rows.length - 1} rows, exceeding the $maxRowsPerEntity limit.');
    }

    final headers = _buildHeaderMap(rows.first);
    final results = <BulkImportRowResult>[];
    final seenEmails = <String, int>{};

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;
      final issues = <BulkImportIssue>[];

      final name = _readString(row, _resolveHeader(headers, ['name']));
      final email = _readString(row, _resolveHeader(headers, ['email'])).toLowerCase();
      
      if (name.isEmpty) {
        issues.add(BulkImportIssue(rowNumber: rowNum, field: 'name', message: 'Staff name is required.', severity: BulkImportIssueSeverity.error));
      }
      
      if (email.isEmpty) {
        issues.add(BulkImportIssue(rowNumber: rowNum, field: 'email', message: 'Email is required as unique identifier.', severity: BulkImportIssueSeverity.error));
      } else if (!email.contains('@')) {
        issues.add(BulkImportIssue(rowNumber: rowNum, field: 'email', message: 'Invalid email format.', severity: BulkImportIssueSeverity.error));
      } else {
        if (seenEmails.containsKey(email)) {
          issues.add(BulkImportIssue(rowNumber: rowNum, field: 'email', message: 'Duplicate email in spreadsheet (Row ${seenEmails[email]}).', severity: BulkImportIssueSeverity.error));
        } else {
          seenEmails[email] = rowNum;
        }
      }

      final phone = _readOptionalString(row, headers, ['phone']) ?? '';
      final role = _readOptionalString(row, headers, ['role']) ?? 'staff';
      final salary = _readOptionalNonNegativeNumber(row, headers, ['salary', 'base_salary'], rowNum, 'salary', issues);
      final qid = _readOptionalString(row, headers, ['qid']);
      final passportNumber = _readOptionalString(row, headers, ['passport', 'passport_number']);
      final joiningDate = _readOptionalDate(row, headers, ['joining_date', 'date_of_joining'], rowNum, 'joiningDate', issues);
      final isActive = _readOptionalBool(row, headers, ['is_active', 'active'], rowNum, 'isActive', issues);
      final imageUrlCol = _readOptionalString(row, headers, ['image_url', 'image']);

      BulkImportPickedImage? matchedImage;
      if (name.isNotEmpty && pickedImages.isNotEmpty) {
        final normName = BulkImportImageUploader.normalizeName(name);
        matchedImage = pickedImages.where((img) => img.cleanName == normName).firstOrNull;
      }

      final existing = staffLookup.find(email);
      final action = issues.any((i) => i.isError) ? 'blocked' : (existing != null ? 'update' : 'create');

      final draft = issues.any((i) => i.isError)
          ? null
          : _StaffImportDraft(
              name: name,
              email: email,
              phone: phone,
              role: role,
              salary: salary,
              qid: qid,
              passportNumber: passportNumber,
              joiningDate: joiningDate,
              isActive: isActive,
              imageUrl: matchedImage != null ? null : imageUrlCol,
            );

      results.add(BulkImportRowResult(
        rowNumber: rowNum,
        entityType: BulkImportEntityType.staff,
        action: action,
        displayName: name.isEmpty ? email : name,
        existingId: existing?['id'],
        issues: issues,
        pendingImageFileName: matchedImage?.fileName,
        pendingImageBytes: matchedImage?.bytes,
        draft: draft,
      ));
    }

    return BulkImportEntityPreview(
      entityType: BulkImportEntityType.staff,
      totalRows: results.length,
      rows: results,
    );
  }

  // ─── Commit Engine (3-Pass Atomic Writes) ──────────────────────────────────
  Future<BulkImportCommitResult> commitImportSession({
    required BulkImportSessionPreview session,
    required void Function(String status) onProgress,
  }) async {
    await ConnectionUtils.requireOnline(action: 'commit bulk import');

    final branchIds = session.branchIds;
    final createdCategoryNames = <String, String>{}; // name -> categoryId

    var ingCreated = 0, ingUpdated = 0;
    var recCreated = 0, recUpdated = 0;
    var menuCreated = 0, menuUpdated = 0;
    var staffCreated = 0, staffUpdated = 0;
    var catsCreated = 0, imagesUploaded = 0;
    var totalSkipped = 0, totalFailed = 0;
    final warnings = <String>[];

    // ─── Image Upload Pre-Pass ───────────────────────────────────────────────
    final Map<String, String> uploadedImageUrls = {}; // entityKey -> url
    onProgress('Uploading matched image files to Firebase Storage...');

    for (final preview in session.entityPreviews.values) {
      for (final row in preview.rows) {
        if (!row.canCommit || row.pendingImageBytes == null) continue;
        onProgress('Uploading image for ${row.displayName}...');
        final folder = row.entityType == BulkImportEntityType.ingredients
            ? 'ingredients'
            : row.entityType == BulkImportEntityType.recipes
                ? 'recipes'
                : 'menu_items';

        final url = await _imageUploader.uploadImageBytes(
          bytes: row.pendingImageBytes!,
          folder: folder,
          entityName: row.displayName,
        );

        if (url != null) {
          uploadedImageUrls['${row.entityType.name}_${row.rowNumber}'] = url;
          imagesUploaded++;
        } else {
          warnings.add('Row ${row.rowNumber} (${row.displayName}): Image upload failed, proceeding without image.');
        }
      }
    }

    // ─── Pass 1: Commit Ingredients ──────────────────────────────────────────
    final createdIngredientIdsByName = <String, String>{}; // normName -> docId
    if (session.entityPreviews.containsKey(BulkImportEntityType.ingredients)) {
      onProgress('Saving ingredients to Firestore...');
      final ingPreview = session.entityPreviews[BulkImportEntityType.ingredients]!;
      final latestIngredients = await _fetchExistingIngredients(branchIds);
      final latestLookup = _IngredientLookup(latestIngredients);

      var batch = _firestore.batch();
      var pendingWrites = 0;

      for (final row in ingPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _IngredientImportDraft;
        final normName = BulkImportImageUploader.normalizeName(draft.name);
        final uploadedUrl = uploadedImageUrls['${row.entityType.name}_${row.rowNumber}'];
        final finalImageUrl = uploadedUrl ?? draft.imageUrl;

        final existing = latestLookup.find(name: draft.name, sku: draft.sku ?? '', barcode: draft.barcode ?? '');

        if (existing != null) {
          createdIngredientIdsByName[normName] = existing.id;
          final updatedData = _buildUpdatedIngredientData(existing, draft, branchIds: branchIds, imageUrl: finalImageUrl);
          batch.update(_ingredientsCol.doc(existing.id), updatedData);
          ingUpdated++;
        } else {
          final docRef = _ingredientsCol.doc();
          createdIngredientIdsByName[normName] = docRef.id;
          final newData = _buildNewIngredientData(docRef.id, draft, branchIds: branchIds, imageUrl: finalImageUrl);
          batch.set(docRef, newData);
          ingCreated++;
        }

        pendingWrites++;
        if (pendingWrites >= 400) {
          await batch.commit();
          batch = _firestore.batch();
          pendingWrites = 0;
        }
      }
      if (pendingWrites > 0) {
        await batch.commit();
      }
    }

    // ─── Pass 2: Commit Recipes ──────────────────────────────────────────────
    final createdRecipeIdsByName = <String, String>{}; // normName -> recipeId
    if (session.entityPreviews.containsKey(BulkImportEntityType.recipes)) {
      onProgress('Saving recipes to Firestore...');
      final recPreview = session.entityPreviews[BulkImportEntityType.recipes]!;
      final latestRecipes = await _fetchExistingRecipes(branchIds);
      final latestLookup = _RecipeLookup(latestRecipes);

      // Re-fetch all ingredients so we have latest IDs
      final allIngredients = await _fetchExistingIngredients(branchIds);
      final allIngLookup = _IngredientLookup(allIngredients);

      var batch = _firestore.batch();
      var pendingWrites = 0;

      for (final row in recPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _RecipeImportDraft;
        final normName = BulkImportImageUploader.normalizeName(draft.name);
        final uploadedUrl = uploadedImageUrls['${row.entityType.name}_${row.rowNumber}'];
        final finalImageUrl = uploadedUrl ?? draft.imageUrl;

        // Resolve ingredient IDs for lines
        final resolvedLines = draft.ingredients.map((line) {
          final ingNorm = BulkImportImageUploader.normalizeName(line.ingredientName);
          final ingId = createdIngredientIdsByName[ingNorm] ??
              allIngLookup.find(name: line.ingredientName, sku: '', barcode: '')?.id ??
              line.ingredientId;
          return line.copyWith(ingredientId: ingId);
        }).toList();

        final existing = latestLookup.find(name: draft.name);

        if (existing != null) {
          createdRecipeIdsByName[normName] = existing.id;
          final updatedRecipe = existing.copyWith(
            branchIds: [...{...existing.branchIds, ...branchIds}],
            name: draft.name,
            description: draft.description,
            ingredients: resolvedLines,
            totalCost: _calculateRecipeCost(resolvedLines, allIngredients),
            instructions: draft.instructions,
            prepTimeMinutes: draft.prepTimeMinutes,
            yield_: draft.yield_,
            servingSize: draft.servingSize,
            difficultyLevel: draft.difficultyLevel,
            photoUrls: finalImageUrl != null ? [finalImageUrl] : existing.photoUrls,
            linkedMenuItemId: draft.linkedMenuItemName ?? existing.linkedMenuItemId,
            linkedMenuItemName: draft.linkedMenuItemName ?? existing.linkedMenuItemName,
            isActive: draft.isActive ?? existing.isActive,
            updatedAt: TimeUtils.nowQatar(),
          );
          batch.update(_recipesCol.doc(existing.id), updatedRecipe.toFirestore());
          recUpdated++;
        } else {
          final docRef = _recipesCol.doc();
          createdRecipeIdsByName[normName] = docRef.id;
          final newRecipe = RecipeModel(
            id: docRef.id,
            branchIds: branchIds,
            name: draft.name,
            description: draft.description,
            ingredients: resolvedLines,
            ingredientIds: RecipeModel.ingredientIdsFromLines(resolvedLines),
            totalCost: _calculateRecipeCost(resolvedLines, allIngredients),
            instructions: draft.instructions,
            prepTimeMinutes: draft.prepTimeMinutes,
            yield_: draft.yield_,
            servingSize: draft.servingSize,
            difficultyLevel: draft.difficultyLevel,
            categoryTags: [],
            allergenTags: [],
            photoUrls: finalImageUrl != null ? [finalImageUrl] : [],
            linkedMenuItemId: draft.linkedMenuItemName,
            linkedMenuItemName: draft.linkedMenuItemName,
            isActive: draft.isActive ?? true,
            createdAt: TimeUtils.nowQatar(),
            updatedAt: TimeUtils.nowQatar(),
          );
          batch.set(docRef, newRecipe.toFirestore());
          recCreated++;
        }

        pendingWrites++;
        if (pendingWrites >= 400) {
          await batch.commit();
          batch = _firestore.batch();
          pendingWrites = 0;
        }
      }
      if (pendingWrites > 0) {
        await batch.commit();
      }
    }

    // ─── Pass 3: Auto-create Missing Categories + Commit Menu Items ────────────
    if (session.entityPreviews.containsKey(BulkImportEntityType.menuItems)) {
      onProgress('Saving menu items and categories to Firestore...');
      final menuPreview = session.entityPreviews[BulkImportEntityType.menuItems]!;
      final latestCategories = await _fetchExistingCategories();
      final categoryLookup = _CategoryLookup(latestCategories);
      final latestRecipes = await _fetchExistingRecipes(branchIds);
      final recipeLookup = _RecipeLookup(latestRecipes);

      var batch = _firestore.batch();
      var pendingWrites = 0;

      // First ensure categories exist
      for (final row in menuPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _MenuItemImportDraft;
        final catName = draft.categoryName.trim();
        if (catName.isEmpty) continue;

        final existingCat = categoryLookup.find(catName);
        if (existingCat == null && !createdCategoryNames.containsKey(catName.toLowerCase())) {
          final catRef = _categoriesCol.doc();
          batch.set(catRef, {
            'name': catName,
            'name_ar': '',
            'sortOrder': 0,
            'isActive': true,
            'branchIds': branchIds,
            'createdAt': FieldValue.serverTimestamp(),
          });
          createdCategoryNames[catName.toLowerCase()] = catRef.id;
          categoryLookup.register({'id': catRef.id, 'name': catName});
          catsCreated++;
          pendingWrites++;
        } else if (existingCat != null) {
          final catId = existingCat['id']?.toString() ?? '';
          if (catId.isNotEmpty) {
            batch.update(_categoriesCol.doc(catId), {
              'branchIds': FieldValue.arrayUnion(branchIds),
            });
            pendingWrites++;
          }
        }
      }

      // Save menu items
      for (final row in menuPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _MenuItemImportDraft;
        final uploadedUrl = uploadedImageUrls['${row.entityType.name}_${row.rowNumber}'];
        final finalImageUrl = uploadedUrl ?? draft.imageUrl;

        final catId = categoryLookup.find(draft.categoryName)?['id'] ??
            createdCategoryNames[draft.categoryName.toLowerCase()] ??
            '';

        // Resolve recipeId
        String? recipeId;
        if (draft.linkedRecipeName != null && draft.linkedRecipeName!.isNotEmpty) {
          final recNorm = BulkImportImageUploader.normalizeName(draft.linkedRecipeName!);
          recipeId = createdRecipeIdsByName[recNorm] ?? recipeLookup.find(name: draft.linkedRecipeName!)?.id;
        }

        final recipeCost = (recipeId != null && recipeId.isNotEmpty)
            ? latestRecipes.where((r) => r.id == recipeId).firstOrNull?.totalCost
            : null;

        final docId = draft.name;
        final docRef = _menuItemsCol.doc(docId);

        final data = <String, dynamic>{
          'name': draft.name,
          'name_ar': '',
          'description': draft.description,
          'price': draft.price,
          'discountedPrice': draft.discountedPrice,
          'categoryId': catId,
          'category': draft.categoryName,
          'branchIds': FieldValue.arrayUnion(branchIds),
          'isAvailable': draft.isAvailable ?? true,
          'isPopular': draft.isPopular ?? false,
          'isVeg': draft.isVeg ?? false,
          'sortOrder': draft.sortOrder ?? 0,
          'calories': draft.calories,
          'imageUrl': finalImageUrl ?? '',
          'tags': {
            'Spicy': draft.tags.contains('Spicy'),
            'Healthy': draft.tags.contains('Healthy'),
          },
          'EstimatedTime': draft.estimatedTime ?? '25-35',
          'recipeId': recipeId,
          if (recipeCost != null) 'dishCost': recipeCost,
          'variants': draft.variants,
          'allergens': draft.allergens,
          'lastUpdated': FieldValue.serverTimestamp(),
          'importSessionId': session.sessionId,
        };

        batch.set(docRef, data, SetOptions(merge: true));
        menuCreated++;
        pendingWrites++;

        if (pendingWrites >= 400) {
          await batch.commit();
          batch = _firestore.batch();
          pendingWrites = 0;
        }
      }

      if (pendingWrites > 0) {
        await batch.commit();
      }
    }

    // ─── Pass 4: Commit Staff ────────────────────────────────────────────────
    if (session.entityPreviews.containsKey(BulkImportEntityType.staff)) {
      onProgress('Saving staff members to Firestore...');
      final staffPreview = session.entityPreviews[BulkImportEntityType.staff]!;
      final latestStaff = await _fetchExistingStaff(branchIds);
      final staffLookup = _StaffLookup(latestStaff);

      var batch = _firestore.batch();
      var pendingWrites = 0;

      for (final row in staffPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _StaffImportDraft;
        final uploadedUrl = uploadedImageUrls['${row.entityType.name}_${row.rowNumber}'];
        final finalImageUrl = uploadedUrl ?? draft.imageUrl;

        final existing = staffLookup.find(draft.email);
        final staffType = draft.role.toLowerCase() == 'driver' ? 'driver' : 'staff';
        
        // Use existing document ID if found, otherwise fallback to sanitized email
        final staffId = existing != null && existing['id'] != null
            ? existing['id'].toString()
            : draft.email.replaceAll(RegExp(r'[.#$\[\]]'), '_');
        final docRef = _firestore.collection('staff').doc(staffId);

        if (existing != null) {
          final previousSalary = (existing['salary'] as num?)?.toDouble() ?? 0.0;
          final newSalary = draft.salary ?? previousSalary;
          
          final updateData = {
            'name': draft.name,
            'phone': draft.phone.isNotEmpty ? draft.phone : existing['phone'],
            'role': draft.role,
            if (draft.salary != null) 'salary': draft.salary,
            if (draft.qid != null) 'qid': draft.qid,
            if (draft.passportNumber != null) 'passportNumber': draft.passportNumber,
            if (draft.joiningDate != null) 'joiningDate': draft.joiningDate,
            'isActive': draft.isActive ?? existing['isActive'] ?? true,
            'branchIds': FieldValue.arrayUnion(branchIds),
            'staffType': staffType,
            'lastUpdated': FieldValue.serverTimestamp(),
            'lastUpdatedBy': 'bulk_import_service',
          };
          if (finalImageUrl != null) {
            updateData['profileImageUrl'] = finalImageUrl;
          }

          batch.update(docRef, updateData);
          pendingWrites++;
          
          if (draft.salary != null && (newSalary - previousSalary).abs() >= 0.01) {
             final compensationRef = _firestore.collection('staff_compensation_history').doc();
             batch.set(compensationRef, {
               'staffId': staffId,
               'staffEmail': draft.email,
               'staffName': draft.name,
               'salary': newSalary,
               'previousSalary': previousSalary,
               'branchIds': branchIds,
               'changedBy': 'bulk_import_service',
               'reason': 'salary_updated',
               'timestamp': FieldValue.serverTimestamp(),
             });
             pendingWrites++;
          }
          staffUpdated++;
        } else {
          final salary = draft.salary ?? 0.0;
          final newData = <String, dynamic>{
            'name': draft.name,
            'email': draft.email,
            'phone': draft.phone,
            'role': draft.role,
            'qid': draft.qid ?? '',
            'passportNumber': draft.passportNumber ?? '',
            if (draft.salary != null) 'salary': salary,
            'roleFields': {},
            'isActive': draft.isActive ?? true,
            'branchIds': branchIds,
            'permissions': {},
            'createdAt': FieldValue.serverTimestamp(),
            'joiningDate': draft.joiningDate ?? FieldValue.serverTimestamp(),
            'createdBy': 'bulk_import_service',
            'lastUpdated': FieldValue.serverTimestamp(),
            'staffType': staffType,
          };
          if (finalImageUrl != null) {
            newData['profileImageUrl'] = finalImageUrl;
          }
          if (staffType == 'driver') {
            newData.addAll({
              'assignedOrderId': '',
              'currentLocation': const GeoPoint(0, 0),
              'fcmToken': '',
              'isAvailable': true,
              'rating': 0.0,
              'ratingCount': 0,
              'status': 'online',
              'totalDeliveries': 0,
              'totalRatings': 0,
              'vehicle': {
                'type': 'car',
                'number': '',
              },
            });
          }

          batch.set(docRef, newData);
          pendingWrites++;
          
          if (draft.salary != null) {
             final compensationRef = _firestore.collection('staff_compensation_history').doc();
             batch.set(compensationRef, {
               'staffId': staffId,
               'staffEmail': draft.email,
               'staffName': draft.name,
               'salary': salary,
               'branchIds': branchIds,
               'changedBy': 'bulk_import_service',
               'reason': 'staff_created',
               'timestamp': FieldValue.serverTimestamp(),
             });
             pendingWrites++;
          }
          staffCreated++;
        }

        if (pendingWrites >= 400) {
          await batch.commit();
          batch = _firestore.batch();
          pendingWrites = 0;
        }
      }

      if (pendingWrites > 0) {
        await batch.commit();
      }
    }

    return BulkImportCommitResult(
      sessionId: session.sessionId,
      staffCreated: staffCreated,
      staffUpdated: staffUpdated,
      ingredientsCreated: ingCreated,
      ingredientsUpdated: ingUpdated,
      recipesCreated: recCreated,
      recipesUpdated: recUpdated,
      menuItemsCreated: menuCreated,
      menuItemsUpdated: menuUpdated,
      categoriesCreated: catsCreated,
      imagesUploaded: imagesUploaded,
      totalSkipped: totalSkipped,
      totalFailed: totalFailed,
      warnings: warnings,
    );
  }

  // ─── Data Helpers ────────────────────────────────────────────────────────
  Future<List<IngredientModel>> _fetchExistingIngredients(List<String> branchIds) async {
    final snap = await _ingredientsCol.limit(5000).get();
    return snap.docs.map(IngredientModel.fromFirestore).toList();
  }

  Future<List<Map<String, dynamic>>> _fetchExistingStaff(List<String> branchIds) async {
    final snap = await _firestore.collection('staff').limit(5000).get();
    return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
  }

  Future<List<RecipeModel>> _fetchExistingRecipes(List<String> branchIds) async {
    final snap = await _recipesCol.where('isActive', isEqualTo: true).get();
    return snap.docs.map(RecipeModel.fromFirestore).toList();
  }

  Future<List<Map<String, dynamic>>> _fetchExistingCategories() async {
    final snap = await _categoriesCol.get();
    return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
  }

  Future<List<Supplier>> _fetchSuppliers() async {
    final snap = await _suppliersCol.limit(5000).get();
    return snap.docs.map((doc) => Supplier.fromMap(doc.id, doc.data())).toList();
  }

  double _calculateRecipeCost(List<RecipeIngredientLine> lines, List<IngredientModel> ingredients) {
    double total = 0.0;
    for (final line in lines) {
      if (line.ingredientId.trim().isEmpty || line.quantity <= 0) continue;
      final ing = ingredients.where((i) => i.id == line.ingredientId).firstOrNull;
      if (ing != null) {
        double qty = line.quantity;
        final lineUnit = line.unit.trim();
        final ingUnit = ing.unit.trim();
        if (lineUnit.isNotEmpty && ingUnit.isNotEmpty && lineUnit != ingUnit) {
          final converted = IngredientService.convertUnit(qty, lineUnit, ingUnit);
          if (converted == null) continue;
          qty = converted;
        }
        if (qty.isFinite && qty > 0) {
          total += ing.costPerUnit * qty;
        }
      }
    }
    return double.parse(total.toStringAsFixed(4));
  }

  Map<String, dynamic> _buildNewIngredientData(
    String id,
    _IngredientImportDraft draft, {
    required List<String> branchIds,
    String? imageUrl,
  }) {
    final stocks = <String, double>{};
    final mins = <String, double>{};
    final pars = <String, double>{};

    for (final bId in branchIds) {
      if (draft.stock != null) stocks[bId] = draft.stock!;
      if (draft.minStock != null) mins[bId] = draft.minStock!;
      if (draft.parLevel != null) pars[bId] = draft.parLevel!;
    }

    final model = IngredientModel(
      id: id,
      branchIds: branchIds,
      name: draft.name,
      category: draft.category,
      unit: draft.unit,
      costPerUnit: draft.costPerUnit,
      branchStocks: stocks,
      branchMinThresholds: mins,
      branchParLevels: pars,
      supplierIds: draft.supplierIds,
      allergenTags: draft.allergenTags,
      isPerishable: draft.isPerishable ?? false,
      shelfLifeDays: draft.shelfLifeDays,
      expiryDate: draft.expiryDate,
      imageUrl: imageUrl ?? draft.imageUrl,
      barcode: draft.barcode,
      sku: draft.sku,
      isActive: draft.isActive ?? true,
      createdAt: TimeUtils.nowQatar(),
      updatedAt: TimeUtils.nowQatar(),
    );

    return model.toFirestore();
  }

  Map<String, dynamic> _buildUpdatedIngredientData(
    IngredientModel existing,
    _IngredientImportDraft draft, {
    required List<String> branchIds,
    String? imageUrl,
  }) {
    final stocks = Map<String, double>.from(existing.branchStocks);
    final mins = Map<String, double>.from(existing.branchMinThresholds);
    final pars = Map<String, double>.from(existing.branchParLevels);

    for (final bId in branchIds) {
      if (draft.stock != null) stocks[bId] = draft.stock!;
      if (draft.minStock != null) mins[bId] = draft.minStock!;
      if (draft.parLevel != null) pars[bId] = draft.parLevel!;
    }

    final updated = existing.copyWith(
      branchIds: [...{...existing.branchIds, ...branchIds}],
      name: draft.name,
      category: draft.category.isNotEmpty ? draft.category : existing.category,
      unit: draft.unit.isNotEmpty ? draft.unit : existing.unit,
      costPerUnit: draft.costPerUnit > 0 ? draft.costPerUnit : existing.costPerUnit,
      branchStocks: stocks,
      branchMinThresholds: mins,
      branchParLevels: pars,
      supplierIds: draft.supplierIds.isNotEmpty ? draft.supplierIds : existing.supplierIds,
      allergenTags: draft.allergenTags.isNotEmpty ? draft.allergenTags : existing.allergenTags,
      isPerishable: draft.isPerishable ?? existing.isPerishable,
      shelfLifeDays: draft.shelfLifeDays ?? existing.shelfLifeDays,
      expiryDate: draft.expiryDate ?? existing.expiryDate,
      imageUrl: imageUrl ?? draft.imageUrl ?? existing.imageUrl,
      barcode: draft.barcode ?? existing.barcode,
      sku: draft.sku ?? existing.sku,
      isActive: draft.isActive ?? existing.isActive,
      updatedAt: TimeUtils.nowQatar(),
    );

    return updated.toFirestore();
  }

  // ─── Generic Parsing Utilities ────────────────────────────────────────────
  static String _cellToString(dynamic value) {
    if (value == null) return '';
    if (value is TextCellValue) return value.value.text ?? '';
    if (value is IntCellValue) return value.value.toString();
    if (value is DoubleCellValue) return value.value.toString();
    if (value is BoolCellValue) return value.value.toString();
    if (value is DateCellValue) {
      return value.asDateTimeLocal().toIso8601String().split('T').first;
    }
    if (value is DateTimeCellValue) {
      return value.asDateTimeLocal().toIso8601String();
    }
    return value.toString();
  }

  static String normalizeEntityName(String name) {
    return name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  Map<String, int> _buildHeaderMap(List<dynamic> headerRow) {
    final map = <String, int>{};
    for (var i = 0; i < headerRow.length; i++) {
      final val = _cellToString(headerRow[i]).trim().toLowerCase();
      if (val.isNotEmpty) map[val] = i;
    }
    return map;
  }

  int? _resolveHeader(Map<String, int> headers, List<String> candidates) {
    for (final c in candidates) {
      final norm = c.toLowerCase().trim();
      if (headers.containsKey(norm)) return headers[norm];
    }
    return null;
  }

  bool _isRowEmpty(List<dynamic> row) {
    return row.every((c) => _cellToString(c).trim().isEmpty);
  }

  String _readString(List<dynamic> row, int? index) {
    if (index == null || index < 0 || index >= row.length) return '';
    return _cellToString(row[index]).trim();
  }

  String? _readOptionalString(List<dynamic> row, Map<String, int> headers, List<String> candidates) {
    final idx = _resolveHeader(headers, candidates);
    final val = _readString(row, idx);
    return val.isEmpty ? null : val;
  }

  double? _readRequiredNumber(List<dynamic> row, int? index, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readString(row, index);
    if (valStr.isEmpty) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field is required.', severity: BulkImportIssueSeverity.error));
      return null;
    }
    final cleaned = valStr.replaceAll(',', '').replaceAll(RegExp(r'[^0-9.\-]'), '');
    final numVal = double.tryParse(cleaned);
    if (numVal == null || !numVal.isFinite || numVal < 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a positive number.', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return numVal;
  }

  double? _readOptionalNonNegativeNumber(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null) return null;
    final cleaned = valStr.replaceAll(',', '').replaceAll(RegExp(r'[^0-9.\-]'), '');
    final numVal = double.tryParse(cleaned);
    if (numVal == null || !numVal.isFinite || numVal < 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a non-negative number.', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return numVal;
  }

  int? _readOptionalPositiveInt(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null) return null;
    final cleaned = valStr.replaceAll(',', '').replaceAll(RegExp(r'[^0-9.\-]'), '');
    final intVal = int.tryParse(cleaned);
    if (intVal == null || intVal <= 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a positive integer.', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return intVal;
  }

  bool? _readOptionalBool(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates)?.toLowerCase();
    if (valStr == null) return null;
    if (const ['true', 'yes', '1', 'active'].contains(valStr)) return true;
    if (const ['false', 'no', '0', 'inactive'].contains(valStr)) return false;
    issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: 'Invalid boolean format for $field. Use yes/no or true/false.', severity: BulkImportIssueSeverity.warning));
    return null;
  }

  String _readOptionalCategory(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final cat = _readOptionalString(row, headers, ['category']) ?? 'other';
    final norm = cat.trim().toLowerCase();
    if (!IngredientModel.categories.contains(norm)) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: 'category', message: 'Unknown category "$cat". Defaulting to "other".', severity: BulkImportIssueSeverity.warning));
      return 'other';
    }
    return norm;
  }

  String _readOptionalUnit(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final u = _readOptionalString(row, headers, ['unit']) ?? 'pieces';
    final norm = u.trim().toLowerCase();
    if (!IngredientModel.units.contains(norm)) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: 'unit', message: 'Unknown unit "$u". Defaulting to "pieces".', severity: BulkImportIssueSeverity.warning));
      return 'pieces';
    }
    return norm;
  }

  DateTime? _readOptionalDate(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null) return null;
    final dt = DateTime.tryParse(valStr);
    if (dt != null) return dt;
    issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: 'Invalid date format for $field. Use YYYY-MM-DD.', severity: BulkImportIssueSeverity.warning));
    return null;
  }

  List<String> _readAllergens(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, ['allergens', 'allergen_tags']);
    if (valStr == null) return [];
    return valStr.split(',').map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
  }

  List<String> _readSuppliers(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues, _SupplierLookup supplierLookup) {
    final valStr = _readOptionalString(row, headers, ['supplier', 'suppliers']);
    if (valStr == null) return [];
    final names = valStr.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
    final ids = <String>[];
    for (final n in names) {
      final s = supplierLookup.find(n);
      if (s != null) ids.add(s.id);
    }
    return ids;
  }
}

class _IngredientLookup {
  final List<IngredientModel> _ingredients;
  _IngredientLookup(this._ingredients);

  IngredientModel? find({required String name, required String sku, required String barcode}) {
    final normName = BulkImportImageUploader.normalizeName(name);
    final normSku = sku.trim().toLowerCase();
    final normBc = barcode.trim().toLowerCase();

    for (final ing in _ingredients) {
      if (normName.isNotEmpty && BulkImportImageUploader.normalizeName(ing.name) == normName) return ing;
      if (normSku.isNotEmpty && ing.sku?.toLowerCase() == normSku) return ing;
      if (normBc.isNotEmpty && ing.barcode?.toLowerCase() == normBc) return ing;
    }
    return null;
  }
}

class _RecipeLookup {
  final List<RecipeModel> _recipes;
  _RecipeLookup(this._recipes);

  RecipeModel? find({required String name}) {
    final normName = BulkImportImageUploader.normalizeName(name);
    for (final rec in _recipes) {
      if (BulkImportImageUploader.normalizeName(rec.name) == normName) return rec;
    }
    return null;
  }
}

class _CategoryLookup {
  final List<Map<String, dynamic>> _categories;
  _CategoryLookup(this._categories);

  Map<String, dynamic>? find(String name) {
    final norm = name.trim().toLowerCase();
    for (final cat in _categories) {
      if ((cat['name']?.toString().trim().toLowerCase() ?? '') == norm) return cat;
    }
    return null;
  }

  void register(Map<String, dynamic> category) {
    _categories.add(category);
  }
}

class _StaffLookup {
  final List<Map<String, dynamic>> _staff;
  _StaffLookup(this._staff);

  Map<String, dynamic>? find(String email) {
    final norm = email.trim().toLowerCase();
    if (norm.isEmpty) return null;
    for (final s in _staff) {
      if ((s['email']?.toString().trim().toLowerCase() ?? '') == norm) return s;
    }
    return null;
  }
}

class _SupplierLookup {
  final List<Supplier> _suppliers;
  _SupplierLookup(this._suppliers);

  Supplier? find(String name) {
    final norm = name.trim().toLowerCase();
    for (final s in _suppliers) {
      if (s.companyName.trim().toLowerCase() == norm) return s;
    }
    return null;
  }
}
