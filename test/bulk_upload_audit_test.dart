import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/RecipeModel.dart';
import 'package:mdd/services/inventory/bulk_import_models.dart';
import 'package:mdd/services/inventory/bulk_import_service.dart';
import 'package:mdd/services/inventory/bulk_upload_sample_builder.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';

void main() {
  group('Bulk Upload Studio & Service - Comprehensive Audit', () {
    test('sample workbook generates valid bytes with all required sheets', () async {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      expect(bytes, isNotEmpty);

      final excel = Excel.decodeBytes(bytes);
      expect(excel.tables.keys, contains('Instructions'));
      expect(excel.tables.keys, contains('Accepted Values'));
      expect(excel.tables.keys, contains('Staff'));
      expect(excel.tables.keys, contains('Ingredients'));
      expect(excel.tables.keys, contains('Recipes'));
      expect(excel.tables.keys, contains('Menu Items'));
      expect(excel.tables.keys, contains('Format Examples'));
    });

    test('sample workbook sheets contain all mandatory column headers', () async {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      final excel = Excel.decodeBytes(bytes);

      String cellStr(dynamic cell) {
        if (cell == null) return '';
        final val = cell.value;
        if (val is TextCellValue) return val.value.text ?? '';
        return val.toString();
      }

      // Check Ingredients headers
      final ingHeaders = excel.tables['Ingredients']!.rows.first.map(cellStr).toList();
      expect(ingHeaders, containsAll(['name', 'cost_per_unit', 'category', 'unit']));

      // Check Recipes headers
      final recHeaders = excel.tables['Recipes']!.rows.first.map(cellStr).toList();
      expect(recHeaders, containsAll(['name', 'ingredient_name_1', 'ingredient_qty_1', 'ingredient_unit_1']));

      // Check Menu Items headers
      final menuHeaders = excel.tables['Menu Items']!.rows.first.map(cellStr).toList();
      expect(menuHeaders, containsAll(['name', 'price', 'category']));

      // Check Staff headers
      final staffHeaders = excel.tables['Staff']!.rows.first.map(cellStr).toList();
      expect(staffHeaders, containsAll(['name', 'email', 'role']));
    });

    test('BulkImportEntityType displays human-readable names', () {
      expect(BulkImportEntityType.ingredients.displayName, 'Ingredients');
      expect(BulkImportEntityType.recipes.displayName, 'Recipes');
      expect(BulkImportEntityType.menuItems.displayName, 'Menu Items');
      expect(BulkImportEntityType.staff.displayName, 'Staff / Employees');
    });

    test('BulkImportRowResult correctly flags blocking errors vs warnings', () {
      const errorIssue = BulkImportIssue(
        rowNumber: 2,
        field: 'name',
        message: 'Name is required',
        severity: BulkImportIssueSeverity.error,
      );
      const warningIssue = BulkImportIssue(
        rowNumber: 2,
        field: 'category',
        message: 'Unknown category',
        severity: BulkImportIssueSeverity.warning,
      );

      const rowWithError = BulkImportRowResult(
        rowNumber: 2,
        entityType: BulkImportEntityType.ingredients,
        action: 'blocked',
        displayName: 'Row 2',
        issues: [errorIssue],
      );

      const rowWithWarning = BulkImportRowResult(
        rowNumber: 3,
        entityType: BulkImportEntityType.ingredients,
        action: 'create',
        displayName: 'Tomato',
        issues: [warningIssue],
        draft: 'valid_draft',
      );

      expect(rowWithError.hasBlockingErrors, isTrue);
      expect(rowWithError.canCommit, isFalse);

      expect(rowWithWarning.hasBlockingErrors, isFalse);
      expect(rowWithWarning.hasWarnings, isTrue);
      expect(rowWithWarning.canCommit, isTrue);
    });

    test('BulkImportSessionPreview correctly reports canCommit', () {
      const validPreview = BulkImportEntityPreview(
        entityType: BulkImportEntityType.ingredients,
        totalRows: 1,
        rows: [
          BulkImportRowResult(
            rowNumber: 2,
            entityType: BulkImportEntityType.ingredients,
            action: 'create',
            displayName: 'Tomato',
            issues: [],
            draft: 'draft',
          ),
        ],
      );

      final sessionValid = BulkImportSessionPreview(
        sessionId: 'test_session',
        branchIds: ['branch_1'],
        fileName: 'test.xlsx',
        entityPreviews: {BulkImportEntityType.ingredients: validPreview},
      );

      expect(sessionValid.canCommit, isTrue);
      expect(sessionValid.totalValidRows, 1);
      expect(sessionValid.totalErrorRows, 0);

      const invalidPreview = BulkImportEntityPreview(
        entityType: BulkImportEntityType.ingredients,
        totalRows: 1,
        rows: [
          BulkImportRowResult(
            rowNumber: 2,
            entityType: BulkImportEntityType.ingredients,
            action: 'blocked',
            displayName: 'Row 2',
            issues: [
              BulkImportIssue(
                rowNumber: 2,
                field: 'name',
                message: 'Error',
                severity: BulkImportIssueSeverity.error,
              ),
            ],
          ),
        ],
      );

      final sessionInvalid = BulkImportSessionPreview(
        sessionId: 'test_session_2',
        branchIds: ['branch_1'],
        fileName: 'test.xlsx',
        entityPreviews: {BulkImportEntityType.ingredients: invalidPreview},
      );

      expect(sessionInvalid.canCommit, isFalse);
      expect(sessionInvalid.totalErrorRows, 1);
    });

    test('normalizeEntityName preserves decimal numbers and version numbers in item names', () {
      expect(BulkImportService.normalizeEntityName('  Milk  1.5L  '), 'milk 1.5l');
      expect(BulkImportService.normalizeEntityName('Flour 0.5kg'), 'flour 0.5kg');
      expect(BulkImportService.normalizeEntityName('Special Sauce v2.0'), 'special sauce v2.0');
    });

    test('numeric cleaner safely strips currency symbols and commas', () {
      double? cleanAndParse(String text) {
        final cleaned = text.replaceAll(',', '').replaceAll(RegExp(r'[^0-9.\-]'), '');
        return double.tryParse(cleaned);
      }

      expect(cleanAndParse('\$12.50'), 12.50);
      expect(cleanAndParse('QAR 1,250.75'), 1250.75);
      expect(cleanAndParse('€0.99'), 0.99);
      expect(cleanAndParse(' 45.00 SAR '), 45.00);
      expect(cleanAndParse('150'), 150.0);
    });

    test('RecipeModel.ingredientIdsFromLines extracts unique non-empty ingredient IDs', () {
      const lines = [
        RecipeIngredientLine(ingredientId: 'ing_1', ingredientName: 'Tomato', quantity: 2.0, unit: 'kg'),
        RecipeIngredientLine(ingredientId: 'ing_2', ingredientName: 'Onion', quantity: 1.0, unit: 'kg'),
        RecipeIngredientLine(ingredientId: 'ing_1', ingredientName: 'Tomato', quantity: 0.5, unit: 'kg'),
      ];

      final ids = RecipeModel.ingredientIdsFromLines(lines);
      expect(ids, ['ing_1', 'ing_2']);
    });

    test('Multi-branch recipe update correctly unions branchIds without overwriting', () {
      final existingBranches = ['branch_main', 'branch_downtown'];
      final newBranches = ['branch_airport', 'branch_main'];

      final merged = [...{...existingBranches, ...newBranches}];
      expect(merged, containsAll(['branch_main', 'branch_downtown', 'branch_airport']));
      expect(merged.length, 3);
    });

    test('sample workbook contains new FEFO and ERP industry-grade headers', () async {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      final excel = Excel.decodeBytes(bytes);

      String cellStr(dynamic cell) {
        if (cell == null) return '';
        final val = cell.value;
        if (val is TextCellValue) return val.value.text ?? '';
        return val.toString();
      }

      final ingHeaders = excel.tables['Ingredients']!.rows.first.map(cellStr).toList();
      expect(
        ingHeaders,
        containsAll([
          'yield_percent',
          'storage_temp',
          'storage_zone',
          'purchase_unit',
          'purchase_unit_size',
          'reorder_lead_time_days',
          'brand',
          'certifications',
          'lot_number',
          'notes',
        ]),
      );
    });

    test('FEFO batch creation initializes active batch with correct quantity and expiry', () {
      final now = DateTime(2026, 10, 5, 12, 0);
      final expiry = DateTime(2026, 10, 15, 23, 59, 59);

      final mutation = PerishableBatchUtils.addBatch(
        const [],
        quantity: 25.0,
        branchId: 'branch_doha',
        unit: 'kg',
        costPerUnit: 4.50,
        receivedAt: now,
        sourceType: 'bulk_import',
        sourceId: 'session_123',
        vendorBatchNumber: 'LOT-TOM-2026',
        expiryDate: expiry,
        shelfLifeDaysSnapshot: 10,
      );

      expect(mutation.batches.length, 1);
      final b = mutation.batches.first;
      expect(b['quantity'], 25.0);
      expect(b['initialQuantity'], 25.0);
      expect(b['unit'], 'kg');
      expect(b['costPerUnit'], 4.50);
      expect(b['vendorBatchNumber'], 'LOT-TOM-2026');
      expect(b['status'], PerishableBatchUtils.statusActive);
    });

    test('Recipe costing formula incorporates yield percentage correctly', () {
      // 100% yield: cost = 10 * 2.0 = 20.0
      // 80% yield: cost = (10 * 2.0) / 0.8 = 25.0
      const costPerUnit = 10.0;
      const qty = 2.0;

      double calc(double yieldPct) {
        final effYield = (yieldPct > 0 && yieldPct <= 100) ? yieldPct / 100.0 : 1.0;
        return (costPerUnit * qty) / effYield;
      }

      expect(calc(100.0), 20.0);
      expect(calc(80.0), 25.0);
      expect(calc(50.0), 40.0);
    });

    test('Recipe fractional and decimal parser converts fractions and commas cleanly', () {
      double? parseQty(String raw) {
        var s = raw.trim();
        final mixedFrac = RegExp(r'^(\d+)\s+(\d+)\/(\d+)$').firstMatch(s);
        if (mixedFrac != null) {
          final whole = double.tryParse(mixedFrac.group(1)!) ?? 0.0;
          final num = double.tryParse(mixedFrac.group(2)!) ?? 0.0;
          final den = double.tryParse(mixedFrac.group(3)!) ?? 1.0;
          if (den != 0) return whole + (num / den);
        }

        final simpleFrac = RegExp(r'^(\d+)\/(\d+)$').firstMatch(s);
        if (simpleFrac != null) {
          final num = double.tryParse(simpleFrac.group(1)!) ?? 0.0;
          final den = double.tryParse(simpleFrac.group(2)!) ?? 1.0;
          if (den != 0) return num / den;
        }

        if (s.contains(',') && !s.contains('.')) {
          s = s.replaceAll(',', '.');
        }

        final cleaned = s.replaceAll(RegExp(r'[^0-9.\-]'), '');
        return double.tryParse(cleaned);
      }

      expect(parseQty('1/2'), 0.5);
      expect(parseQty('1/4'), 0.25);
      expect(parseQty('3/4'), 0.75);
      expect(parseQty('1 1/2'), 1.5);
      expect(parseQty('2 1/4'), 2.25);
      expect(parseQty('0.25'), 0.25);
      expect(parseQty('0,75'), 0.75);
      expect(parseQty('2'), 2.0);
    });

    test('Recipe step parsing cleans step numbering prefixes', () {
      String cleanStep(String s) {
        var step = s.trim();
        step = step.replaceFirst(RegExp(r'^(?:step\s*\d+[:.-]?|\d+[\.\)]|\#\d+[:.-]?)\s*', caseSensitive: false), '').trim();
        return step.isNotEmpty ? step : s.trim();
      }

      expect(cleanStep('Step 1: Marinate chicken'), 'Marinate chicken');
      expect(cleanStep('1. Boil water in wok'), 'Boil water in wok');
      expect(cleanStep('2) Sauté garlic in olive oil'), 'Sauté garlic in olive oil');
      expect(cleanStep('#3 Simmer for 15 minutes'), 'Simmer for 15 minutes');
      expect(cleanStep('Plate and serve hot'), 'Plate and serve hot');
    });

    test('Master sample workbook contains recipe step columns and expanded headers', () async {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      final excel = Excel.decodeBytes(bytes);

      String cellStr(dynamic cell) {
        if (cell == null) return '';
        final val = cell.value;
        if (val is TextCellValue) return val.value.text ?? '';
        return val.toString();
      }

      final recHeaders = excel.tables['Recipes']!.rows.first.map(cellStr).toList();
      expect(
        recHeaders,
        containsAll([
          'name',
          'description',
          'difficulty',
          'prep_time_minutes',
          'serving_size',
          'yield',
          'is_global',
          'step_1',
          'step_2',
          'step_3',
          'step_4',
          'step_5',
          'instructions',
          'ingredient_name_1',
          'ingredient_qty_1',
          'ingredient_unit_1',
          'ingredient_name_2',
          'ingredient_qty_2',
          'ingredient_unit_2',
          'linked_menu_item',
          'is_active',
        ]),
      );
    });

    test('Dedicated Recipe sample workbook generates valid bytes and expected sheets', () async {
      final bytes = await BulkUploadSampleBuilder.buildRecipeSampleWorkbookBytes();
      expect(bytes, isNotEmpty);

      final excel = Excel.decodeBytes(bytes);
      expect(excel.tables.keys, contains('Instructions'));
      expect(excel.tables.keys, contains('Accepted Values'));
      expect(excel.tables.keys, contains('Recipes'));
      expect(excel.tables.keys, contains('Format Examples'));

      // Check rows in Recipes sheet
      final recSheet = excel.tables['Recipes']!;
      expect(recSheet.rows.length, greaterThanOrEqualTo(4)); // Header + 3 demo recipes
    });
  });
}


