import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Models/inventory/supplier.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../ingredients/recipe_service.dart';
import '../../utils/perishable_batch_utils.dart';

import 'package:archive/archive.dart';

import 'bulk_import_image_uploader.dart';
import 'bulk_import_models.dart';
import '../../utils/excel_sanitizer.dart';

/// Normalizes spreadsheet role labels and generates the exact default
/// permission presets used by Staff Management so bulk-imported staff work
/// immediately without manual permission setup.
class StaffImportPermissions {
  const StaffImportPermissions._();

  static const List<String> allPermissionKeys = [
    Permissions.canViewDashboard,
    Permissions.canManagePOS,
    Permissions.canViewKitchenDisplay,
    Permissions.canManageOrders,
    Permissions.canManageRiders,
    Permissions.canManageManualAssignment,
    Permissions.canManageInventory,
    Permissions.canManageIngredients,
    Permissions.canManagePurchases,
    Permissions.canMakePurchaseOrder,
    Permissions.canManageWaste,
    Permissions.canManageExpenses,
    Permissions.canManageWallet,
    Permissions.canManageStaff,
    Permissions.canManageAttendance,
    Permissions.canManagePayroll,
    Permissions.canManageSettings,
    Permissions.canManageCoupons,
    Permissions.canManagePromotions,
    Permissions.canManageCustomerOutreach,
    Permissions.canManageCentralKitchen,
    Permissions.canManageAnalytics,
  ];

  static String normalizeRole(String rawRole) {
    var role = rawRole
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-/]+'), '_');
    if (role.isEmpty) return 'staff';
    if (role == 'superadmin') return 'super_admin';
    if (role == 'branchadmin' || role == 'branch_manager') {
      return 'branch_admin';
    }
    if (role == 'store_manager') return 'manager';
    if (role == 'store_supervisor' || role == 'trainee_supervisor') {
      return 'supervisor';
    }
    if (role == 'teamleader') return 'team_leader';
    if (role == 'pos_user' ||
        role == 'pos_operator' ||
        role == 'pos_cashier' ||
        role == 'waiter_cashier') {
      return 'cashier';
    }
    if (role == 'kitchenhelper') return 'kitchen_helper';
    if (role == 'kitchen' ||
        role == 'kitchen_staff' ||
        role == 'kitchenstaff') {
      return 'chef';
    }
    return role;
  }

  static Map<String, bool> defaultPermissionsForRole(String rawRole) {
    final role = normalizeRole(rawRole);
    final perms = <String, bool>{
      for (final key in allPermissionKeys) key: false,
    };
    if (role == 'super_admin') {
      for (final key in allPermissionKeys) {
        perms[key] = true;
      }
    } else if (role == 'branch_admin') {
      for (final key in allPermissionKeys) {
        perms[key] = key != Permissions.canManageSettings &&
            key != Permissions.canManagePayroll;
      }
    } else if (role == 'manager') {
      perms[Permissions.canViewDashboard] = true;
      perms[Permissions.canManagePOS] = true;
      perms[Permissions.canViewKitchenDisplay] = true;
      perms[Permissions.canManageOrders] = true;
      perms[Permissions.canManageInventory] = true;
      perms[Permissions.canManagePurchases] = true;
      perms[Permissions.canManageRiders] = true;
      perms[Permissions.canManageAttendance] = true;
    } else if (role == 'supervisor' || role == 'team_leader') {
      perms[Permissions.canViewDashboard] = true;
      perms[Permissions.canManagePOS] = true;
      perms[Permissions.canViewKitchenDisplay] = true;
      perms[Permissions.canManageOrders] = true;
      perms[Permissions.canManageAttendance] = true;
    } else if (role == 'cashier') {
      perms[Permissions.canManagePOS] = true;
    } else if (role == 'chef' ||
        role == 'cook' ||
        role == 'kitchen_helper') {
      perms[Permissions.canViewKitchenDisplay] = true;
    }
    return perms;
  }

  static bool hasAnyGrantedPermission(dynamic rawPermissions) {
    if (rawPermissions is! Map) return false;
    return rawPermissions.values.any((v) => v == true);
  }
}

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
  final int? shelfLifeHours;
  final DateTime? expiryDate;
  final List<String> allergenTags;
  final List<String> supplierIds;
  final bool? isActive;
  final String? imageUrl;
  final double yieldPercent;
  final String? purchaseUnit;
  final double? purchaseUnitSize;
  final int? reorderLeadTimeDays;
  final String? storageTemp;
  final String? storageZone;
  final String? brand;
  final List<String> certifications;
  final String? vendorBatchNumber;
  final String? notes;
  final bool isGlobal;
  final String? nameAr;

  const _IngredientImportDraft({
    required this.name,
    required this.costPerUnit,
    required this.category,
    required this.unit,
    this.nameAr,
    this.sku,
    this.barcode,
    this.stock,
    this.minStock,
    this.parLevel,
    this.isPerishable,
    this.shelfLifeDays,
    this.shelfLifeHours,
    this.expiryDate,
    this.allergenTags = const [],
    this.supplierIds = const [],
    this.isActive,
    this.imageUrl,
    this.yieldPercent = 100.0,
    this.purchaseUnit,
    this.purchaseUnitSize,
    this.reorderLeadTimeDays,
    this.storageTemp,
    this.storageZone,
    this.brand,
    this.certifications = const [],
    this.vendorBatchNumber,
    this.notes,
    this.isGlobal = false,
  });
}

class _RecipeImportDraft {
  final String name;
  final String? nameAr;
  final String description;
  final String? descriptionAr;
  final String difficultyLevel;
  final int prepTimeMinutes;
  final String servingSize;
  final String yield_;
  final List<String> instructions;
  final String? instructionsAr;
  final List<RecipeIngredientLine> ingredients;
  final List<String> allergenTags;
  final List<String> categoryTags;
  final bool? isGlobal;
  final List<String> branchIds;
  final String? linkedMenuItemName;
  final String? imageUrl;
  final bool? isActive;

  const _RecipeImportDraft({
    required this.name,
    this.nameAr,
    required this.description,
    this.descriptionAr,
    required this.difficultyLevel,
    required this.prepTimeMinutes,
    required this.servingSize,
    required this.yield_,
    required this.instructions,
    this.instructionsAr,
    required this.ingredients,
    this.allergenTags = const [],
    this.categoryTags = const [],
    this.isGlobal,
    this.branchIds = const [],
    this.linkedMenuItemName,
    this.imageUrl,
    this.isActive,
  });
}

class _MenuItemImportDraft {
  final String name;
  final String? nameAr;
  final double price;
  final double? discountedPrice;
  final String categoryName;
  final String? categoryAr;
  final String description;
  final String? descriptionAr;
  final bool? isAvailable;
  final bool? isPopular;
  final bool? isVeg;
  final bool? isGlobal;
  final int? sortOrder;
  final int? calories;
  final String? barcode;
  final String? imageUrl;
  final List<String> tags;
  final String? estimatedTime;
  final String? linkedRecipeName;
  final Map<String, Map<String, dynamic>>? variants;
  final List<String> allergens;

