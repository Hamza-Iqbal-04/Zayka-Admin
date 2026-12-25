import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/inventory/supplier.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../constants.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../utils/excel_sanitizer.dart';
import '../../utils/spreadsheet_security.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/inventory_barcode_scanner.dart';
import '../ingredients/recipe_service.dart';
import 'inventory_feature_guard.dart';

enum IngredientImportIssueSeverity { warning, error }

class IngredientImportIssue {
  final int rowNumber;
  final String field;
  final String message;
  final IngredientImportIssueSeverity severity;

  const IngredientImportIssue({
    required this.rowNumber,
    required this.field,
    required this.message,
    required this.severity,
  });

  bool get isError => severity == IngredientImportIssueSeverity.error;
}

class IngredientImportPickedFile {
  final String fileName;
  final Uint8List bytes;

  const IngredientImportPickedFile({
    required this.fileName,
    required this.bytes,
  });
}

class IngredientImportRowResult {
  final int rowNumber;
  final String name;
  final String action;
  final String? existingIngredientId;
  final List<IngredientImportIssue> issues;
  final Object? _draft;

  const IngredientImportRowResult({
    required this.rowNumber,
    required this.name,
    required this.action,
    required this.existingIngredientId,
    required this.issues,
    Object? draft,
  }) : _draft = draft;

  bool get hasBlockingErrors => issues.any((issue) => issue.isError);
  bool get hasWarnings =>
      issues.any((issue) => !issue.isError && issue.message.trim().isNotEmpty);
  bool get canCommit => !hasBlockingErrors && _draft != null;
}

class IngredientImportPreview {
  final String branchId;
  final String fileName;
  final int totalRows;
  final List<IngredientImportRowResult> rows;

  const IngredientImportPreview({
    required this.branchId,
    required this.fileName,
    required this.totalRows,
    required this.rows,
  });

  Iterable<IngredientImportIssue> get issues =>
      rows.expand((row) => row.issues);
  int get validRows => rows.where((row) => row.canCommit).length;
  int get errorRows => rows.where((row) => row.hasBlockingErrors).length;
  int get warningRows => rows.where((row) => row.hasWarnings).length;
  int get createCount =>
      rows.where((row) => row.canCommit && row.action == 'create').length;
  int get updateCount =>
      rows.where((row) => row.canCommit && row.action == 'update').length;
  int get skippedCount => totalRows - rows.length;
  bool get canCommit => validRows > 0 && errorRows == 0;
}

class IngredientImportCommitResult {
  final int createdCount;
  final int updatedCount;
  final int skippedCount;
  final int failedCount;
  final List<String> warnings;

  const IngredientImportCommitResult({
    required this.createdCount,
    required this.updatedCount,
    required this.skippedCount,
    required this.failedCount,
    this.warnings = const [],
  });
}

class IngredientImportResult {
  final int createdCount;
  final int updatedCount;
  final int skippedCount;
  final List<String> warnings;

  const IngredientImportResult({
    required this.createdCount,
    required this.updatedCount,
    required this.skippedCount,
    this.warnings = const [],
  });
}

typedef IngredientImportExistingLoader = Future<List<IngredientModel>> Function(
  String branchId,
);
typedef IngredientImportSupplierLoader = Future<List<Supplier>> Function();

class ExcelImportService {
  ExcelImportService({
    FirebaseFirestore? firestore,
    bool enforceFeatureGuard = true,
    bool enforceOnline = true,
    IngredientImportExistingLoader? existingIngredientsLoader,
    IngredientImportSupplierLoader? suppliersLoader,
  })  : _db = firestore,
        _enforceFeatureGuard = enforceFeatureGuard,
        _enforceOnline = enforceOnline,
        _existingIngredientsLoader = existingIngredientsLoader,
        _suppliersLoader = suppliersLoader;

  static const int maxFileBytes = 5 * 1024 * 1024;
  static const int maxDataRows = 2500;

  final FirebaseFirestore? _db;
  final bool _enforceFeatureGuard;
  final bool _enforceOnline;
  final IngredientImportExistingLoader? _existingIngredientsLoader;
  final IngredientImportSupplierLoader? _suppliersLoader;

  FirebaseFirestore get _firestore => _db ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _firestore.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _suppliersCol =>
      _firestore.collection(AppConstants.collectionSuppliers);

  Future<IngredientImportResult?> pickAndImportFile(
    String branchId, {
    required void Function(String message) onProgress,
  }) async {
    final picked = await pickIngredientImportFile();
    if (picked == null) return null;
    final preview = await previewIngredientImport(
      file: picked,
      branchId: branchId,
      onProgress: onProgress,
    );
    if (!preview.canCommit) {
      throw const FormatException(
        'Fix the highlighted ingredient import errors before importing.',
      );
    }
    final result = await commitIngredientImport(
      preview,
      onProgress: onProgress,
    );
    return IngredientImportResult(
      createdCount: result.createdCount,
      updatedCount: result.updatedCount,
      skippedCount: result.skippedCount + result.failedCount,
      warnings: result.warnings,
    );
  }