  const _MenuItemImportDraft({
    required this.name,
    this.nameAr,
    required this.price,
    this.discountedPrice,
    required this.categoryName,
    this.categoryAr,
    required this.description,
    this.descriptionAr,
    this.isAvailable,
    this.isPopular,
    this.isVeg,
    this.isGlobal,
    this.sortOrder,
    this.calories,
    this.barcode,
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
  final String? nameAr;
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
    this.nameAr,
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

  static int? safeInt(dynamic val) {
    if (val == null) return null;
    if (val is int) return val;
    if (val is num) return val.toInt();
    if (val is String) {
      final s = val.trim();
      if (s.isEmpty) return null;
      final part = s.split(RegExp(r'[-–\s]')).first.trim();
      return int.tryParse(part) ?? int.tryParse(s);
    }
    return null;
  }

  static double? safeDouble(dynamic val) {
    if (val == null) return null;
    if (val is double) return val;
    if (val is num) return val.toDouble();
    if (val is String) {
      final s = val.trim().replaceAll(',', '');
      if (s.isEmpty) return null;
      final part = s.split(RegExp(r'[-–\s]')).first.trim();
      return double.tryParse(part) ?? double.tryParse(s);
    }
    return null;
  }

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
  CollectionReference<Map<String, dynamic>> get _stockMovementsCol =>
      _firestore.collection(AppConstants.collectionStockMovements);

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
    final existingMenuItems = await _fetchExistingMenuItems(branchIds);

    final ingLookup = _IngredientLookup(existingIngredients);
    final recipeLookup = _RecipeLookup(existingRecipes);
    final categoryLookup = _CategoryLookup(existingCategories);
    final supplierLookup = _SupplierLookup(existingSuppliers);
    final staffLookup = _StaffLookup(existingStaff);
    final menuItemLookup = _MenuItemLookup(existingMenuItems);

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
        menuItemLookup: menuItemLookup,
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

    if (ext == 'xlsx' || ext == 'xls' || ext == 'xl' || ext == 'xlsm') {
      final excel = ExcelSanitizer.decode(bytes);
      for (final tableName in excel.tables.keys) {
        final norm = tableName.toLowerCase().trim();
        final sheet = excel.tables[tableName];
        if (sheet == null) continue;
        final rows = sheet.rows.map((r) => r.map((cell) => cell?.value).toList()).toList();
        if (rows.length < 2) continue;

        if (norm.contains('ingredient') || norm.contains('مكون') || norm.contains('مواد')) {
          result[BulkImportEntityType.ingredients] = rows;
        } else if (norm.contains('recipe') || norm.contains('وصف')) {
          result[BulkImportEntityType.recipes] = rows;
        } else if (norm.contains('menu') || norm.contains('item') || norm.contains('dish') || norm.contains('food') || norm.contains('product') || norm.contains('طعام') || norm.contains('وجب') || norm.contains('طبق') || norm.contains('صنف') || norm.contains('اصناف') || norm.contains('أصناف') || norm.contains('قائمة')) {
          result[BulkImportEntityType.menuItems] = rows;
        } else if (norm.contains('staff') || norm.contains('employee') || norm.contains('موظف')) {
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
          final sheet = excel.tables[sheetName];
          if (sheet == null) continue;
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
      final nameAr = _readOptionalString(row, headers, ['name_ar', 'name_arabic', 'arabic_name', 'arabic']);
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

      final cost = _readRequiredNumber(
          row,
          _resolveHeader(headers, ['cost_per_unit', 'cost', 'unit_cost', 'cost_per_kg', 'price_per_unit', 'rate']),
          rowNum,
          'cost_per_unit',
          issues);
      final category = _readOptionalCategory(row, headers, rowNum, issues);
      final unit = _readOptionalUnit(row, headers, rowNum, issues);
      final rawSku = _readOptionalString(row, headers, ['sku', 'item_code', 'code']);
      final cleanSku = rawSku?.trim() ?? '';
      final isPlaceholderSku = cleanSku.isEmpty ||
          cleanSku == '-' ||
          cleanSku.toLowerCase() == 'n/a' ||
          cleanSku.toLowerCase() == 'none' ||
          cleanSku.toLowerCase() == 'null';
      final sku = isPlaceholderSku ? null : cleanSku;
      if (sku != null && sku.isNotEmpty) {
        final normSku = sku.toLowerCase();
        if (seenSkus.containsKey(normSku)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'sku',
            message: 'Duplicate SKU in spreadsheet (Row ${seenSkus[normSku]}).',
            severity: BulkImportIssueSeverity.warning,
          ));
        } else {
          seenSkus[normSku] = rowNum;
        }
      }

      final rawBarcode = _readOptionalString(row, headers, ['barcode', 'upc', 'ean']);
      final cleanBarcode = rawBarcode?.trim() ?? '';
      final isPlaceholderBarcode = cleanBarcode.isEmpty ||
          cleanBarcode == '-' ||
          cleanBarcode == '0' ||
          cleanBarcode.toLowerCase() == 'n/a' ||
          cleanBarcode.toLowerCase() == 'none' ||
          cleanBarcode.toLowerCase() == 'null';
      final barcode = isPlaceholderBarcode ? null : cleanBarcode;

      if (barcode != null && barcode.isNotEmpty) {
        final normBarcode = barcode.toLowerCase();
        if (seenBarcodes.containsKey(normBarcode)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'barcode',
            message: 'Shared barcode in spreadsheet (Row ${seenBarcodes[normBarcode]}). Shared barcode will be imported; you can update barcodes in POS/Inventory anytime.',
            severity: BulkImportIssueSeverity.info,
          ));
        } else {

          seenBarcodes[normBarcode] = rowNum;
        }
      }

      final stock = _readOptionalNonNegativeNumber(
          row,
          headers,
          ['stock', 'current_stock', 'qty', 'quantity', 'on_hand', 'opening_stock', 'initial_stock'],
          rowNum,
          'stock',
          issues);
      final minStock = _readOptionalNonNegativeNumber(
          row,
          headers,
          ['min_stock', 'minimum_stock', 'min_threshold', 'reorder_point', 'reorder_level'],
          rowNum,
          'min_stock',
          issues);
      final parLevel = _readOptionalNonNegativeNumber(
          row,
          headers,
          ['par_level', 'par', 'par_stock', 'target_stock'],
          rowNum,
          'par_level',
          issues);
      final isPerishable = _readOptionalBool(
          row,
          headers,
          ['is_perishable', 'perishable', 'has_expiry'],
          rowNum,
          'is_perishable',
          issues);
      final shelfLifeDays = _readOptionalPositiveInt(
          row,
          headers,
          ['shelf_life_days', 'shelf_life', 'shelf_days', 'expiry_days'],
          rowNum,
          'shelf_life_days',
          issues);
      final shelfLifeHours = _readOptionalPositiveInt(
          row,
          headers,
          ['shelf_life_hours', 'shelf_hours'],
          rowNum,
          'shelf_life_hours',
          issues);
      final expiryDate = _readOptionalDate(
          row,
          headers,
          ['expiry_date', 'expiry', 'expiration_date', 'exp_date', 'best_before'],
          rowNum,
          'expiry_date',
          issues);
      final yieldPercent = _readOptionalYieldPercent(row, headers, rowNum, issues);
      final storageTemp = _readOptionalStorageTemp(row, headers, rowNum, issues);
      final storageZone = _readOptionalString(
          row,
          headers,
          ['storage_zone', 'zone', 'location', 'storage_location', 'bin']);
      final purchaseUnit = _readOptionalString(
          row,
          headers,
          ['purchase_unit', 'buying_unit', 'order_unit', 'pack_unit']);
      final purchaseUnitSize = _readOptionalNonNegativeNumber(
          row,
          headers,
          ['purchase_unit_size', 'pack_size', 'unit_size', 'case_size', 'qty_per_pack'],
          rowNum,
          'purchase_unit_size',
          issues);
      final reorderLeadTimeDays = _readOptionalPositiveInt(
          row,
          headers,
          ['reorder_lead_time_days', 'lead_time', 'lead_time_days', 'supplier_lead_time'],
          rowNum,
          'reorder_lead_time_days',
          issues);
      final brand = _readOptionalString(row, headers, ['brand', 'make', 'manufacturer', 'brand_name']);
      final certifications = _readCommaSeparatedStrings(
          row,
          headers,
          ['certifications', 'certs', 'certification', 'standards']);
      final vendorBatchNumber = _readOptionalString(
          row,
          headers,
          ['lot_number', 'vendor_batch_number', 'batch_number', 'lot', 'batch_no', 'batch']);
      final notes = _readOptionalString(
          row,
          headers,
          ['notes', 'note', 'remarks', 'comment', 'comments', 'description']);
      final isGlobal = _readOptionalBool(
          row,
          headers,
          ['is_global', 'global', 'all_branches'],
          rowNum,
          'is_global',
          issues) ?? false;
      final allergenTags = _readAllergens(row, headers, rowNum, issues);
      final supplierIds = _readSuppliers(row, headers, rowNum, issues, supplierLookup);
      final isActive = _readOptionalBool(
          row,
          headers,
          ['is_active', 'active', 'status'],
          rowNum,
          'is_active',
          issues);
      final imageUrlCol = _readOptionalString(
          row,
          headers,
          ['image_url', 'image', 'photo', 'photo_url']);

      // Auto-infer isPerishable if perishable date/batch attributes exist
      final bool resolvedIsPerishable = (isPerishable ?? false) ||
          expiryDate != null ||
          shelfLifeDays != null ||
          shelfLifeHours != null ||
          (vendorBatchNumber != null && vendorBatchNumber.isNotEmpty);

      // Warning if perishable has initial stock without expiry/shelf life metadata
      if (resolvedIsPerishable && (stock ?? 0) > 0 && expiryDate == null && shelfLifeDays == null && shelfLifeHours == null) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'expiry_date',
          message: 'Perishable item has stock but no expiry date or shelf life days. FEFO tracking will flag this stock as "unknown expiry" until updated.',
          severity: BulkImportIssueSeverity.warning,
          suggestedFix: 'Provide expiry_date (YYYY-MM-DD) or shelf_life_days to enable automated FEFO rotation.',
        ));
      }

      // Check matched uploaded image file
      BulkImportPickedImage? matchedImage;
      if (name.isNotEmpty && pickedImages.isNotEmpty) {
        matchedImage = pickedImages.where((img) => img.cleanName == normName).firstOrNull;
      }

      final existing = ingredientLookup.find(name: name, sku: sku ?? '', barcode: barcode ?? '', nameAr: nameAr);
      final action = issues.any((i) => i.isError) ? 'blocked' : (existing != null ? 'update' : 'create');

      if (existing != null && !issues.any((i) => i.isError)) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'name',
          message: 'Ingredient "${existing.name}" already exists in inventory. It will be safely updated in-place (no duplicate item will be created).',
          severity: BulkImportIssueSeverity.info,
        ));
      }

      final draft = issues.any((i) => i.isError)
          ? null
          : _IngredientImportDraft(
              name: name,
              nameAr: nameAr,
              costPerUnit: cost ?? 0.0,
              category: category,
              unit: unit,
              sku: sku,
              barcode: barcode,
              stock: stock,
              minStock: minStock,
              parLevel: parLevel,
              isPerishable: resolvedIsPerishable,
              shelfLifeDays: shelfLifeDays,
              shelfLifeHours: shelfLifeHours,
              expiryDate: expiryDate,
              allergenTags: allergenTags,
              supplierIds: supplierIds,
              isActive: isActive,
              imageUrl: matchedImage != null ? null : imageUrlCol,
              yieldPercent: yieldPercent,
              purchaseUnit: purchaseUnit,
              purchaseUnitSize: purchaseUnitSize,
              reorderLeadTimeDays: reorderLeadTimeDays,
              storageTemp: storageTemp,
              storageZone: storageZone,
              brand: brand,
              certifications: certifications,
              vendorBatchNumber: vendorBatchNumber,
              notes: notes,
              isGlobal: isGlobal,
            );

      results.add(BulkImportRowResult(
        rowNumber: rowNum,
        entityType: BulkImportEntityType.ingredients,
        action: action,
        displayName: name.isEmpty
            ? (nameAr != null && nameAr.isNotEmpty ? nameAr : 'Row $rowNum')
            : (nameAr != null && nameAr.isNotEmpty ? '$name ($nameAr)' : name),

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
      final nameAr = _readOptionalString(row, headers, ['name_ar', 'name_arabic', 'arabic_name', 'arabic']);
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

      final description = _readOptionalString(row, headers, ['description', 'desc', 'notes']) ?? '';
      final descriptionAr = _readOptionalString(row, headers, ['description_ar', 'description_arabic', 'arabic_description']);
      final difficulty = _readOptionalString(row, headers, ['difficulty', 'difficulty_level', 'level']) ?? 'medium';
      final prepTime = _readOptionalNonNegativeInt(row, headers, ['prep_time_minutes', 'prep_time', 'cook_time_minutes', 'cook_time', 'time_minutes', 'time'], rowNum, 'prep_time_minutes', issues) ?? 15;
      final servingSize = _readOptionalString(row, headers, ['serving_size', 'portion_size', 'portion']) ?? '';
      final yield_ = _readOptionalString(row, headers, ['yield', 'yield_quantity', 'servings']) ?? '';
      
      // Robust step extraction: column steps (step_1..50) OR single-cell (newlines, pipes, semicolons, numbers)
      final instructions = _parseRecipeSteps(row, headers);
      final instructionsAr = _readOptionalString(row, headers, ['instructions_ar', 'instructions_arabic', 'steps_ar', 'arabic_instructions', 'recipe_ar']);
      if (instructions.isEmpty) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'instructions',
          message: 'Recipe has no instructions or preparation steps.',
          severity: BulkImportIssueSeverity.warning,
          suggestedFix: 'Provide preparation steps using step_1, step_2 or the instructions column.',
        ));
      }

      final linkedMenuItemName = _readOptionalString(row, headers, ['linked_menu_item', 'linked_item', 'menu_item', 'item']);
      final imageUrlCol = _readOptionalString(row, headers, ['image_url', 'image', 'photo_url', 'photo']);
      final isActive = _readOptionalBool(row, headers, ['is_active', 'active', 'status'], rowNum, 'is_active', issues);
      final isGlobal = _readOptionalBool(row, headers, ['is_global', 'global'], rowNum, 'is_global', issues) ?? true;
      final categoryTags = _readCommaSeparatedStrings(row, headers, ['category', 'categories', 'category_tags', 'tags']);
      final explicitAllergens = _readAllergens(row, headers, rowNum, issues);
      final branchIdsDraft = _readCommaSeparatedStrings(row, headers, ['branch_ids', 'branches', 'branch']);

      // Parse ingredient triplets (ingredient_name_N, ingredient_qty_N, ingredient_unit_N) up to 50
      final recipeLines = <RecipeIngredientLine>[];
      final inheritedAllergens = <String>{};
      inheritedAllergens.addAll(explicitAllergens);

      for (var i = 1; i <= 50; i++) {
        final ingName = _readOptionalString(
            row, headers, [
              'ingredient_name_$i',
              'ing_name_$i',
              'ingredient_$i',
              'ing_$i',
              'ingredient_${i}_name',
              'ingredient $i name',
              'ingredient $i',
              'ing $i name',
              'ing $i',
              'item_$i',
              'item $i',
            ]);
        if (ingName == null || ingName.trim().isEmpty) continue;

        final qty = _readQuantityNumber(
                row,
                _resolveHeader(headers, [
                  'ingredient_qty_$i',
                  'ing_qty_$i',
                  'ingredient_quantity_$i',
                  'ing_quantity_$i',
                  'qty_$i',
                  'quantity_$i',
                  'ingredient_${i}_qty',
                  'ingredient_${i}_quantity',
                  'ing_${i}_qty',
                  'qty $i',
                  'quantity $i',
                  'ingredient $i qty',
                  'ingredient $i quantity',
                ]),
                rowNum,
                'ingredient_qty_$i',
                issues) ??
            0.0;
        final rawUnit = _readOptionalString(
                row, headers, [
                  'ingredient_unit_$i',
                  'ing_unit_$i',
                  'unit_$i',
                  'ingredient_${i}_unit',
                  'ing_${i}_unit',
                  'unit $i',
                  'ingredient $i unit',
                ]) ??
            'pieces';
        final normUnit = _unitMap[rawUnit.toLowerCase()] ?? rawUnit;

        final cleanIngNorm = BulkImportImageUploader.normalizeName(ingName);
        final existingIng =
            ingredientLookup.find(name: ingName, sku: '', barcode: '');
        final ingId = existingIng?.id ?? '';

        if (existingIng != null) {
          inheritedAllergens.addAll(existingIng.allergenTags);
        } else if (!draftedIngredientNames.contains(cleanIngNorm)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'ingredient_name_$i',
            message:
                'Ingredient "$ingName" not found in Firestore or Ingredients sheet.',
            severity: BulkImportIssueSeverity.warning,
            suggestedFix:
                'Add "$ingName" to Ingredients sheet to enable inventory tracking.',
          ));
        }

        recipeLines.add(RecipeIngredientLine(
          ingredientId: ingId,
          ingredientName: ingName,
          quantity: qty,
          unit: normUnit,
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

      final existing = recipeLookup.find(name: name, nameAr: nameAr);
      final action = issues.any((i) => i.isError) ? 'blocked' : (existing != null ? 'update' : 'create');

      if (existing != null && !issues.any((i) => i.isError)) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'name',
          message: 'Recipe "${existing.name}" already exists. It will be safely updated in-place (no duplicate recipe will be created).',
          severity: BulkImportIssueSeverity.info,
        ));
      }

      final draft = issues.any((i) => i.isError)
          ? null
          : _RecipeImportDraft(
              name: name,
              nameAr: nameAr,
              description: description,
              descriptionAr: descriptionAr,
              difficultyLevel: difficulty,
              prepTimeMinutes: prepTime,
              servingSize: servingSize,
              yield_: yield_,
              instructions: instructions,
              instructionsAr: instructionsAr,
              ingredients: recipeLines,
              allergenTags: inheritedAllergens.toList()..sort(),
              categoryTags: categoryTags,
              isGlobal: isGlobal,
              branchIds: branchIdsDraft,
              linkedMenuItemName: linkedMenuItemName,
              imageUrl: matchedImage != null ? null : imageUrlCol,
              isActive: isActive,
            );

      results.add(BulkImportRowResult(
        rowNumber: rowNum,
        entityType: BulkImportEntityType.recipes,
        action: action,
        displayName: name.isEmpty
            ? (nameAr != null && nameAr.isNotEmpty ? nameAr : 'Row $rowNum')
            : (nameAr != null && nameAr.isNotEmpty ? '$name ($nameAr)' : name),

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
    required _MenuItemLookup menuItemLookup,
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
    final seenBarcodes = <String, int>{};

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      if (_isRowEmpty(row)) continue;
      final rowNum = r + 1;
      final issues = <BulkImportIssue>[];

      final name = _readString(row, _resolveHeader(headers, [
        'name', 'item_name', 'dish_name', 'menu_item', 'dish', 'product_name', 'item', 'name_en', 'title',
        'اسم', 'الاسم', 'اسم_الطبق', 'اسم_الصنف', 'الطبق'
      ]));
      final nameAr = _readOptionalString(row, headers, [
        'name_ar', 'namear', 'name_arabic', 'arabic_name', 'arabic', 'dish_name_ar', 'item_name_ar',
        'الاسم_بالعربية', 'الاسم_العربي', 'اسم_عربي', 'عربي'
      ]);
      final resolvedName = name.isNotEmpty ? name : (nameAr ?? '');
      final normName = normalizeEntityName(resolvedName);

      if (resolvedName.isEmpty) {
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

      final price = _readRequiredNumber(row, _resolveHeader(headers, [
        'price', 'selling_price', 'sale_price', 'dish_price', 'rate', 'menu_price', 'price_qar', 'qar_price', 'cost_qar',
        'السعر', 'سعر_البيع', 'سعر'
      ]), rowNum, 'price', issues) ?? 0.0;
      final discountedPrice = _readOptionalNonNegativeNumber(row, headers, [
        'discounted_price', 'discount_price', 'promo_price', 'offer_price',
        'السعر_بعد_الخصم', 'سعر_الخصم', 'خصم'
      ], rowNum, 'discounted_price', issues);
      final categoryName = _readOptionalString(row, headers, [
        'category', 'category_name', 'cat', 'category_en', 'section', 'group',
        'الفئة', 'التصنيف', 'القسم'
      ]) ?? 'General';
      final categoryAr = _readOptionalString(row, headers, [
        'category_ar', 'categoryar', 'category_arabic', 'arabic_category',
        'الفئة_بالعربية', 'التصنيف_بالعربي', 'قسم_عربي'
      ]);
      final description = _readOptionalString(row, headers, [
        'description', 'desc', 'details', 'description_en', 'about',
        'الوصف', 'التفاصيل'
      ]) ?? '';
      final descriptionAr = _readOptionalString(row, headers, [
        'description_ar', 'descriptionar', 'description_arabic', 'arabic_description',
        'الوصف_بالعربية', 'الوصف_العربي', 'تفاصيل_بالعربي'
      ]);
      final isAvailable = _readOptionalBool(row, headers, [
        'is_available', 'available', 'متاح', 'متوفر'
      ], rowNum, 'is_available', issues);
      final isPopular = _readOptionalBool(row, headers, [
        'is_popular', 'popular', 'شائع', 'مميز'
      ], rowNum, 'is_popular', issues);
      final isVeg = _readOptionalBool(row, headers, [
        'is_veg', 'veg', 'vegetarian', 'نباتي'
      ], rowNum, 'is_veg', issues);
      final isGlobal = _readOptionalBool(row, headers, [
        'is_global', 'global', 'عام', 'شامل'
      ], rowNum, 'is_global', issues);
      final sortOrder = _readOptionalNonNegativeInt(row, headers, [
        'sort_order', 'sort', 'order', 'ترتيب'
      ], rowNum, 'sort_order', issues);
      final calories = _readOptionalNonNegativeInt(row, headers, [
        'calories', 'calorie', 'cal', 'kcal', 'energy_kcal', 'energy', 'سعرات'
      ], rowNum, 'calories', issues);
      final rawBarcode = _readOptionalString(row, headers, [
        'barcode', 'upc', 'ean', 'sku', 'code', 'باركود', 'رمز'
      ]);
      final cleanBarcode = rawBarcode?.trim() ?? '';
      final isPlaceholderBarcode = cleanBarcode.isEmpty ||
          cleanBarcode == '-' ||
          cleanBarcode == '0' ||
          cleanBarcode.toLowerCase() == 'n/a' ||
          cleanBarcode.toLowerCase() == 'none' ||
          cleanBarcode.toLowerCase() == 'null';
      final barcode = isPlaceholderBarcode ? null : cleanBarcode;

      if (barcode != null && barcode.isNotEmpty) {
        final normBarcode = barcode.toLowerCase();
        if (seenBarcodes.containsKey(normBarcode)) {
          issues.add(BulkImportIssue(
            rowNumber: rowNum,
            field: 'barcode',
            message: 'Shared barcode in spreadsheet (Row ${seenBarcodes[normBarcode]}). Shared barcode will be imported; you can update barcodes in POS/Inventory anytime.',
            severity: BulkImportIssueSeverity.info,
          ));
        } else {
          seenBarcodes[normBarcode] = rowNum;
        }
      }

      final imageUrlCol = _readOptionalString(row, headers, [
        'image_url', 'image', 'photo', 'photo_url', 'imageurl', 'img', 'pic', 'picture',
        'الصورة', 'رابط_الصورة', 'صورة'
      ]);
      final rawTags = _readOptionalString(row, headers, ['tags', 'وسوم', 'علامات']) ?? '';
      final tags = rawTags.split(RegExp(r'[,|;]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      final estimatedTime = _readOptionalString(row, headers, [
        'estimated_time', 'prep_time', 'preparation_time', 'time', 'وقت_التحضير'
      ]);
      final linkedRecipeName = _readOptionalString(row, headers, [
        'linked_recipe', 'recipe', 'recipe_name', 'linked_recipe_name', 'الوصفة'
      ]);
      final rawVariants = _readOptionalString(row, headers, [
        'variants', 'sizes', 'portions', 'variant', 'أحجام', 'خيارات'
      ]);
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
      final existingCat = categoryLookup.find(categoryName, categoryAr);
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
      if (pickedImages.isNotEmpty) {
        // 1. If imageUrl column matches an uploaded image file name
        if (imageUrlCol != null && imageUrlCol.isNotEmpty && !imageUrlCol.startsWith('http://') && !imageUrlCol.startsWith('https://')) {
          final cleanCol = BulkImportImageUploader.normalizeName(imageUrlCol);
          matchedImage = pickedImages.where((img) =>
            img.fileName.toLowerCase() == imageUrlCol.toLowerCase() ||
            img.cleanName == cleanCol
          ).firstOrNull;
        }
        // 2. Match by English dish name
        matchedImage ??= pickedImages.where((img) =>
          img.cleanName == normName ||
          img.cleanName == BulkImportImageUploader.normalizeName(resolvedName)
        ).firstOrNull;
        // 3. Match by Arabic dish name
        if (matchedImage == null && nameAr != null && nameAr.isNotEmpty) {
          final normArImg = BulkImportImageUploader.normalizeName(nameAr);
          matchedImage = pickedImages.where((img) => img.cleanName == normArImg).firstOrNull;
        }
      }

      final existingItem = menuItemLookup.find(name: resolvedName, barcode: barcode, nameAr: nameAr);
      final existingDocId = existingItem?['id']?.toString();
      final action = issues.any((i) => i.isError)
          ? 'blocked'
          : (existingItem != null ? 'update' : 'create');

      if (existingItem != null && !issues.any((i) => i.isError)) {
        issues.add(BulkImportIssue(
          rowNumber: rowNum,
          field: 'name',
          message: 'Dish "${existingItem['name'] ?? resolvedName}" already exists. It will be safely synced in-place without creating a duplicate dish.',
          severity: BulkImportIssueSeverity.info,
        ));
      }

      final draft = issues.any((i) => i.isError)
          ? null
          : _MenuItemImportDraft(
              name: resolvedName,
              nameAr: nameAr,
              price: price,
              discountedPrice: discountedPrice,
              categoryName: categoryName,
              categoryAr: categoryAr,
              description: description,
              descriptionAr: descriptionAr,
              isAvailable: isAvailable,
              isPopular: isPopular,
              isVeg: isVeg,
              isGlobal: isGlobal,
              sortOrder: sortOrder,
              calories: calories,
              barcode: barcode,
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
        displayName: resolvedName.isEmpty
            ? (nameAr != null && nameAr.isNotEmpty ? nameAr : 'Row $rowNum')
            : (nameAr != null && nameAr.isNotEmpty && nameAr != resolvedName ? '$resolvedName ($nameAr)' : resolvedName),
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
      final nameAr = _readOptionalString(row, headers, ['name_ar', 'name_arabic', 'arabic_name', 'arabic']);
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
      final rawRole = _readOptionalString(row, headers, ['role']) ?? 'staff';
      final role = StaffImportPermissions.normalizeRole(rawRole);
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
              nameAr: nameAr,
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
        displayName: name.isEmpty
            ? (nameAr != null && nameAr.isNotEmpty ? nameAr : email)
            : (nameAr != null && nameAr.isNotEmpty ? '$name ($nameAr)' : name),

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
    bool skipErrors = false,
    bool overwriteExisting = true,
    bool skipExisting = false,
  }) async {
    await ConnectionUtils.requireOnline(action: 'commit bulk import');
    if (!session.canCommit && (!skipErrors || !session.canCommitAny)) {
      throw const FormatException('Cannot commit import session: one or more entities have blocking errors.');
    }

    final branchIds = session.branchIds;
    final createdCategoryNames = <String, String>{}; // name -> categoryId

    var ingCreated = 0, ingUpdated = 0;
    var recCreated = 0, recUpdated = 0;
    var menuCreated = 0, menuUpdated = 0;
    var staffCreated = 0, staffUpdated = 0;
    var catsCreated = 0, imagesUploaded = 0;
    var totalSkipped = session.totalErrorRows;
    var totalFailed = 0;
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
    var stockMovementsCreated = 0;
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

        final existing = latestLookup.find(name: draft.name, sku: draft.sku ?? '', barcode: draft.barcode ?? '', nameAr: draft.nameAr);

        if (existing != null) {
          createdIngredientIdsByName[normName] = existing.id;
          if (skipExisting) {
            totalSkipped++;
            continue;
          }
          final updatedData = _buildUpdatedIngredientData(existing, draft, branchIds: branchIds, imageUrl: finalImageUrl);
          batch.update(_ingredientsCol.doc(existing.id), updatedData);
          ingUpdated++;
          pendingWrites++;

          // Stock movement audit for updated ingredient
          if (draft.stock != null) {
            for (final bId in branchIds) {
              final oldBal = existing.getStock(bId);
              final newBal = draft.stock!;
              final delta = newBal - oldBal;
              if (delta.abs() > 0.0001) {
                final movRef = _stockMovementsCol.doc();
                batch.set(movRef, {
                  'branchIds': [bId],
                  'ingredientId': existing.id,
                  'ingredientName': draft.name,
                  'movementType': 'inventory_adjustment',
                  'operationId': movRef.id,
                  'sourceType': 'bulk_import',
                  'sourceScreen': 'bulk_upload_studio',
                  'quantity': delta,
                  'unit': draft.unit.isNotEmpty ? draft.unit : existing.unit,
                  'unitCost': draft.costPerUnit > 0 ? draft.costPerUnit : existing.costPerUnit,
                  'balanceBefore': oldBal,
                  'balanceAfter': newBal,
                  'referenceId': session.sessionId,
                  'reason': 'Bulk Import Adjustment: ${session.fileName}',
                  'actorId': 'system_bulk_import',
                  'actorName': 'Bulk Import Service',
                  'createdAt': FieldValue.serverTimestamp(),
                });
                stockMovementsCreated++;
                pendingWrites++;
              }
            }
          }
        } else {
          final docRef = _ingredientsCol.doc();
          createdIngredientIdsByName[normName] = docRef.id;
          final newData = _buildNewIngredientData(docRef.id, draft, branchIds: branchIds, imageUrl: finalImageUrl);
          batch.set(docRef, newData);
          ingCreated++;
          pendingWrites++;

          // Stock movement audit for new initial stock
          if (draft.stock != null && draft.stock! > 0) {
            for (final bId in branchIds) {
              final movRef = _stockMovementsCol.doc();
              batch.set(movRef, {
                'branchIds': [bId],
                'ingredientId': docRef.id,
                'ingredientName': draft.name,
                'movementType': 'initial_stock',
                'operationId': movRef.id,
                'sourceType': 'bulk_import',
                'sourceScreen': 'bulk_upload_studio',
                'quantity': draft.stock!,
                'unit': draft.unit,
                'unitCost': draft.costPerUnit,
                'balanceBefore': 0.0,
                'balanceAfter': draft.stock!,
                'referenceId': session.sessionId,
                'reason': 'Bulk Import Initial Stock: ${session.fileName}',
                'actorId': 'system_bulk_import',
                'actorName': 'Bulk Import Service',
                'createdAt': FieldValue.serverTimestamp(),
              });
              stockMovementsCreated++;
              pendingWrites++;
            }
          }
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
      final existingMenuItemsForLink = await _fetchExistingMenuItems(branchIds);
      final linkMenuLookup = _MenuItemLookup(existingMenuItemsForLink);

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

        final existing = latestLookup.find(name: draft.name, nameAr: draft.nameAr);
        final matchedLinkedMenuItem =
            (draft.linkedMenuItemName != null &&
                    draft.linkedMenuItemName!.trim().isNotEmpty)
                ? linkMenuLookup.find(name: draft.linkedMenuItemName!)
                : null;
        final resolvedLinkedMenuId = matchedLinkedMenuItem?['id']?.toString();
        final resolvedLinkedMenuName = matchedLinkedMenuItem != null
            ? (matchedLinkedMenuItem['name']?.toString() ??
                draft.linkedMenuItemName)
            : draft.linkedMenuItemName;

        if (existing != null) {
          createdRecipeIdsByName[normName] = existing.id;
          if (skipExisting) {
            totalSkipped++;
            continue;
          }
          final updatedRecipe = existing.copyWith(
            branchIds: draft.branchIds.isNotEmpty
                ? draft.branchIds
                : [...{...existing.branchIds, ...branchIds}],
            name: draft.name,
            nameAr: draft.nameAr ?? existing.nameAr,
            description: draft.description,
            descriptionAr: draft.descriptionAr ?? existing.descriptionAr,
            ingredients: resolvedLines,
            totalCost: _calculateRecipeCost(resolvedLines, allIngredients),
            instructions: draft.instructions.isNotEmpty ? draft.instructions : existing.instructions,
            instructionsAr: draft.instructionsAr ?? existing.instructionsAr,
            prepTimeMinutes: draft.prepTimeMinutes,
            yield_: draft.yield_,
            servingSize: draft.servingSize,
            difficultyLevel: draft.difficultyLevel,
            categoryTags: draft.categoryTags.isNotEmpty ? draft.categoryTags : existing.categoryTags,
            allergenTags: draft.allergenTags.isNotEmpty ? draft.allergenTags : existing.allergenTags,
            photoUrls: finalImageUrl != null ? [finalImageUrl] : existing.photoUrls,
            linkedMenuItemId: resolvedLinkedMenuId ?? existing.linkedMenuItemId,
            linkedMenuItemName:
                resolvedLinkedMenuName ?? existing.linkedMenuItemName,
            isGlobal: draft.isGlobal ?? existing.isGlobal,
            isActive: draft.isActive ?? existing.isActive,
            updatedAt: TimeUtils.nowQatar(),
          );
          final data = updatedRecipe.toFirestore();
          if (draft.nameAr != null && draft.nameAr!.isNotEmpty) {
            data['name_ar'] = draft.nameAr;
            data['nameAr'] = draft.nameAr;
          }
          if (draft.descriptionAr != null && draft.descriptionAr!.isNotEmpty) {
            data['description_ar'] = draft.descriptionAr;
            data['descriptionAr'] = draft.descriptionAr;
          }
          if (draft.instructionsAr != null && draft.instructionsAr!.isNotEmpty) {
            data['instructions_ar'] = draft.instructionsAr;
            data['instructionsAr'] = draft.instructionsAr;
          }
          batch.update(_recipesCol.doc(existing.id), data);
          recUpdated++;
        } else {
          final docRef = _recipesCol.doc();
          createdRecipeIdsByName[normName] = docRef.id;
          final newRecipe = RecipeModel(
            id: docRef.id,
            branchIds: draft.branchIds.isNotEmpty ? draft.branchIds : branchIds,
            name: draft.name,
            nameAr: draft.nameAr,
            description: draft.description,
            descriptionAr: draft.descriptionAr,
            ingredients: resolvedLines,
            ingredientIds: RecipeModel.ingredientIdsFromLines(resolvedLines),
            totalCost: _calculateRecipeCost(resolvedLines, allIngredients),
            instructions: draft.instructions,
            instructionsAr: draft.instructionsAr,
            prepTimeMinutes: draft.prepTimeMinutes,
            yield_: draft.yield_,
            servingSize: draft.servingSize,
            difficultyLevel: draft.difficultyLevel,
            categoryTags: draft.categoryTags,
            allergenTags: draft.allergenTags,
            photoUrls: finalImageUrl != null ? [finalImageUrl] : [],
            linkedMenuItemId: resolvedLinkedMenuId,
            linkedMenuItemName: resolvedLinkedMenuName,
            isGlobal: draft.isGlobal ?? true,
            isActive: draft.isActive ?? true,
            createdAt: TimeUtils.nowQatar(),
            updatedAt: TimeUtils.nowQatar(),
          );
          final data = newRecipe.toFirestore();
          if (draft.nameAr != null && draft.nameAr!.isNotEmpty) {
            data['name_ar'] = draft.nameAr;
            data['nameAr'] = draft.nameAr;
          }
          if (draft.descriptionAr != null && draft.descriptionAr!.isNotEmpty) {
            data['description_ar'] = draft.descriptionAr;
            data['descriptionAr'] = draft.descriptionAr;
          }
          if (draft.instructionsAr != null && draft.instructionsAr!.isNotEmpty) {
            data['instructions_ar'] = draft.instructionsAr;
            data['instructionsAr'] = draft.instructionsAr;
          }
          batch.set(docRef, data);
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
      final latestMenuItems = await _fetchExistingMenuItems(branchIds);
      final menuItemLookup = _MenuItemLookup(latestMenuItems);

      var batch = _firestore.batch();
      var pendingWrites = 0;

      // Collect unique category names from rows that can commit
      final uniqueCategoryNames = <String>{};
      final categoryArMap = <String, String>{};
      for (final row in menuPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _MenuItemImportDraft;
        final catName = draft.categoryName.trim();
        if (catName.isNotEmpty) {
          uniqueCategoryNames.add(catName);
          if (draft.categoryAr != null && draft.categoryAr!.trim().isNotEmpty) {
            categoryArMap[catName.toLowerCase()] = draft.categoryAr!.trim();
          }
        }
      }

      // Ensure categories exist and are linked to branches (each category doc written at most ONCE)
      final updatedCategoryDocIds = <String>{};
      for (final catName in uniqueCategoryNames) {
        final existingCat = categoryLookup.find(catName, categoryArMap[catName.toLowerCase()]);
        if (existingCat == null && !createdCategoryNames.containsKey(catName.toLowerCase())) {
          final catRef = _categoriesCol.doc();
          batch.set(catRef, {
            'name': catName,
            'name_ar': categoryArMap[catName.toLowerCase()] ?? '',
            'nameAr': categoryArMap[catName.toLowerCase()] ?? '',
            'sortOrder': 0,
            'isActive': true,
            if (branchIds.isNotEmpty) 'branchIds': branchIds,
            'createdAt': FieldValue.serverTimestamp(),
          });
          createdCategoryNames[catName.toLowerCase()] = catRef.id;
          categoryLookup.register({'id': catRef.id, 'name': catName, 'name_ar': categoryArMap[catName.toLowerCase()] ?? '', 'nameAr': categoryArMap[catName.toLowerCase()] ?? ''});
          catsCreated++;
          pendingWrites++;
        } else if (existingCat != null) {
          final catId = existingCat['id']?.toString() ?? '';
          if (catId.isNotEmpty && !updatedCategoryDocIds.contains(catId)) {
            updatedCategoryDocIds.add(catId);
            final catUpdates = <String, dynamic>{};
            if (branchIds.isNotEmpty) {
              catUpdates['branchIds'] = FieldValue.arrayUnion(branchIds);
            }
            final existingNameAr = (existingCat['name_ar'] ?? existingCat['nameAr'] ?? '').toString();
            final providedNameAr = categoryArMap[catName.toLowerCase()];
            if (existingNameAr.isEmpty && providedNameAr != null && providedNameAr.isNotEmpty) {
              catUpdates['name_ar'] = providedNameAr;
              catUpdates['nameAr'] = providedNameAr;
            }
            if (catUpdates.isNotEmpty) {
              batch.update(_categoriesCol.doc(catId), catUpdates);
              pendingWrites++;
            }
          }
        }

        if (pendingWrites >= 400) {
          await batch.commit();
          batch = _firestore.batch();
          pendingWrites = 0;
        }
      }

      // Save menu items
      final writtenMenuDocIds = <String>{};
      for (final row in menuPreview.rows.where((r) => r.canCommit)) {
        final draft = row.draft as _MenuItemImportDraft;
        final uploadedUrl = uploadedImageUrls['${row.entityType.name}_${row.rowNumber}'];
        final finalImageUrl = uploadedUrl ?? draft.imageUrl;

        // Resolve recipeId
        String? recipeId;
        if (draft.linkedRecipeName != null && draft.linkedRecipeName!.isNotEmpty) {
          final recNorm = BulkImportImageUploader.normalizeName(draft.linkedRecipeName!);
          recipeId = createdRecipeIdsByName[recNorm] ?? recipeLookup.find(name: draft.linkedRecipeName!)?.id;
        }

        final recipeCost = (recipeId != null && recipeId.isNotEmpty)
            ? latestRecipes.where((r) => r.id == recipeId).firstOrNull?.totalCost
            : null;

        // Resolve document reference safely:
        // Match existing item by normalized name, or Arabic name
        final existingItem = menuItemLookup.find(
          name: draft.name,
          barcode: draft.barcode,
          nameAr: draft.nameAr,
        );
        final bool isUpdate = existingItem != null && existingItem['id'] != null;

        if (isUpdate && skipExisting) {
          totalSkipped++;
          continue;
        }

        var catId = categoryLookup.find(draft.categoryName, draft.categoryAr)?['id']?.toString() ??
            createdCategoryNames[draft.categoryName.toLowerCase()] ??
            '';

        if (catId.isEmpty && isUpdate) {
          catId = (existingItem['categoryId'] ?? '').toString();
        }

        // If category is STILL empty and draft.categoryName is provided, auto-create it right now!
        if (catId.isEmpty && draft.categoryName.trim().isNotEmpty) {
          final catRef = _categoriesCol.doc();
          catId = catRef.id;
          final catName = draft.categoryName.trim();
          final catAr = draft.categoryAr?.trim() ?? '';
          batch.set(catRef, {
            'name': catName,
            'name_ar': catAr,
            'nameAr': catAr,
            'sortOrder': 0,
            'isActive': true,
            if (branchIds.isNotEmpty) 'branchIds': branchIds,
            'createdAt': FieldValue.serverTimestamp(),
          });
          createdCategoryNames[catName.toLowerCase()] = catId;
          categoryLookup.register({'id': catId, 'name': catName, 'name_ar': catAr, 'nameAr': catAr});
          catsCreated++;
          pendingWrites++;
        }

        final DocumentReference<Map<String, dynamic>> docRef;
        final Map<String, dynamic> data;

        if (isUpdate) {
          final existingId = existingItem['id'].toString();
          docRef = _menuItemsCol.doc(existingId);
          data = _buildUpdatedMenuItemData(
            existingItem,
            draft,
            branchIds: branchIds,
            categoryId: catId,
            recipeId: recipeId,
            recipeCost: recipeCost,
            finalImageUrl: finalImageUrl,
            overwriteExisting: overwriteExisting,
          );
        } else {
          docRef = _menuItemsCol.doc();
          data = _buildNewMenuItemData(
            docRef.id,
            draft,
            branchIds: branchIds,
            categoryId: catId,
            recipeId: recipeId,
            recipeCost: recipeCost,
            finalImageUrl: finalImageUrl,
            sessionId: session.sessionId,
          );
        }

        // If this document ID was already touched in the current batch, commit before writing again
        if (writtenMenuDocIds.contains(docRef.id)) {
          if (pendingWrites > 0) {
            await batch.commit();
            batch = _firestore.batch();
            pendingWrites = 0;
            writtenMenuDocIds.clear();
          }
        }

        batch.set(docRef, data, SetOptions(merge: true));
        writtenMenuDocIds.add(docRef.id);

        if (isUpdate) {
          menuUpdated++;
        } else {
          menuCreated++;
          menuItemLookup.register({
            'id': docRef.id,
            'name': draft.name,
            'name_ar': draft.nameAr,
            'nameAr': draft.nameAr,
            'barcode': draft.barcode,
            'imageUrl': (data['imageUrl'] ?? '').toString(),
            'categoryId': catId,
          });
        }
        pendingWrites++;

        if (pendingWrites >= 400) {
          await batch.commit();
          batch = _firestore.batch();
          pendingWrites = 0;
          writtenMenuDocIds.clear();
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
        final normalizedRole = StaffImportPermissions.normalizeRole(draft.role);
        final staffType = normalizedRole == 'driver' ? 'driver' : 'staff';
        final defaultPermissions =
            StaffImportPermissions.defaultPermissionsForRole(normalizedRole);
        
        // Use existing document ID if found, otherwise fallback to sanitized email
        final staffId = existing != null && existing['id'] != null
            ? existing['id'].toString()
            : draft.email.replaceAll(RegExp(r'[.#$\[\]/]'), '_');
        final docRef = _firestore.collection('staff').doc(staffId);

        if (existing != null) {
          if (skipExisting) {
            totalSkipped++;
            continue;
          }
          final previousSalary = safeDouble(existing['salary']) ?? 0.0;
          final newSalary = draft.salary ?? previousSalary;
          final existingPerms = existing['permissions'];
          final shouldSeedPerms =
              !StaffImportPermissions.hasAnyGrantedPermission(existingPerms) &&
                  StaffImportPermissions.hasAnyGrantedPermission(
                      defaultPermissions);
          
          final updateData = {
            'name': draft.name,
            if (draft.nameAr != null && draft.nameAr!.isNotEmpty) 'name_ar': draft.nameAr,
            'phone': draft.phone.isNotEmpty ? draft.phone : existing['phone'],
            'role': normalizedRole,
            'roleNormalized': normalizedRole,
            if (shouldSeedPerms) 'permissions': defaultPermissions,
            if (draft.salary != null) 'salary': draft.salary,
            if (draft.qid != null) 'qid': draft.qid,
            if (draft.passportNumber != null) 'passportNumber': draft.passportNumber,
            if (draft.joiningDate != null) 'joiningDate': draft.joiningDate,
            'isActive': draft.isActive ?? existing['isActive'] ?? true,
            if (branchIds.isNotEmpty) 'branchIds': FieldValue.arrayUnion(branchIds),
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
            'name_ar': draft.nameAr ?? '',
            'email': draft.email,
            'phone': draft.phone,
            'role': normalizedRole,
            'roleNormalized': normalizedRole,
            'qid': draft.qid ?? '',
            'passportNumber': draft.passportNumber ?? '',
            if (draft.salary != null) 'salary': salary,
            'roleFields': {},
            'isActive': draft.isActive ?? true,
            'branchIds': branchIds,
            'permissions': defaultPermissions,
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

    // Trigger recipe cost recalculation if ingredients or recipes were updated
    if (ingCreated > 0 || ingUpdated > 0 || recCreated > 0 || recUpdated > 0) {
      unawaited(
        RecipeService()
            .recalculateCosts(branchIds: branchIds)
            .catchError((e) {
          debugPrint('⚠️ [BulkImport] Recipe cost recalculation failed: $e');
          return 0;
        }),
      );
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
      stockMovementsCreated: stockMovementsCreated,
      totalSkipped: totalSkipped,
      totalFailed: totalFailed,
      warnings: warnings,
    );
  }

  // ─── Data Helpers ────────────────────────────────────────────────────────
  Future<List<IngredientModel>> _fetchExistingIngredients(List<String> branchIds) async {
    try {
      final snap = await _ingredientsCol.limit(5000).get();
      return snap.docs.map(IngredientModel.fromFirestore).toList();
    } catch (e) {
      debugPrint('⚠️ [BulkImport] Failed to fetch existing ingredients: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> _fetchExistingStaff(List<String> branchIds) async {
    try {
      final snap = await _firestore.collection('staff').limit(5000).get();
      return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
    } catch (e) {
      debugPrint('⚠️ [BulkImport] Failed to fetch existing staff: $e');
      return [];
    }
  }

  Future<List<RecipeModel>> _fetchExistingRecipes(List<String> branchIds) async {
    try {
      final snap = await _recipesCol.where('isActive', isEqualTo: true).get();
      return snap.docs.map(RecipeModel.fromFirestore).toList();
    } catch (e) {
      debugPrint('⚠️ [BulkImport] Failed to fetch existing recipes: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> _fetchExistingCategories() async {
    try {
      final snap = await _categoriesCol.get();
      return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
    } catch (e) {
      debugPrint('⚠️ [BulkImport] Failed to fetch existing categories: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> _fetchExistingMenuItems(List<String> branchIds) async {
    try {
      final snap = await _menuItemsCol.limit(5000).get();
      return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
    } catch (e) {
      debugPrint('⚠️ [BulkImport] Failed to fetch existing menu items: $e');
      return [];
    }
  }

  Future<List<Supplier>> _fetchSuppliers() async {
    try {
      final snap = await _suppliersCol.limit(5000).get();
      return snap.docs.map((doc) => Supplier.fromMap(doc.id, doc.data())).toList();
    } catch (e) {
      debugPrint('⚠️ [BulkImport] Failed to fetch existing suppliers: $e');
      return [];
    }
  }

  double _calculateRecipeCost(List<RecipeIngredientLine> lines, List<IngredientModel> ingredients) {
    final ingredientsById = <String, IngredientModel>{
      for (final ing in ingredients) ing.id: ing,
    };
    return RecipeService.computeCostBreakdown(
      lines: lines,
      ingredientsById: ingredientsById,
    ).totalCost;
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
    final branchExpiryBatches = <String, List<Map<String, dynamic>>>{};

    final now = TimeUtils.nowQatar();
    final resolvedExpiry = draft.expiryDate ??
        (draft.shelfLifeDays != null && draft.shelfLifeDays! > 0
            ? PerishableBatchUtils.expiryFromShelfLife(receivedAt: now, shelfLifeDays: draft.shelfLifeDays)
            : (draft.shelfLifeHours != null && draft.shelfLifeHours! > 0
                ? now.add(Duration(hours: draft.shelfLifeHours!))
                : null));

    final isPerishable = (draft.isPerishable ?? false) ||
        resolvedExpiry != null ||
        draft.shelfLifeDays != null ||
        draft.shelfLifeHours != null;

    for (final bId in branchIds) {
      if (draft.stock != null) {
        stocks[bId] = draft.stock!;
        if (draft.stock! > 0 && isPerishable) {
          final mutation = PerishableBatchUtils.addBatch(
            const [],
            quantity: draft.stock!,
            branchId: bId,
            unit: draft.unit,
            costPerUnit: draft.costPerUnit,
            receivedAt: now,
            sourceType: 'bulk_import',
            sourceId: id,
            vendorBatchNumber: draft.vendorBatchNumber,
            expiryDate: resolvedExpiry,
            shelfLifeDaysSnapshot: draft.shelfLifeDays,
          );
          branchExpiryBatches[bId] = mutation.batches;
        }
      }
      if (draft.minStock != null) mins[bId] = draft.minStock!;
      if (draft.parLevel != null) pars[bId] = draft.parLevel!;
    }

    final model = IngredientModel(
      id: id,
      branchIds: branchIds,
      name: draft.name,
      nameAr: draft.nameAr,
      category: draft.category,
      unit: draft.unit,
      costPerUnit: draft.costPerUnit,
      branchStocks: stocks,
      branchMinThresholds: mins,
      branchParLevels: pars,
      branchExpiryBatches: branchExpiryBatches,
      supplierIds: draft.supplierIds,
      allergenTags: draft.allergenTags,
      isPerishable: isPerishable,
      shelfLifeDays: draft.shelfLifeDays,
      expiryDate: resolvedExpiry,
      imageUrl: imageUrl ?? draft.imageUrl,
      barcode: draft.barcode,
      sku: draft.sku,
      isActive: draft.isActive ?? true,
      isGlobal: draft.isGlobal,
      yieldPercent: draft.yieldPercent,
      shelfLifeHours: draft.shelfLifeHours,
      purchaseUnit: draft.purchaseUnit,
      purchaseUnitSize: draft.purchaseUnitSize,
      reorderLeadTimeDays: draft.reorderLeadTimeDays,
      storageTemp: draft.storageTemp,
      certifications: draft.certifications,
      storageZone: draft.storageZone,
      brand: draft.brand,
      notes: draft.notes,
      createdAt: now,
      updatedAt: now,
    );

    final data = model.toFirestore();
    if (draft.nameAr != null && draft.nameAr!.isNotEmpty) {
      data['name_ar'] = draft.nameAr;
      data['nameAr'] = draft.nameAr;
    }
    return data;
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
    final existingBatches = <String, List<Map<String, dynamic>>>{};
    existing.branchExpiryBatches.forEach((key, list) {
      existingBatches[key] = list.map((b) => Map<String, dynamic>.from(b)).toList();
    });

    final now = TimeUtils.nowQatar();
    final resolvedExpiry = draft.expiryDate ??
        (draft.shelfLifeDays != null && draft.shelfLifeDays! > 0
            ? PerishableBatchUtils.expiryFromShelfLife(receivedAt: now, shelfLifeDays: draft.shelfLifeDays)
            : (draft.shelfLifeHours != null && draft.shelfLifeHours! > 0
                ? now.add(Duration(hours: draft.shelfLifeHours!))
                : existing.expiryDate));

    final isPerishable = draft.isPerishable ??
        (existing.isPerishable ||
            draft.expiryDate != null ||
            draft.shelfLifeDays != null);

    for (final bId in branchIds) {
      if (draft.stock != null) {
        final oldStock = existing.getStock(bId);
        final newStock = draft.stock!;
        stocks[bId] = newStock;

        if (isPerishable) {
          final currentBranchBatches = existingBatches[bId] ?? const [];
          if (newStock <= 0) {
            existingBatches[bId] = const [];
          } else if (currentBranchBatches.isEmpty || oldStock <= 0) {
            final mutation = PerishableBatchUtils.addBatch(
              const [],
              quantity: newStock,
              branchId: bId,
              unit: draft.unit.isNotEmpty ? draft.unit : existing.unit,
              costPerUnit: draft.costPerUnit > 0 ? draft.costPerUnit : existing.costPerUnit,
              receivedAt: now,
              sourceType: 'bulk_import',
              sourceId: existing.id,
              vendorBatchNumber: draft.vendorBatchNumber,
              expiryDate: resolvedExpiry,
              shelfLifeDaysSnapshot: draft.shelfLifeDays ?? existing.shelfLifeDays,
            );
            existingBatches[bId] = mutation.batches;
          } else if (newStock > oldStock) {
            final delta = newStock - oldStock;
            final mutation = PerishableBatchUtils.addBatch(
              currentBranchBatches,
              quantity: delta,
              branchId: bId,
              unit: draft.unit.isNotEmpty ? draft.unit : existing.unit,
              costPerUnit: draft.costPerUnit > 0 ? draft.costPerUnit : existing.costPerUnit,
              receivedAt: now,
              sourceType: 'bulk_import',
              sourceId: existing.id,
              vendorBatchNumber: draft.vendorBatchNumber,
              expiryDate: resolvedExpiry,
              shelfLifeDaysSnapshot: draft.shelfLifeDays ?? existing.shelfLifeDays,
            );
            existingBatches[bId] = mutation.batches;
          } else if (newStock < oldStock) {
            final diff = oldStock - newStock;
            final mutation = PerishableBatchUtils.consumeFifo(
              currentBranchBatches,
              quantity: diff,
              now: now,
              includeExpired: true,
              includeUnknown: true,
            );
            existingBatches[bId] = mutation.batches;
          }
        }
      }
      if (draft.minStock != null) mins[bId] = draft.minStock!;
      if (draft.parLevel != null) pars[bId] = draft.parLevel!;
    }

    final updated = existing.copyWith(
      branchIds: [...{...existing.branchIds, ...branchIds}],
      name: draft.name,
      nameAr: draft.nameAr ?? existing.nameAr,
      category: draft.category.isNotEmpty ? draft.category : existing.category,
      unit: draft.unit.isNotEmpty ? draft.unit : existing.unit,
      costPerUnit: draft.costPerUnit > 0 ? draft.costPerUnit : existing.costPerUnit,
      branchStocks: stocks,
      branchMinThresholds: mins,
      branchParLevels: pars,
      branchExpiryBatches: existingBatches,
      supplierIds: draft.supplierIds.isNotEmpty ? draft.supplierIds : existing.supplierIds,
      allergenTags: draft.allergenTags.isNotEmpty ? draft.allergenTags : existing.allergenTags,
      isPerishable: isPerishable,
      shelfLifeDays: draft.shelfLifeDays ?? existing.shelfLifeDays,
      expiryDate: resolvedExpiry,
      imageUrl: imageUrl ?? draft.imageUrl ?? existing.imageUrl,
      barcode: draft.barcode ?? existing.barcode,
      sku: draft.sku ?? existing.sku,
      isActive: draft.isActive ?? existing.isActive,
      isGlobal: draft.isGlobal || existing.isGlobal,
      yieldPercent: draft.yieldPercent != 100.0 ? draft.yieldPercent : existing.yieldPercent,
      shelfLifeHours: draft.shelfLifeHours ?? existing.shelfLifeHours,
      purchaseUnit: draft.purchaseUnit ?? existing.purchaseUnit,
      purchaseUnitSize: draft.purchaseUnitSize ?? existing.purchaseUnitSize,
      reorderLeadTimeDays: draft.reorderLeadTimeDays ?? existing.reorderLeadTimeDays,
      storageTemp: draft.storageTemp ?? existing.storageTemp,
      certifications: draft.certifications.isNotEmpty ? draft.certifications : existing.certifications,
      storageZone: draft.storageZone ?? existing.storageZone,
      brand: draft.brand ?? existing.brand,
      notes: draft.notes ?? existing.notes,
      updatedAt: now,
    );

    final data = updated.toFirestore();
    if (draft.nameAr != null && draft.nameAr!.isNotEmpty) {
      data['name_ar'] = draft.nameAr;
      data['nameAr'] = draft.nameAr;
    }
    return data;
  }

  Map<String, dynamic> _buildNewMenuItemData(
    String id,
    _MenuItemImportDraft draft, {
    required List<String> branchIds,
    required String categoryId,
    String? recipeId,
    double? recipeCost,
    String? finalImageUrl,
    required String sessionId,
  }) {
    int prepMinutes = 15;
    if (draft.estimatedTime != null && draft.estimatedTime!.isNotEmpty) {
      final firstPart = draft.estimatedTime!.split(RegExp(r'[-–\s]')).first.trim();
      prepMinutes = int.tryParse(firstPart) ?? 15;
    }

    final resolvedImageUrl = (finalImageUrl != null && finalImageUrl.isNotEmpty)
        ? finalImageUrl
        : (draft.imageUrl ?? '');

    return <String, dynamic>{
      'name': draft.name,
      'name_ar': draft.nameAr ?? '',
      'nameAr': draft.nameAr ?? '',
      'description': draft.description,
      'description_ar': draft.descriptionAr ?? '',
      'descriptionAr': draft.descriptionAr ?? '',
      'price': draft.price,
      if (draft.discountedPrice != null) 'discountedPrice': draft.discountedPrice,
      'categoryId': categoryId,
      'category': draft.categoryName,
      if (draft.categoryAr != null && draft.categoryAr!.isNotEmpty) ...{
        'category_ar': draft.categoryAr,
        'categoryAr': draft.categoryAr,
      },
      'branchIds': branchIds.isNotEmpty ? branchIds : ['main_branch'],
      'isAvailable': draft.isAvailable ?? true,
      'isPopular': draft.isPopular ?? false,
      'isVeg': draft.isVeg ?? false,
      'isGlobal': draft.isGlobal ?? true,
      'sortOrder': draft.sortOrder ?? 0,
      if (draft.calories != null) 'calories': draft.calories,
      'imageUrl': resolvedImageUrl,
      if (draft.barcode != null && draft.barcode!.isNotEmpty)
        'barcode': draft.barcode,
      'tags': {
        'Spicy': draft.tags.contains('Spicy'),
        'Healthy': draft.tags.contains('Healthy'),
      },
      'EstimatedTime': draft.estimatedTime ?? '25-35',
      'preparationTime': prepMinutes,
      if (recipeId != null && recipeId.isNotEmpty) 'recipeId': recipeId,
      if (recipeCost != null) 'dishCost': recipeCost,
      if (draft.variants != null) 'variants': draft.variants,
      'allergens': draft.allergens,
      'lastUpdated': FieldValue.serverTimestamp(),
      'importSessionId': sessionId,
      'createdAt': FieldValue.serverTimestamp(),
    };
  }

  Map<String, dynamic> _buildUpdatedMenuItemData(
    Map<String, dynamic> existing,
    _MenuItemImportDraft draft, {
    required List<String> branchIds,
    required String categoryId,
    String? recipeId,
    double? recipeCost,
    String? finalImageUrl,
    required bool overwriteExisting,
  }) {
    final rawBranches = existing['branchIds'];
    final List<String> existingBranchIds;
    if (rawBranches is List) {
      existingBranchIds = rawBranches.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
    } else if (rawBranches is String && rawBranches.trim().isNotEmpty) {
      existingBranchIds = [rawBranches.trim()];
    } else {
      existingBranchIds = [];
    }
    final mergedBranchIds = <String>{...existingBranchIds, ...branchIds}.toList();

    // Arabic name
    final existingNameAr = (existing['name_ar'] ?? existing['nameAr'] ?? '').toString().trim();
    final providedNameAr = draft.nameAr?.trim();
    final resolvedNameAr = (providedNameAr != null && providedNameAr.isNotEmpty)
        ? providedNameAr
        : existingNameAr;

    // Arabic description
    final existingDescAr = (existing['description_ar'] ?? existing['descriptionAr'] ?? '').toString().trim();
    final providedDescAr = draft.descriptionAr?.trim();
    final resolvedDescAr = (providedDescAr != null && providedDescAr.isNotEmpty)
        ? providedDescAr
        : existingDescAr;

    // Image URL: Prefer uploaded or provided image, fallback to existing image
    final existingImageUrl = (existing['imageUrl'] ?? '').toString().trim();
    final providedImageUrl = (finalImageUrl != null && finalImageUrl.trim().isNotEmpty)
        ? finalImageUrl.trim()
        : (draft.imageUrl != null ? draft.imageUrl!.trim() : '');
    final resolvedImageUrl = providedImageUrl.isNotEmpty
        ? providedImageUrl
        : existingImageUrl;

    // Category
    final existingCatId = (existing['categoryId'] ?? '').toString().trim();
    final resolvedCatId = categoryId.isNotEmpty ? categoryId : existingCatId;
    final existingCatName = (existing['category'] ?? '').toString().trim();
    final resolvedCatName = draft.categoryName.isNotEmpty ? draft.categoryName : existingCatName;

    // Price: If overwriteExisting is true, use draft price; otherwise protect existing price!
    final existingPrice = safeDouble(existing['price']) ?? 0.0;
    final resolvedPrice = (overwriteExisting && draft.price > 0)
        ? draft.price
        : (existingPrice > 0 ? existingPrice : draft.price);

    // Preparation Time (handle ranges like "10-20" or strings safely without crashing)
    int prepMinutes = safeInt(existing['preparationTime']) ?? 15;
    if (draft.estimatedTime != null && draft.estimatedTime!.isNotEmpty) {
      final firstPart = draft.estimatedTime!.split(RegExp(r'[-–\s]')).first.trim();
      prepMinutes = int.tryParse(firstPart) ?? prepMinutes;
    }

    final data = <String, dynamic>{
      'name': (overwriteExisting || (existing['name']?.toString() ?? '').isEmpty)
          ? draft.name
          : (existing['name'] ?? draft.name),
      'name_ar': resolvedNameAr,
      'nameAr': resolvedNameAr,
      'description': (overwriteExisting && draft.description.isNotEmpty)
          ? draft.description
          : (existing['description'] ?? draft.description),
      'description_ar': resolvedDescAr,
      'descriptionAr': resolvedDescAr,
      'price': resolvedPrice,
      if (draft.discountedPrice != null && (overwriteExisting || existing['discountedPrice'] == null))
        'discountedPrice': draft.discountedPrice
      else if (existing['discountedPrice'] != null)
        'discountedPrice': safeDouble(existing['discountedPrice']) ?? existing['discountedPrice'],
      'categoryId': resolvedCatId,
      'category': resolvedCatName,
      if (draft.categoryAr != null && draft.categoryAr!.isNotEmpty) ...{
        'category_ar': draft.categoryAr,
        'categoryAr': draft.categoryAr,
      } else if (existing['category_ar'] != null || existing['categoryAr'] != null) ...{
        'category_ar': existing['category_ar'] ?? existing['categoryAr'],
        'categoryAr': existing['category_ar'] ?? existing['categoryAr'],
      },
      'branchIds': mergedBranchIds.isNotEmpty ? mergedBranchIds : (branchIds.isNotEmpty ? branchIds : ['main_branch']),
      'isAvailable': draft.isAvailable ?? existing['isAvailable'] ?? true,
      'isPopular': draft.isPopular ?? false,
      'isVeg': draft.isVeg ?? existing['isVeg'] ?? false,
      'isGlobal': draft.isGlobal ?? existing['isGlobal'] ?? true,
      'sortOrder': draft.sortOrder ?? safeInt(existing['sortOrder']) ?? 0,
      if (draft.calories != null)
        'calories': draft.calories
      else if (existing['calories'] != null)
        'calories': safeInt(existing['calories']) ?? existing['calories'],
      'imageUrl': resolvedImageUrl,
      if (draft.barcode != null && draft.barcode!.isNotEmpty)
        'barcode': draft.barcode
      else if (existing['barcode'] != null)
        'barcode': existing['barcode'],
      'tags': {
        'Spicy': draft.tags.contains('Spicy') || (existing['tags'] is Map && (existing['tags'] as Map)['Spicy'] == true),
        'Healthy': draft.tags.contains('Healthy') || (existing['tags'] is Map && (existing['tags'] as Map)['Healthy'] == true),
      },
      'EstimatedTime': draft.estimatedTime ?? existing['EstimatedTime'] ?? '25-35',
      'preparationTime': prepMinutes,
      if (recipeId != null && recipeId.isNotEmpty)
        'recipeId': recipeId
      else if (existing['recipeId'] != null)
        'recipeId': existing['recipeId'],
      if (recipeCost != null)
        'dishCost': recipeCost
      else if (existing['dishCost'] != null)
        'dishCost': safeDouble(existing['dishCost']) ?? existing['dishCost'],
      if (draft.variants != null && (overwriteExisting || existing['variants'] == null))
        'variants': draft.variants
      else if (existing['variants'] != null)
        'variants': existing['variants'],
      'allergens': draft.allergens.isNotEmpty ? draft.allergens : (existing['allergens'] ?? []),
      'lastUpdated': FieldValue.serverTimestamp(),
    };

    return data;
  }

  // ─── Generic Parsing Utilities ────────────────────────────────────────────
  static const Map<String, String> _unitMap = {
    'kg': 'kg',
    'kgs': 'kg',
    'kilo': 'kg',
    'kilos': 'kg',
    'kilogram': 'kg',
    'kilograms': 'kg',
    'g': 'g',
    'gm': 'g',
    'gms': 'g',
    'gram': 'g',
    'grams': 'g',
    'l': 'L',
    'ltr': 'L',
    'ltrs': 'L',
    'liter': 'L',
    'liters': 'L',
    'litre': 'L',
    'litres': 'L',
    'ml': 'mL',
    'mls': 'mL',
    'milliliter': 'mL',
    'milliliters': 'mL',
    'millilitre': 'mL',
    'millilitres': 'mL',
    'pieces': 'pieces',
    'piece': 'pieces',
    'pcs': 'pieces',
    'pc': 'pieces',
    'unit': 'pieces',
    'units': 'pieces',
    'nos': 'pieces',
    'item': 'pieces',
    'items': 'pieces',
    'dozen': 'dozen',
    'doz': 'dozen',
    'dz': 'dozen',
    'bunch': 'bunch',
    'bunches': 'bunch',
    'box': 'pieces',
    'can': 'pieces',
    'bottle': 'pieces',
    'pack': 'pieces',
    'packet': 'pieces',
  };

  static const Map<String, String> _categoryMap = {
    'produce': 'produce',
    'vegetable': 'produce',
    'vegetables': 'produce',
    'veggie': 'produce',
    'veggies': 'produce',
    'fruit': 'produce',
    'fruits': 'produce',
    'fresh': 'produce',
    'dairy': 'dairy',
    'milk': 'dairy',
    'cheese': 'dairy',
    'butter': 'dairy',
    'yogurt': 'dairy',
    'cream': 'dairy',
    'meat': 'meat',
    'poultry': 'meat',
    'chicken': 'meat',
    'beef': 'meat',
    'lamb': 'meat',
    'mutton': 'meat',
    'seafood': 'meat',
    'fish': 'meat',
    'pork': 'meat',
    'spices': 'spices',
    'spice': 'spices',
    'seasoning': 'spices',
    'seasonings': 'spices',
    'herb': 'spices',
    'herbs': 'spices',
    'masala': 'spices',
    'dry_goods': 'dry_goods',
    'dry goods': 'dry_goods',
    'dry': 'dry_goods',
    'grain': 'dry_goods',
    'grains': 'dry_goods',
    'flour': 'dry_goods',
    'rice': 'dry_goods',
    'sugar': 'dry_goods',
    'oil': 'dry_goods',
    'pasta': 'dry_goods',
    'pulses': 'dry_goods',
    'lentils': 'dry_goods',
    'beverages': 'beverages',
    'beverage': 'beverages',
    'drink': 'beverages',
    'drinks': 'beverages',
    'juice': 'beverages',
    'soda': 'beverages',
    'tea': 'beverages',
    'coffee': 'beverages',
    'syrup': 'beverages',
    'other': 'other',
    'misc': 'other',
    'miscellaneous': 'other',
  };

  static const Map<String, String> _storageTempMap = {
    'ambient': 'ambient',
    'room': 'ambient',
    'room temp': 'ambient',
    'room temperature': 'ambient',
    'normal': 'ambient',
    'chilled': 'chilled',
    'fridge': 'chilled',
    'refrigerated': 'chilled',
    'cold': 'chilled',
    'chill': 'chilled',
    'cool': 'chilled',
    'frozen': 'frozen',
    'freezer': 'frozen',
    'deep freeze': 'frozen',
    'ice': 'frozen',
    'dry': 'dry',
    'dry store': 'dry',
    'dry storage': 'dry',
  };

  static String _cleanNumberStr(String raw) {
    var s = raw.trim();
    s = s.replaceAll(
        RegExp(r'(?:QAR|QR|USD|\$|EUR|€|GBP|£|AED|SAR|INR|₹|%)',
            caseSensitive: false),
        '');
    s = s.replaceAll(',', '');
    const easternDigits = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
    for (var i = 0; i < 10; i++) {
      s = s.replaceAll(easternDigits[i], '$i');
    }
    s = s.replaceAll(RegExp(r'[^0-9.\-]'), '');
    return s.trim();
  }

  static DateTime? _parseDateFlexible(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateCellValue) return raw.asDateTimeLocal();
    if (raw is DateTimeCellValue) return raw.asDateTimeLocal();
    if (raw is DateTime) return raw;
    if (raw is Timestamp) return raw.toDate();

    if (raw is num && raw > 20000 && raw < 90000) {
      return DateTime(1899, 12, 30).add(Duration(days: raw.floor()));
    }

    final text = _cellToString(raw).trim();
    if (text.isEmpty) return null;

    final numVal = int.tryParse(text);
    if (numVal != null && numVal > 20000 && numVal < 90000) {
      return DateTime(1899, 12, 30).add(Duration(days: numVal));
    }

    final iso = DateTime.tryParse(text.replaceAll('/', '-'));
    if (iso != null) return iso;

    final dmy =
        RegExp(r'^(\d{1,2})[\/\-\.](\d{1,2})[\/\-\.](\d{4})$').firstMatch(text);
    if (dmy != null) {
      final p1 = int.parse(dmy.group(1)!);
      final p2 = int.parse(dmy.group(2)!);
      final year = int.parse(dmy.group(3)!);
      if (p1 > 12) {
        return DateTime(year, p2, p1);
      }
      if (p2 > 12) {
        return DateTime(year, p1, p2);
      }
      return DateTime(year, p2, p1);
    }

    return null;
  }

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
    var s = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (RegExp(r'[\u0600-\u06FF]').hasMatch(s)) {
      s = s
          .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
          .replaceAll('\u0640', '')
          .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
          .replaceAll('ى', 'ي')
          .replaceAll('ة', 'ه');
    }
    return s;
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
    final cleaned = _cleanNumberStr(valStr);
    final numVal = double.tryParse(cleaned);
    if (numVal == null || !numVal.isFinite || numVal < 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a positive number (found "$valStr").', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return numVal;
  }

  double? _readOptionalNonNegativeNumber(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null) return null;
    final cleaned = _cleanNumberStr(valStr);
    final numVal = double.tryParse(cleaned);
    if (numVal == null || !numVal.isFinite || numVal < 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a non-negative number (found "$valStr").', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return numVal;
  }

  static double? _parseFractionOrDecimal(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;

    // Check mixed fraction e.g. "1 1/2" or "2 1/4"
    final mixedFrac = RegExp(r'^(\d+)\s+(\d+)\/(\d+)$').firstMatch(s);
    if (mixedFrac != null) {
      final whole = double.tryParse(mixedFrac.group(1)!) ?? 0.0;
      final num = double.tryParse(mixedFrac.group(2)!) ?? 0.0;
      final den = double.tryParse(mixedFrac.group(3)!) ?? 1.0;
      if (den != 0) return whole + (num / den);
    }

    // Check simple fraction e.g. "1/2", "3/4", "1/4", "2/3"
    final simpleFrac = RegExp(r'^(\d+)\/(\d+)$').firstMatch(s);
    if (simpleFrac != null) {
      final num = double.tryParse(simpleFrac.group(1)!) ?? 0.0;
      final den = double.tryParse(simpleFrac.group(2)!) ?? 1.0;
      if (den != 0) return num / den;
    }

    // Convert comma decimal e.g. "0,25" -> "0.25"
    if (s.contains(',') && !s.contains('.')) {
      s = s.replaceAll(',', '.');
    }

    final cleaned = _cleanNumberStr(s);
    return double.tryParse(cleaned);
  }

  double? _readQuantityNumber(List<dynamic> row, int? index, int rowNum, String field, List<BulkImportIssue> issues) {
    if (index == null || index < 0 || index >= row.length) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field is required.', severity: BulkImportIssueSeverity.error));
      return null;
    }
    final rawCell = row[index];
    if (rawCell == null) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field is required.', severity: BulkImportIssueSeverity.error));
      return null;
    }

    if (rawCell is DoubleCellValue) return rawCell.value;
    if (rawCell is IntCellValue) return rawCell.value.toDouble();
    if (rawCell is num) return rawCell.toDouble();

    final valStr = _cellToString(rawCell).trim();
    if (valStr.isEmpty) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field is required.', severity: BulkImportIssueSeverity.error));
      return null;
    }

    final numVal = _parseFractionOrDecimal(valStr);
    if (numVal == null || !numVal.isFinite || numVal <= 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a positive number (found "$valStr"). Supports decimals (e.g. 0.25) and fractions (e.g. 1/2).', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return double.parse(numVal.toStringAsFixed(4));
  }

  static String _cleanStepText(String s) {
    var step = s.trim();
    step = step.replaceFirst(RegExp(r'^(?:step\s*\d+[:.-]?|\d+[\.\)]|\#\d+[:.-]?)\s*', caseSensitive: false), '').trim();
    return step.isNotEmpty ? step : s.trim();
  }

  List<String> _parseRecipeSteps(List<dynamic> row, Map<String, int> headers) {
    final steps = <String>[];

    // 1. Check for individual step columns: step_1, step_2 ... step_50
    for (var s = 1; s <= 50; s++) {
      final idx = _resolveHeader(headers, [
        'step_$s',
        'step $s',
        'step$s',
        'instruction_$s',
        'instruction $s',
        'instruction$s',
        'method_$s',
        'method $s',
        'prep_step_$s',
        'prep_step $s',
      ]);
      if (idx != null && idx >= 0 && idx < row.length) {
        final text = _cellToString(row[idx]).trim();
        if (text.isNotEmpty) {
          steps.add(_cleanStepText(text));
        }
      }
    }

    if (steps.isNotEmpty) return steps;

    // 2. Delimited single-cell steps
    final singleCell = _readOptionalString(row, headers, [
      'instructions',
      'instruction',
      'steps',
      'step',
      'recipe_steps',
      'method',
      'directions',
      'preparation',
      'prep_steps',
    ]);

    if (singleCell == null || singleCell.trim().isEmpty) {
      return [];
    }

    final raw = singleCell.trim();

    // Check newline
    if (raw.contains('\n')) {
      return raw
          .split(RegExp(r'\r?\n'))
          .map((s) => _cleanStepText(s))
          .where((s) => s.isNotEmpty)
          .toList();
    }

    // Check pipe
    if (raw.contains('|')) {
      return raw
          .split('|')
          .map((s) => _cleanStepText(s))
          .where((s) => s.isNotEmpty)
          .toList();
    }

    // Check semicolon
    if (raw.contains(';') && raw.split(';').length > 1) {
      return raw
          .split(';')
          .map((s) => _cleanStepText(s))
          .where((s) => s.isNotEmpty)
          .toList();
    }

    // Check numbered list: 1. ... 2. ... or Step 1: ... Step 2: ...
    final numberedPattern = RegExp(r'(?:^|\s+)(?:Step\s*\d+[:.-]?|\d+[\.\)])\s+', caseSensitive: false);
    if (numberedPattern.hasMatch(raw)) {
      final parts = raw.split(numberedPattern).map((s) => _cleanStepText(s)).where((s) => s.isNotEmpty).toList();
      if (parts.length > 1) return parts;
    }

    return [_cleanStepText(raw)];
  }

  double _readOptionalYieldPercent(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers,
        ['yield_percent', 'yield', 'yield_pct', 'yield_%', 'usable_percent']);
    if (valStr == null) return 100.0;
    final cleaned = _cleanNumberStr(valStr);
    var numVal = double.tryParse(cleaned);
    if (numVal == null || !numVal.isFinite || numVal <= 0) {
      issues.add(BulkImportIssue(
        rowNumber: rowNum,
        field: 'yield_percent',
        message: 'Yield percent must be a positive number up to 100%. Defaulting to 100%.',
        severity: BulkImportIssueSeverity.warning,
      ));
      return 100.0;
    }
    if (numVal <= 1.0 && numVal > 0.0) {
      numVal = numVal * 100.0;
    }
    if (numVal > 100.0) {
      issues.add(BulkImportIssue(
        rowNumber: rowNum,
        field: 'yield_percent',
        message: 'Yield percent cannot exceed 100%. Clamped to 100%.',
        severity: BulkImportIssueSeverity.warning,
      ));
      return 100.0;
    }
    return double.parse(numVal.toStringAsFixed(2));
  }

  String? _readOptionalStorageTemp(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final raw = _readOptionalString(
        row, headers, ['storage_temp', 'temp', 'storage_temperature', 'temperature']);
    if (raw == null) return null;
    final norm = raw.trim().toLowerCase();
    if (_storageTempMap.containsKey(norm)) {
      return _storageTempMap[norm];
    }
    issues.add(BulkImportIssue(
      rowNumber: rowNum,
      field: 'storage_temp',
      message: 'Unknown storage temperature "$raw". Use: ambient, chilled, frozen, or dry.',
      severity: BulkImportIssueSeverity.warning,
    ));
    return 'ambient';
  }

  int? _readOptionalNonNegativeInt(
    List<dynamic> row,
    Map<String, int> headers,
    List<String> candidates,
    int rowNum,
    String field,
    List<BulkImportIssue> issues,
  ) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null || valStr.trim().isEmpty) return null;
    final cleaned = _cleanNumberStr(valStr);
    final numVal = double.tryParse(cleaned);
    if (numVal == null || !numVal.isFinite || numVal < 0) {
      issues.add(BulkImportIssue(
        rowNumber: rowNum,
        field: field,
        message: '$field must be a non-negative number (0 or greater). Found "$valStr".',
        severity: BulkImportIssueSeverity.error,
      ));
      return null;
    }
    return numVal.round();
  }

  int? _readOptionalPositiveInt(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null) return null;
    final cleaned = _cleanNumberStr(valStr);
    final intVal = int.tryParse(cleaned);
    if (intVal == null || intVal <= 0) {
      issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: '$field must be a positive integer (found "$valStr").', severity: BulkImportIssueSeverity.error));
      return null;
    }
    return intVal;
  }

  bool? _readOptionalBool(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, candidates)?.toLowerCase();
    if (valStr == null) return null;
    if (const ['true', 'yes', '1', 'active', 't', 'y'].contains(valStr)) return true;
    if (const ['false', 'no', '0', 'inactive', 'f', 'n'].contains(valStr)) return false;
    issues.add(BulkImportIssue(rowNumber: rowNum, field: field, message: 'Invalid boolean format for $field. Use yes/no or true/false.', severity: BulkImportIssueSeverity.warning));
    return null;
  }

  String _readOptionalCategory(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final cat = _readOptionalString(row, headers, ['category', 'cat', 'group', 'category_name']) ?? 'other';
    final norm = cat.trim().toLowerCase();
    if (_categoryMap.containsKey(norm)) {
      return _categoryMap[norm]!;
    }
    if (IngredientModel.categories.contains(norm)) {
      return norm;
    }
    issues.add(BulkImportIssue(rowNumber: rowNum, field: 'category', message: 'Unknown category "$cat". Defaulting to "other". Accepted: ${IngredientModel.categories.join(', ')}.', severity: BulkImportIssueSeverity.warning));
    return 'other';
  }

  String _readOptionalUnit(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final u = _readOptionalString(row, headers, ['unit', 'uom', 'unit_of_measure', 'measurement_unit']) ?? 'pieces';
    final norm = u.trim().toLowerCase();
    if (_unitMap.containsKey(norm)) {
      return _unitMap[norm]!;
    }
    if (IngredientModel.units.contains(norm)) {
      return norm;
    }
    issues.add(BulkImportIssue(rowNumber: rowNum, field: 'unit', message: 'Unknown unit "$u". Defaulting to "pieces". Accepted: ${IngredientModel.units.join(', ')}.', severity: BulkImportIssueSeverity.warning));
    return 'pieces';
  }

  DateTime? _readOptionalDate(List<dynamic> row, Map<String, int> headers, List<String> candidates, int rowNum, String field, List<BulkImportIssue> issues) {
    final idx = _resolveHeader(headers, candidates);
    if (idx == null || idx < 0 || idx >= row.length) return null;
    final rawVal = row[idx];
    if (rawVal == null) return null;
    final parsed = _parseDateFlexible(rawVal);
    if (parsed != null) return parsed;
    final strVal = _cellToString(rawVal).trim();
    if (strVal.isEmpty) return null;
    issues.add(BulkImportIssue(
      rowNumber: rowNum,
      field: field,
      message: 'Invalid date format "$strVal" for $field. Use YYYY-MM-DD or DD/MM/YYYY.',
      severity: BulkImportIssueSeverity.warning,
    ));
    return null;
  }

  List<String> _readCommaSeparatedStrings(List<dynamic> row, Map<String, int> headers, List<String> candidates) {
    final valStr = _readOptionalString(row, headers, candidates);
    if (valStr == null) return [];
    return valStr
        .split(RegExp(r'[,|;]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  List<String> _readAllergens(List<dynamic> row, Map<String, int> headers, int rowNum, List<BulkImportIssue> issues) {
    final valStr = _readOptionalString(row, headers, ['allergens', 'allergen_tags', 'allergy']);
    if (valStr == null) return [];
    return valStr.split(RegExp(r'[,|;]')).map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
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

  IngredientModel? find({
    required String name,
    required String sku,
    required String barcode,
    String? nameAr,
  }) {
    final normExact = BulkImportService.normalizeEntityName(name);
    final normAlpha = BulkImportImageUploader.normalizeName(name);
    final normSku = sku.trim().toLowerCase();
    final normBc = barcode.trim().toLowerCase();
    final normAr = (nameAr != null && nameAr.trim().isNotEmpty)
        ? BulkImportService.normalizeEntityName(nameAr)
        : '';

    for (final ing in _ingredients) {
      if (normExact.isNotEmpty &&
          BulkImportService.normalizeEntityName(ing.name) == normExact) {
        return ing;
      }
      if (normAlpha.isNotEmpty &&
          BulkImportImageUploader.normalizeName(ing.name) == normAlpha) {
        return ing;
      }
      final ingNameAr = (ing.nameAr ?? '').trim();
      if (normAr.isNotEmpty &&
          ingNameAr.isNotEmpty &&
          BulkImportService.normalizeEntityName(ingNameAr) == normAr) {
        return ing;
      }
      // Match by unique SKU (e.g. ING-0001) if not placeholder
      if (normSku.isNotEmpty &&
          normSku != '-' &&
          normSku != 'none' &&
          normSku != '0' &&
          ing.sku?.trim().toLowerCase() == normSku) {
        return ing;
      }
      // Match by barcode ONLY if names are compatible or existing name is empty
      if (normBc.isNotEmpty &&
          normBc != '-' &&
          normBc != '0' &&
          normBc != 'none' &&
          ing.barcode?.trim().toLowerCase() == normBc) {
        final existingExact = BulkImportService.normalizeEntityName(ing.name);
        if (existingExact.isEmpty ||
            existingExact == normExact ||
            BulkImportImageUploader.normalizeName(ing.name) == normAlpha) {
          return ing;
        }
      }
    }

    return null;
  }
}

class _RecipeLookup {
  final List<RecipeModel> _recipes;
  _RecipeLookup(this._recipes);

  RecipeModel? find({required String name, String? nameAr}) {
    final normExact = BulkImportService.normalizeEntityName(name);
    final normAlpha = BulkImportImageUploader.normalizeName(name);
    final normAr = (nameAr != null && nameAr.trim().isNotEmpty)
        ? BulkImportService.normalizeEntityName(nameAr)
        : '';

    for (final rec in _recipes) {
      if (normExact.isNotEmpty &&
          BulkImportService.normalizeEntityName(rec.name) == normExact) {
        return rec;
      }
      if (normAlpha.isNotEmpty &&
          BulkImportImageUploader.normalizeName(rec.name) == normAlpha) {
        return rec;
      }
      final recNameAr = (rec.nameAr ?? '').trim();
      if (normAr.isNotEmpty &&
          recNameAr.isNotEmpty &&
          BulkImportService.normalizeEntityName(recNameAr) == normAr) {
        return rec;
      }
    }
    return null;
  }
}

class _CategoryLookup {
  final List<Map<String, dynamic>> _categories;
  _CategoryLookup(this._categories);

  Map<String, dynamic>? find(String name, [String? nameAr]) {
    final norm = BulkImportService.normalizeEntityName(name);
    final normAr = (nameAr != null && nameAr.trim().isNotEmpty)
        ? BulkImportService.normalizeEntityName(nameAr)
        : '';
    for (final cat in _categories) {
      final cName = BulkImportService.normalizeEntityName(cat['name']?.toString() ?? '');
      final cNameAr = BulkImportService.normalizeEntityName(
        (cat['name_ar'] ?? cat['nameAr'])?.toString() ?? '',
      );
      if (norm.isNotEmpty && cName == norm) return cat;
      if (normAr.isNotEmpty && cNameAr.isNotEmpty && cNameAr == normAr) return cat;
    }
    return null;
  }

  void register(Map<String, dynamic> category) {
    _categories.add(category);
  }
}

class _MenuItemLookup {
  final List<Map<String, dynamic>> _menuItems;
  _MenuItemLookup(this._menuItems);

  Map<String, dynamic>? find({required String name, String? barcode, String? nameAr}) {
    final normExact = BulkImportService.normalizeEntityName(name);
    final normAlpha = BulkImportImageUploader.normalizeName(name);
    final normBarcode = barcode?.trim().toLowerCase();
    final normAr = (nameAr != null && nameAr.trim().isNotEmpty)
        ? BulkImportService.normalizeEntityName(nameAr)
        : '';

    for (final item in _menuItems) {
      final itemName = item['name']?.toString() ?? '';
      final itemBarcode = item['barcode']?.toString().trim().toLowerCase();
      final itemNameAr = (item['name_ar'] ?? item['nameAr'])?.toString() ?? '';

      // 1. Match by exact normalized name (preserves Arabic, accents, all Unicode)
      if (normExact.isNotEmpty &&
          BulkImportService.normalizeEntityName(itemName) == normExact) {
        return item;
      }
      // 2. Match by alphanumeric name (for English punctuation/spacing differences)
      if (normAlpha.isNotEmpty &&
          BulkImportImageUploader.normalizeName(itemName) == normAlpha) {
        return item;
      }
      // 3. Match by Arabic name if both provide it
      if (normAr.isNotEmpty &&
          itemNameAr.isNotEmpty &&
          BulkImportService.normalizeEntityName(itemNameAr) == normAr) {
        return item;
      }
      // 4. Match by Barcode ONLY if names are compatible or existing name is empty
      // Never match two distinctly different dishes just because of a shared or placeholder barcode!
      if (normBarcode != null &&
          normBarcode.isNotEmpty &&
          normBarcode != '-' &&
          normBarcode != '0' &&
          itemBarcode != null &&
          itemBarcode.isNotEmpty &&
          itemBarcode == normBarcode) {
        final existingExact = BulkImportService.normalizeEntityName(itemName);
        if (existingExact.isEmpty ||
            existingExact == normExact ||
            BulkImportImageUploader.normalizeName(itemName) == normAlpha) {
          return item;
        }
      }

    }
    return null;
  }

  void register(Map<String, dynamic> item) {
    _menuItems.add(item);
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