  Future<Uint8List> buildSampleWorkbookBytes() async {
    final excel = Excel.createExcel();
    final defaultSheet = excel.getDefaultSheet();
    if (defaultSheet != null) {
      excel.rename(defaultSheet, 'Instructions');
    }

    final instructions = excel['Instructions'];
    instructions.appendRow([TextCellValue('Ingredient Bulk Upload Guide')]);
    instructions.appendRow([TextCellValue('')]);
    instructions.appendRow([
      TextCellValue('1. Fill the Ingredients Template sheet.'),
    ]);
    instructions.appendRow([
      TextCellValue('2. Required columns: name, cost_per_unit.'),
    ]);
    instructions.appendRow([
      TextCellValue('3. stock sets current stock for the selected branch.'),
    ]);
    instructions.appendRow([
      TextCellValue('4. Leave optional cells blank to keep existing values.'),
    ]);
    instructions.appendRow([
      TextCellValue(
        '5. For perishable stock, provide shelf_life_days or expiry_date.',
      ),
    ]);

    final template = excel['Ingredients Template'];
    template.appendRow(_sampleHeader.map(TextCellValue.new).toList());
    template.appendRow(
      [
        'Tomato',
        '4.50',
        'produce',
        'kg',
        'ING-001',
        '1234567890123',
        '12',
        '4',
        '20',
        'yes',
        '3',
        '',
        '',
        'Fresh Foods',
        'active',
      ].map(TextCellValue.new).toList(),
    );
    template.appendRow(
      [
        'Milk',
        '6.00',
        'dairy',
        'L',
        'ING-002',
        '2234567890123',
        '8',
        '2',
        '10',
        'true',
        '',
        '2026-06-30',
        'dairy',
        'Fresh Foods',
        'true',
      ].map(TextCellValue.new).toList(),
    );

    final accepted = excel['Accepted Values'];
    accepted.appendRow([TextCellValue('Field'), TextCellValue('Values')]);
    accepted.appendRow([
      TextCellValue('category'),
      TextCellValue(IngredientModel.categories.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('unit'),
      TextCellValue(IngredientModel.units.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('allergens'),
      TextCellValue(IngredientModel.allergens.join(', ')),
    ]);
    accepted.appendRow([
      TextCellValue('booleans'),
      TextCellValue('true/false, yes/no, active/inactive, 1/0'),
    ]);
    accepted.appendRow([
      TextCellValue('date'),
      TextCellValue('YYYY-MM-DD or DD/MM/YYYY'),
    ]);

    final bytes = excel.encode();
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Unable to generate sample workbook.');
    }
    return Uint8List.fromList(bytes);
  }

  Future<IngredientImportPickedFile?> pickIngredientImportFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['csv', 'xlsx', 'xls'],
      allowMultiple: false,
      withData: true,
    );

    if (result == null || result.files.isEmpty) {
      return null;
    }

    final file = result.files.single;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Unable to read the selected file.');
    }
    if (bytes.length > maxFileBytes) {
      throw const FormatException(
        'The selected file is too large. Please keep ingredient imports under 5 MB.',
      );
    }
    return IngredientImportPickedFile(
      fileName: file.name,
      bytes: Uint8List.fromList(bytes),
    );
  }

  Future<IngredientImportPreview> previewIngredientImport({
    required IngredientImportPickedFile file,
    required String branchId,
    required void Function(String message) onProgress,
  }) async {
    _requireSingleBranch(branchId);
    await _requireIngredientImportFeature('previewing ingredient import');
    await _requireOnline('preview ingredient import');

    onProgress('Reading ${file.fileName}');
    final rows = _parseRows(file.fileName, file.bytes);
    if (rows.length < 2) {
      throw const FormatException(
        'The selected file does not contain any ingredient rows.',
      );
    }

    final dataRowCount = rows.skip(1).where((row) => !_isRowEmpty(row)).length;
    if (dataRowCount > maxDataRows) {
      throw FormatException(
        'This file has $dataRowCount data rows. Please import at most $maxDataRows rows at a time.',
      );
    }

    final headerMap = _buildHeaderMap(rows.first);
    final headerValidationIssues = _validateHeaders(headerMap);
    if (headerValidationIssues.isNotEmpty) {
      return IngredientImportPreview(
        branchId: branchId.trim(),
        fileName: file.fileName,
        totalRows: dataRowCount,
        rows: [
          IngredientImportRowResult(
            rowNumber: 1,
            name: 'Header row',
            action: 'blocked',
            existingIngredientId: null,
            issues: headerValidationIssues,
          ),
        ],
      );
    }

    onProgress('Loading existing ingredients and suppliers');
    final existingIngredients = await _fetchExistingIngredients(branchId);
    final existingSuppliers = await _fetchSuppliers();
    final ingredientLookup = _IngredientLookup(existingIngredients);
    final supplierLookup = _SupplierLookup(existingSuppliers);

    final seenSku = <String, int>{};
    final seenBarcode = <String, int>{};
    final seenName = <String, int>{};
    final results = <IngredientImportRowResult>[];

    for (var rowIndex = 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      if (_isRowEmpty(row)) continue;

      final rowNumber = rowIndex + 1;
      final parsed = _parseIngredientRow(
        row,
        rowNumber: rowNumber,
        headers: headerMap,
        branchId: branchId,
        ingredientLookup: ingredientLookup,
        supplierLookup: supplierLookup,
        seenSku: seenSku,
        seenBarcode: seenBarcode,
        seenName: seenName,
      );
      results.add(parsed);
    }

    return IngredientImportPreview(
      branchId: branchId.trim(),
      fileName: file.fileName,
      totalRows: dataRowCount,
      rows: results,
    );
  }

  Future<IngredientImportCommitResult> commitIngredientImport(
    IngredientImportPreview preview, {
    required void Function(String message) onProgress,
  }) async {
    _requireSingleBranch(preview.branchId);
    await _requireIngredientImportFeature('importing ingredients');
    await _requireOnline('import ingredients');

    if (!preview.canCommit) {
      throw const FormatException(
        'Fix ingredient import errors before confirming import.',
      );
    }

    onProgress('Refreshing latest ingredient matches');
    final latestIngredients = await _fetchExistingIngredients(preview.branchId);
    final latestLookup = _IngredientLookup(latestIngredients);

    var createdCount = 0;
    var updatedCount = 0;
    var skippedCount = 0;
    var failedCount = 0;
    final warnings = <String>[];
    var batch = _firestore.batch();
    final batchRows = <int>[];
    var pendingWrites = 0;

    Future<void> commitBatch() async {
      if (pendingWrites == 0) return;
      try {
        await batch.commit();
      } catch (error) {
        failedCount += batchRows.length;
        warnings.add(
          'Rows ${batchRows.first}-${batchRows.last} could not be saved. Please retry those rows.',
        );
      }
      batch = _firestore.batch();
      batchRows.clear();
      pendingWrites = 0;
    }

    final committableRows = preview.rows.where((row) => row.canCommit).toList();
    for (var index = 0; index < committableRows.length; index++) {
      final row = committableRows[index];
      final draft = row._draft! as _IngredientImportDraft;
      onProgress('Saving ingredient ${index + 1} of ${committableRows.length}');

      final latest = latestLookup.find(
        name: draft.name,
        sku: draft.sku ?? '',
        barcode: draft.barcode ?? '',
      );

      if (latest != null) {
        final updated = _buildUpdatedIngredient(
          latest,
          draft,
          branchId: preview.branchId,
        );
        batch.update(_ingredientsCol.doc(latest.id), updated.toFirestore());
        latestLookup.register(updated);
        updatedCount++;
      } else {
        final docRef = _ingredientsCol.doc();
        final created = _buildNewIngredient(
          docRef.id,
          draft,
          branchId: preview.branchId,
        );
        batch.set(docRef, created.toFirestore());
        latestLookup.register(created);
        createdCount++;
      }

      pendingWrites++;
      batchRows.add(row.rowNumber);
      if (pendingWrites >= 400) {
        await commitBatch();
      }
    }

    await commitBatch();

    if (createdCount > 0 || updatedCount > 0) {
      unawaited(
        RecipeService()
            .recalculateCosts(branchIds: [preview.branchId])
            .catchError((e) {
          debugPrint('⚠️ [ExcelImport] Recipe cost recalculation failed: $e');
          return 0;
        }),
      );
    }

    skippedCount = preview.rows.length - committableRows.length;
    return IngredientImportCommitResult(
      createdCount: createdCount,
      updatedCount: updatedCount,
      skippedCount: skippedCount,
      failedCount: failedCount,
      warnings: [
        ...preview.issues
            .where((issue) => !issue.isError)
            .map((issue) => 'Row ${issue.rowNumber}: ${issue.message}'),
        ...warnings,
      ],
    );
  }

  Future<void> downloadValidationErrors(IngredientImportPreview preview) async {
    final rows = <List<String>>[
      ['row', 'severity', 'field', 'message'],
      ...preview.issues.map(
        (issue) => [
          issue.rowNumber.toString(),
          SpreadsheetSecurity.sanitizeCell(issue.severity.name),
          SpreadsheetSecurity.sanitizeCell(issue.field),
          SpreadsheetSecurity.sanitizeCell(issue.message),
        ],
      ),
    ];
    final csv = const ListToCsvConverter().convert(rows);
    await FileSaver.instance.saveFile(
      name: 'ingredient_import_errors',
      bytes: Uint8List.fromList(utf8.encode(csv)),
      fileExtension: 'csv',
      mimeType: MimeType.csv,
    );
  }

  Future<void> _requireIngredientImportFeature(String action) async {
    if (!_enforceFeatureGuard) return;
    await InventoryFeatureGuard.requireRouteKey(
      'ingredient_import',
      action: action,
    );
  }

  Future<void> _requireOnline(String action) async {
    if (!_enforceOnline) return;
    await ConnectionUtils.requireOnline(action: action);
  }

  void _requireSingleBranch(String branchId) {
    if (branchId.trim().isEmpty) {
      throw const FormatException('Select one branch before importing.');
    }
  }

  List<IngredientImportIssue> _validateHeaders(Map<String, int> headerMap) {
    final issues = <IngredientImportIssue>[];
    if (_resolveHeader(headerMap, const ['name']) == null) {
      issues.add(const IngredientImportIssue(
        rowNumber: 1,
        field: 'name',
        message: 'Missing required header `name`.',
        severity: IngredientImportIssueSeverity.error,
      ));
    }
    if (_resolveHeader(headerMap, const ['cost_per_unit', 'cost']) == null) {
      issues.add(const IngredientImportIssue(
        rowNumber: 1,
        field: 'cost_per_unit',
        message: 'Missing required header `cost_per_unit`.',
        severity: IngredientImportIssueSeverity.error,
      ));
    }
    return issues;
  }

  IngredientImportRowResult _parseIngredientRow(
    List<dynamic> row, {
    required int rowNumber,
    required Map<String, int> headers,
    required String branchId,
    required _IngredientLookup ingredientLookup,
    required _SupplierLookup supplierLookup,
    required Map<String, int> seenSku,
    required Map<String, int> seenBarcode,
    required Map<String, int> seenName,
  }) {
    final issues = <IngredientImportIssue>[];
    final name = _readString(row, _resolveHeader(headers, const ['name']));
    final normalizedName = _normalizeIdentity(name);
    if (name.isEmpty) {
      issues.add(_error(rowNumber, 'name', 'Ingredient name is required.'));
    } else if (name.length > AppConstants.maxNameLength) {
      issues.add(_error(
        rowNumber,
        'name',
        'Ingredient name is too long. Keep it under ${AppConstants.maxNameLength} characters.',
      ));
    } else {
      _recordDuplicate(
        seenName,
        normalizedName,
        rowNumber,
        'name',
        issues,
      );
    }

    final cost = _readRequiredNumber(
      row,
      _resolveHeader(headers, const ['cost_per_unit', 'cost']),
      rowNumber,
      'cost_per_unit',
      issues,
    );
    final category = _readOptionalCategory(row, headers, rowNumber, issues);
    final unit = _readOptionalUnit(row, headers, rowNumber, issues);
    final sku = _readOptionalString(row, headers, const ['sku']);
    if (sku != null) {
      _recordDuplicate(
        seenSku,
        _normalizeIdentity(sku),
        rowNumber,
        'sku',
        issues,
      );
    }
    final rawBarcode = _readOptionalString(row, headers, const ['barcode']);
    String? barcode;
    if (rawBarcode != null) {
      barcode = InventoryBarcodeInput.normalizeAndValidate(rawBarcode);
      if (barcode == null) {
        issues.add(_error(
          rowNumber,
          'barcode',
          'Barcode contains unsupported characters or is too short.',
        ));
      } else {
        _recordDuplicate(
          seenBarcode,
          _normalizeIdentity(barcode),
          rowNumber,
          'barcode',
          issues,
        );
      }
    }

    final stock = _readOptionalNonNegativeNumber(
      row,
      headers,
      const ['stock', 'current_stock'],
      rowNumber,
      'stock',
      issues,
    );
    final minStock = _readOptionalNonNegativeNumber(
      row,
      headers,
      const ['min_stock', 'min_threshold', 'minimum_stock'],
      rowNumber,
      'min_stock',
      issues,
    );
    final parLevel = _readOptionalNonNegativeNumber(
      row,
      headers,
      const ['par_level', 'par'],
      rowNumber,
      'par_level',
      issues,
    );
    final isPerishable = _readOptionalBool(
      row,
      headers,
      const ['is_perishable', 'perishable'],
      rowNumber,
      'is_perishable',
      issues,
    );
    final shelfLifeDays = _readOptionalPositiveInt(
      row,
      headers,
      const ['shelf_life_days', 'shelf_life'],
      rowNumber,
      'shelf_life_days',
      issues,
    );
    final expiryDate = _readOptionalDate(
      row,
      headers,
      const ['expiry_date', 'expiry'],
      rowNumber,
      'expiry_date',
      issues,
    );
    final allergenTags = _readAllergens(row, headers, rowNumber, issues);
    final supplierIds = _readSuppliers(
      row,
      headers,
      rowNumber,
      issues,
      supplierLookup,
    );
    final isActive = _readOptionalBool(
      row,
      headers,
      const ['is_active', 'active', 'status'],
      rowNumber,
      'is_active',
      issues,
    );

    final existing = ingredientLookup.find(
      name: name,
      sku: sku ?? '',
      barcode: barcode ?? '',
    );
    final effectivePerishable = isPerishable ?? existing?.isPerishable ?? false;
    final effectiveShelfLife = shelfLifeDays ?? existing?.shelfLifeDays;
    final effectiveExpiry = expiryDate ?? existing?.expiryDate;
    if (effectivePerishable &&
        stock != null &&
        stock > 0 &&
        (effectiveShelfLife == null || effectiveShelfLife <= 0) &&
        effectiveExpiry == null) {
      issues.add(_error(
        rowNumber,
        'shelf_life_days',
        'Perishable stock needs shelf_life_days or expiry_date.',
      ));
    }

    final hasErrors = issues.any((issue) => issue.isError);
    final draft = hasErrors
        ? null
        : _IngredientImportDraft(
            name: name,
            costPerUnit: cost!,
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
          );

    final action = hasErrors
        ? 'blocked'
        : existing == null
            ? 'create'
            : 'update';

    return IngredientImportRowResult(
      rowNumber: rowNumber,
      name: name.isEmpty ? 'Row $rowNumber' : name,
      action: action,
      existingIngredientId: existing?.id,
      issues: issues,
      draft: draft,
    );
  }

  Future<List<IngredientModel>> _fetchExistingIngredients(
      String branchId) async {
    final loader = _existingIngredientsLoader;
    if (loader != null) {
      return loader(branchId);
    }
    final snapshot = await _ingredientsCol
        .where('branchIds', arrayContains: branchId.trim())
        .get();
    return snapshot.docs.map(IngredientModel.fromFirestore).toList();
  }

  Future<List<Supplier>> _fetchSuppliers() async {
    final loader = _suppliersLoader;
    if (loader != null) {
      return loader();
    }
    final snapshot = await _suppliersCol.limit(5000).get();
    return snapshot.docs
        .map((doc) => Supplier.fromMap(doc.id, doc.data()))
        .toList();
  }

  List<List<dynamic>> _parseRows(String fileName, List<int> bytes) {
    final extension = fileName.split('.').last.toLowerCase();
    if (extension == 'csv') {
      final text = utf8.decode(bytes, allowMalformed: true).replaceFirst(
            '\u{feff}',
            '',
          );
      final eol = text.contains('\r\n')
          ? '\r\n'
          : text.contains('\n')
              ? '\n'
              : text.contains('\r')
                  ? '\r'
                  : '\r\n';
      return CsvToListConverter(
        eol: eol,
        shouldParseNumbers: false,
      ).convert(text);
    }

    if (extension != 'xlsx' && extension != 'xls') {
      throw const FormatException(
        'Unsupported file type. Use CSV, XLSX, or XLS.',
      );
    }

    final excel = ExcelSanitizer.decode(bytes);
    if (excel.tables.isEmpty) {
      throw const FormatException('The selected spreadsheet is empty.');
    }

    final table = excel.tables.values.first;
    return table.rows
        .map((row) => row.map((cell) => cell?.value).toList())
        .toList();
  }

  Map<String, int> _buildHeaderMap(List<dynamic> headerRow) {
    final map = <String, int>{};
    for (var index = 0; index < headerRow.length; index++) {
      final key = _normalizeHeader(_cellToString(headerRow[index]));
      if (key.isNotEmpty) {
        map.putIfAbsent(key, () => index);
      }
    }
    return map;
  }

  int? _resolveHeader(Map<String, int> headerMap, List<String> candidates) {
    for (final candidate in candidates) {
      final key = _normalizeHeader(candidate);
      if (headerMap.containsKey(key)) {
        return headerMap[key];
      }
    }
    return null;
  }

  String _normalizeHeader(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
  }

  bool _isRowEmpty(List<dynamic> row) {
    for (final value in row) {
      if (_cellToString(value).trim().isNotEmpty) {
        return false;
      }
    }
    return true;
  }

  String _readString(List<dynamic> row, int? index) {
    if (index == null || index >= row.length) {
      return '';
    }
    return _cellToString(row[index]).trim();
  }

  String? _readOptionalString(
    List<dynamic> row,
    Map<String, int> headers,
    List<String> names,
  ) {
    final value = _readString(row, _resolveHeader(headers, names));
    return value.isEmpty ? null : value;
  }

  double? _readRequiredNumber(
    List<dynamic> row,
    int? index,
    int rowNumber,
    String field,
    List<IngredientImportIssue> issues,
  ) {
    final value = _readNumber(row, index);
    if (!value.hasValue) {
      issues.add(_error(rowNumber, field, '$field is required.'));
      return null;
    }
    if (value.invalid || value.value == null || value.value! < 0) {
      issues.add(_error(rowNumber, field, '$field must be a positive number.'));
      return null;
    }
    return value.value;
  }

  double? _readOptionalNonNegativeNumber(
    List<dynamic> row,
    Map<String, int> headers,
    List<String> names,
    int rowNumber,
    String field,
    List<IngredientImportIssue> issues,
  ) {
    final value = _readNumber(row, _resolveHeader(headers, names));
    if (!value.hasValue && !value.invalid) return null;
    if (value.invalid || value.value == null || value.value! < 0) {
      issues.add(_error(rowNumber, field, '$field must be zero or higher.'));
      return null;
    }
    return value.value;
  }

  _ParsedDouble _readNumber(List<dynamic> row, int? index) {
    if (index == null || index >= row.length) return const _ParsedDouble();
    final raw = row[index];
    if (raw == null) return const _ParsedDouble();
    if (raw is IntCellValue) {
      return _ParsedDouble(value: raw.value.toDouble(), hasValue: true);
    }
    if (raw is DoubleCellValue) {
      return _ParsedDouble(value: raw.value, hasValue: true);
    }
    if (raw is num) {
      return _ParsedDouble(value: raw.toDouble(), hasValue: true);
    }
    final text = _cellToString(raw).trim();
    if (text.isEmpty) return const _ParsedDouble();
    final cleaned =
        text.replaceAll(',', '').replaceAll(RegExp(r'[^0-9.\-]'), '');
    final parsed = double.tryParse(cleaned);
    if (parsed == null || !parsed.isFinite) {
      return const _ParsedDouble(invalid: true, hasValue: true);
    }
    return _ParsedDouble(value: parsed, hasValue: true);
  }

  String? _readOptionalCategory(
    List<dynamic> row,
    Map<String, int> headers,
    int rowNumber,
    List<IngredientImportIssue> issues,
  ) {
    final raw = _readOptionalString(row, headers, const ['category']);
    if (raw == null) return null;
    final normalized = raw
        .trim()
        .toLowerCase()
        .replaceAll('&', 'and')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    if (IngredientModel.categories.contains(normalized)) return normalized;
    issues.add(_error(
      rowNumber,
      'category',
      'Unsupported category "$raw". Use one of: ${IngredientModel.categories.join(', ')}.',
    ));
    return null;
  }

  String? _readOptionalUnit(
    List<dynamic> row,
    Map<String, int> headers,
    int rowNumber,
    List<IngredientImportIssue> issues,
  ) {
    final raw = _readOptionalString(row, headers, const ['unit']);
    if (raw == null) return null;
    const unitMap = <String, String>{
      'kg': 'kg',
      'g': 'g',
      'l': 'L',
      'liter': 'L',
      'litre': 'L',
      'ml': 'mL',
      'piece': 'pieces',
      'pieces': 'pieces',
      'pcs': 'pieces',
      'dozen': 'dozen',
      'bunch': 'bunch',
    };
    final canonical = unitMap[raw.trim().toLowerCase()];
    if (canonical != null && IngredientModel.units.contains(canonical)) {
      return canonical;
    }
    issues.add(_error(
      rowNumber,
      'unit',
      'Unsupported unit "$raw". Use one of: ${IngredientModel.units.join(', ')}.',
    ));
    return null;
  }

  bool? _readOptionalBool(
    List<dynamic> row,
    Map<String, int> headers,
    List<String> names,
    int rowNumber,
    String field,
    List<IngredientImportIssue> issues,
  ) {
    final raw = _readOptionalString(row, headers, names);
    if (raw == null) return null;
    switch (raw.trim().toLowerCase()) {
      case 'true':
      case 'yes':
      case 'y':
      case '1':
      case 'active':
        return true;
      case 'false':
      case 'no':
      case 'n':
      case '0':
      case 'inactive':
        return false;
    }
    issues.add(_error(
      rowNumber,
      field,
      'Use true/false, yes/no, active/inactive, or 1/0.',
    ));
    return null;
  }

  int? _readOptionalPositiveInt(
    List<dynamic> row,
    Map<String, int> headers,
    List<String> names,
    int rowNumber,
    String field,
    List<IngredientImportIssue> issues,
  ) {
    final value = _readNumber(row, _resolveHeader(headers, names));
    if (!value.hasValue && !value.invalid) return null;
    if (value.invalid ||
        value.value == null ||
        value.value! <= 0 ||
        value.value! % 1 != 0) {
      issues.add(_error(
          rowNumber, field, '$field must be a whole number above zero.'));
      return null;
    }
    return value.value!.toInt();
  }

  DateTime? _readOptionalDate(
    List<dynamic> row,
    Map<String, int> headers,
    List<String> names,
    int rowNumber,
    String field,
    List<IngredientImportIssue> issues,
  ) {
    final index = _resolveHeader(headers, names);
    if (index == null || index >= row.length) return null;
    final raw = row[index];
    if (raw == null || _cellToString(raw).trim().isEmpty) return null;
    final parsed = _parseDate(raw);
    if (parsed == null) {
      issues.add(_error(
        rowNumber,
        field,
        'Use date format YYYY-MM-DD or DD/MM/YYYY.',
      ));
    }
    return parsed;
  }

  List<String>? _readAllergens(
    List<dynamic> row,
    Map<String, int> headers,
    int rowNumber,
    List<IngredientImportIssue> issues,
  ) {
    final raw =
        _readOptionalString(row, headers, const ['allergens', 'allergen_tags']);
    if (raw == null) return null;
    final result = <String>[];
    for (final token in _splitMultiValue(raw)) {
      final normalized = token
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'_+'), '_')
          .replaceAll(RegExp(r'^_|_$'), '');
      if (IngredientModel.allergens.contains(normalized)) {
        result.add(normalized);
      } else {
        issues.add(_warning(
          rowNumber,
          'allergens',
          'Unknown allergen "$token" was ignored.',
        ));
      }
    }
    return result.toSet().toList();
  }

  List<String>? _readSuppliers(
    List<dynamic> row,
    Map<String, int> headers,
    int rowNumber,
    List<IngredientImportIssue> issues,
    _SupplierLookup supplierLookup,
  ) {
    final raw = _readOptionalString(
        row, headers, const ['supplier_names', 'suppliers']);
    if (raw == null) return null;
    final result = <String>[];
    for (final name in _splitMultiValue(raw)) {
      final supplier = supplierLookup.find(name);
      if (supplier == null) {
        issues.add(_warning(
          rowNumber,
          'supplier_names',
          'Supplier "$name" was not found and was ignored.',
        ));
      } else {
        result.add(supplier.id);
      }
    }
    return result.toSet().toList();
  }

  List<String> _splitMultiValue(String raw) {
    return raw
        .split(RegExp(r'[,;|]'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
  }

  void _recordDuplicate(
    Map<String, int> seen,
    String value,
    int rowNumber,
    String field,
    List<IngredientImportIssue> issues,
  ) {
    if (value.isEmpty) return;
    final existingRow = seen[value];
    if (existingRow != null) {
      issues.add(_error(
        rowNumber,
        field,
        'Duplicate $field also appears on row $existingRow.',
      ));
    } else {
      seen[value] = rowNumber;
    }
  }

  IngredientModel _buildUpdatedIngredient(
    IngredientModel existing,
    _IngredientImportDraft draft, {
    required String branchId,
  }) {
    final updatedStocks = Map<String, double>.from(existing.branchStocks);
    final updatedThresholds =
        Map<String, double>.from(existing.branchMinThresholds);
    final updatedParLevels = Map<String, double>.from(existing.branchParLevels);
    final branchExpiryBatches = _cloneBatches(existing.branchExpiryBatches);

    final effectiveUnit = draft.unit ?? existing.unit;
    final effectiveCost = draft.costPerUnit;
    final effectivePerishable = draft.isPerishable ?? existing.isPerishable;
    final effectiveShelfLife = draft.shelfLifeDays ?? existing.shelfLifeDays;
    final effectiveExpiry = draft.expiryDate ?? existing.expiryDate;

    if (draft.stock != null) {
      final previousStock = existing.getStock(branchId);
      updatedStocks[branchId] = draft.stock!;
      if (effectivePerishable) {
        final currentBatches = branchExpiryBatches[branchId] ?? const [];
        final delta = draft.stock! - previousStock;
        if (delta > 0.0001) {
          final mutation = PerishableBatchUtils.addBatch(
            currentBatches,
            quantity: delta,
            branchId: branchId,
            unit: effectiveUnit,
            costPerUnit: effectiveCost,
            receivedAt: TimeUtils.nowQatar(),
            sourceType: 'ingredient_bulk_import',
            sourceId: existing.id,
            expiryDate: effectiveExpiry,
            shelfLifeDaysSnapshot: effectiveShelfLife,
          );
          branchExpiryBatches[branchId] = mutation.batches;
        }
      } else {
        branchExpiryBatches.remove(branchId);
      }
    }

    if (draft.minStock != null) {
      updatedThresholds[branchId] = draft.minStock!;
    }
    if (draft.parLevel != null) {
      updatedParLevels[branchId] = draft.parLevel!;
    }

    return existing.copyWith(
      branchIds: {...existing.branchIds, branchId}.toList(),
      name: draft.name,
      category: draft.category ?? existing.category,
      unit: effectiveUnit,
      costPerUnit: effectiveCost,
      branchStocks: updatedStocks,
      branchMinThresholds: updatedThresholds,
      branchParLevels: updatedParLevels,
      branchExpiryBatches: branchExpiryBatches,
      supplierIds: draft.supplierIds == null
          ? existing.supplierIds
          : {...existing.supplierIds, ...draft.supplierIds!}.toList(),
      allergenTags: draft.allergenTags ?? existing.allergenTags,
      isPerishable: effectivePerishable,
      shelfLifeDays: effectiveShelfLife,
      expiryDate: effectiveExpiry,
      sku: draft.sku ?? existing.sku,
      barcode: draft.barcode ?? existing.barcode,
      isActive: draft.isActive ?? existing.isActive,
      updatedAt: DateTime.now(),
    );
  }

  IngredientModel _buildNewIngredient(
    String id,
    _IngredientImportDraft draft, {
    required String branchId,
  }) {
    final now = DateTime.now();
    final branchStocks = <String, double>{
      branchId: draft.stock ?? 0,
    };
    final branchExpiryBatches = <String, List<Map<String, dynamic>>>{};
    final isPerishable = draft.isPerishable ?? false;
    if (isPerishable && (draft.stock ?? 0) > 0) {
      final mutation = PerishableBatchUtils.addBatch(
        const [],
        quantity: draft.stock!,
        branchId: branchId,
        unit: draft.unit ?? IngredientModel.units.first,
        costPerUnit: draft.costPerUnit,
        receivedAt: TimeUtils.nowQatar(),
        sourceType: 'ingredient_bulk_import',
        sourceId: id,
        expiryDate: draft.expiryDate,
        shelfLifeDaysSnapshot: draft.shelfLifeDays,
      );
      branchExpiryBatches[branchId] = mutation.batches;
    }

    return IngredientModel(
      id: id,
      branchIds: [branchId],
      name: draft.name,
      category: draft.category ?? IngredientModel.categories.first,
      unit: draft.unit ?? IngredientModel.units.first,
      costPerUnit: draft.costPerUnit,
      branchStocks: branchStocks,
      branchMinThresholds: {branchId: draft.minStock ?? 0},
      branchParLevels:
          draft.parLevel == null ? const {} : {branchId: draft.parLevel!},
      branchExpiryBatches: branchExpiryBatches,
      supplierIds: draft.supplierIds ?? const [],
      allergenTags: draft.allergenTags ?? const [],
      isPerishable: isPerishable,
      shelfLifeDays: draft.shelfLifeDays,
      expiryDate: draft.expiryDate,
      sku: draft.sku,
      barcode: draft.barcode,
      isActive: draft.isActive ?? true,
      createdAt: now,
      updatedAt: now,
    );
  }

  Map<String, List<Map<String, dynamic>>> _cloneBatches(
    Map<String, List<Map<String, dynamic>>> source,
  ) {
    return {
      for (final entry in source.entries)
        entry.key: entry.value
            .map((batch) => Map<String, dynamic>.from(batch))
            .toList(),
    };
  }

  DateTime? _parseDate(dynamic raw) {
    if (raw is DateCellValue) return raw.asDateTimeLocal();
    if (raw is DateTime) return raw;
    if (raw is num && raw > 20000 && raw < 90000) {
      return DateTime(1899, 12, 30).add(Duration(days: raw.floor()));
    }
    final text = _cellToString(raw).trim();
    if (text.isEmpty) return null;
    final iso = DateTime.tryParse(text);
    if (iso != null) return iso;
    final slash = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(text);
    if (slash != null) {
      final day = int.tryParse(slash.group(1)!);
      final month = int.tryParse(slash.group(2)!);
      final year = int.tryParse(slash.group(3)!);
      if (day != null && month != null && year != null) {
        return DateTime(year, month, day);
      }
    }
    return null;
  }

  String _cellToString(dynamic value) {
    if (value == null) return '';
    if (value is TextCellValue) return value.value.text ?? '';
    if (value is IntCellValue) return value.value.toString();
    if (value is DoubleCellValue) return value.value.toString();
    if (value is BoolCellValue) return value.value.toString();
    if (value is DateCellValue) {
      return value.asDateTimeLocal().toIso8601String();
    }
    return value.toString();
  }

  IngredientImportIssue _error(int row, String field, String message) {
    return IngredientImportIssue(
      rowNumber: row,
      field: field,
      message: message,
      severity: IngredientImportIssueSeverity.error,
    );
  }

  IngredientImportIssue _warning(int row, String field, String message) {
    return IngredientImportIssue(
      rowNumber: row,
      field: field,
      message: message,
      severity: IngredientImportIssueSeverity.warning,
    );
  }

  String _normalizeIdentity(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
}

const _sampleHeader = [
  'name',
  'cost_per_unit',
  'category',
  'unit',
  'sku',
  'barcode',
  'stock',
  'min_stock',
  'par_level',
  'is_perishable',
  'shelf_life_days',
  'expiry_date',
  'allergens',
  'supplier_names',
  'is_active',
];

class _ParsedDouble {
  const _ParsedDouble({
    this.value,
    this.hasValue = false,
    this.invalid = false,
  });

  final double? value;
  final bool hasValue;
  final bool invalid;
}

class _IngredientImportDraft {
  final String name;
  final double costPerUnit;
  final String? category;
  final String? unit;
  final String? sku;
  final String? barcode;
  final double? stock;
  final double? minStock;
  final double? parLevel;
  final bool? isPerishable;
  final int? shelfLifeDays;
  final DateTime? expiryDate;
  final List<String>? allergenTags;
  final List<String>? supplierIds;
  final bool? isActive;

  const _IngredientImportDraft({
    required this.name,
    required this.costPerUnit,
    this.category,
    this.unit,
    this.sku,
    this.barcode,
    this.stock,
    this.minStock,
    this.parLevel,
    this.isPerishable,
    this.shelfLifeDays,
    this.expiryDate,
    this.allergenTags,
    this.supplierIds,
    this.isActive,
  });
}

class _IngredientLookup {
  _IngredientLookup(List<IngredientModel> existingIngredients) {
    for (final ingredient in existingIngredients) {
      register(ingredient);
    }
  }

  final Map<String, IngredientModel> _bySku = {};
  final Map<String, IngredientModel> _byBarcode = {};
  final Map<String, IngredientModel> _byName = {};

  IngredientModel? find({
    required String name,
    required String sku,
    required String barcode,
  }) {
    if (sku.trim().isNotEmpty) {
      final match = _bySku[_normalize(sku)];
      if (match != null) return match;
    }
    if (barcode.trim().isNotEmpty) {
      final match = _byBarcode[_normalize(barcode)];
      if (match != null) return match;
    }
    return _byName[_normalize(name)];
  }

  void register(IngredientModel ingredient) {
    if ((ingredient.sku ?? '').trim().isNotEmpty) {
      _bySku[_normalize(ingredient.sku!)] = ingredient;
    }
    if ((ingredient.barcode ?? '').trim().isNotEmpty) {
      _byBarcode[_normalize(ingredient.barcode!)] = ingredient;
    }
    if (ingredient.name.trim().isNotEmpty) {
      _byName[_normalize(ingredient.name)] = ingredient;
    }
  }

  String _normalize(String value) => value.trim().toLowerCase();
}

class _SupplierLookup {
  _SupplierLookup(List<Supplier> suppliers) {
    for (final supplier in suppliers) {
      _byName[_normalize(supplier.companyName)] = supplier;
    }
  }

  final Map<String, Supplier> _byName = {};

  Supplier? find(String name) => _byName[_normalize(name)];

  String _normalize(String value) => value.trim().toLowerCase();
}
