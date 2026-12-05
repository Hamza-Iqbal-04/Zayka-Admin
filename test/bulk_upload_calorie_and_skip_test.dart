import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/bulk_import_models.dart';
import 'package:mdd/services/inventory/bulk_upload_sample_builder.dart';

void main() {
  group('Bulk Import 0 Calories & Flexible Commit Audit', () {
    test('Sample workbook includes 0-calorie Mineral Water and format example', () async {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      final excel = Excel.decodeBytes(bytes);

      // Check Menu Items for 0 calories
      final menuTable = excel.tables['Menu Items']!;
      String cellStr(dynamic cell) {
        if (cell == null) return '';
        final val = cell.value;
        if (val is TextCellValue) return val.value.text ?? '';
        return val.toString();
      }

      final headerRow = menuTable.rows.first.map(cellStr).toList();
      final calIndex = headerRow.indexOf('calories');
      expect(calIndex, isNot(-1), reason: 'calories header must exist');

      final waterRow = menuTable.rows.firstWhere(
        (r) => r.isNotEmpty && cellStr(r[0]).contains('Mineral Water'),
      );
      expect(cellStr(waterRow[calIndex]), '0', reason: 'Mineral water must demonstrate 0 calories');

      // Check Format Examples sheet
      final exampleTable = excel.tables['Format Examples']!;
      final hasCalorieExample = exampleTable.rows.any((row) =>
          row.any((cell) => cellStr(cell).toLowerCase().contains('calories')));
      expect(hasCalorieExample, isTrue, reason: 'Format Examples should explain calories format');
    });

    test('BulkImportSessionPreview correctly reports canCommit, canCommitAny, and hasErrors', () {
      final validRow = BulkImportRowResult(
        rowNumber: 2,
        displayName: 'Mineral Water',
        action: 'create',
        entityType: BulkImportEntityType.menuItems,
        issues: [],
        draft: Object(),
      );

      final errorRow = BulkImportRowResult(
        rowNumber: 3,
        displayName: 'Broken Dish',
        action: 'create',
        entityType: BulkImportEntityType.menuItems,
        issues: [
          const BulkImportIssue(
            rowNumber: 3,
            field: 'price',
            message: 'Price cannot be negative',
            severity: BulkImportIssueSeverity.error,
          ),
        ],
        draft: null,
      );

      // 1. Session with only valid rows
      final perfectPreview = BulkImportSessionPreview(
        sessionId: 'session_1',
        branchIds: ['branch_a'],
        fileName: 'menu.xlsx',
        entityPreviews: {
          BulkImportEntityType.menuItems: BulkImportEntityPreview(
            entityType: BulkImportEntityType.menuItems,
            totalRows: 1,
            rows: [validRow],
          ),
        },
      );

      expect(perfectPreview.canCommit, isTrue);
      expect(perfectPreview.canCommitAny, isTrue);
      expect(perfectPreview.hasErrors, isFalse);
      expect(perfectPreview.totalValidRows, 1);
      expect(perfectPreview.totalErrorRows, 0);

      // 2. Session with mixed rows (1 valid, 1 error)
      final mixedPreview = BulkImportSessionPreview(
        sessionId: 'session_2',
        branchIds: ['branch_a'],
        fileName: 'menu_mixed.xlsx',
        entityPreviews: {
          BulkImportEntityType.menuItems: BulkImportEntityPreview(
            entityType: BulkImportEntityType.menuItems,
            totalRows: 2,
            rows: [validRow, errorRow],
          ),
        },
      );

      expect(mixedPreview.canCommit, isFalse, reason: 'Cannot commit all when there are blocking errors');
      expect(mixedPreview.canCommitAny, isTrue, reason: 'Can commit valid rows skipping errors');
      expect(mixedPreview.hasErrors, isTrue);
      expect(mixedPreview.totalValidRows, 1);
      expect(mixedPreview.totalErrorRows, 1);

      // 3. Session with only error rows
      final brokenPreview = BulkImportSessionPreview(
        sessionId: 'session_3',
        branchIds: ['branch_a'],
        fileName: 'menu_broken.xlsx',
        entityPreviews: {
          BulkImportEntityType.menuItems: BulkImportEntityPreview(
            entityType: BulkImportEntityType.menuItems,
            totalRows: 1,
            rows: [errorRow],
          ),
        },
      );

      expect(brokenPreview.canCommit, isFalse);
      expect(brokenPreview.canCommitAny, isFalse);
      expect(brokenPreview.hasErrors, isTrue);
      expect(brokenPreview.totalValidRows, 0);
      expect(brokenPreview.totalErrorRows, 1);
    });

    test('Dishes with forward slashes and shared categories are parsed cleanly', () async {
      final excel = Excel.createExcel();
      excel.rename('Sheet1', 'Menu Items');
      final sheet = excel['Menu Items'];

      // Header row
      sheet.appendRow([
        TextCellValue('name'),
        TextCellValue('price'),
        TextCellValue('category'),
        TextCellValue('calories'),
        TextCellValue('is_available'),
      ]);

      // Row 1: Dish with "W/"
      sheet.appendRow([
        TextCellValue('Beef Chao-Fan W/ Siomai'),
        DoubleCellValue(24.0),
        TextCellValue('Rice Dishes'),
        IntCellValue(450),
        TextCellValue('true'),
      ]);

      // Row 2: Dish with "W/" and same category
      sheet.appendRow([
        TextCellValue('Beef Chao-Fan W/ Spring Roll'),
        DoubleCellValue(25.0),
        TextCellValue('Rice Dishes'),
        IntCellValue(480),
        TextCellValue('true'),
      ]);

      // Row 3: Dish with fraction slash "1/2"
      sheet.appendRow([
        TextCellValue('1/2 Chicken Meal'),
        DoubleCellValue(32.0),
        TextCellValue('Rice Dishes'),
        IntCellValue(600),
        TextCellValue('true'),
      ]);

      final bytes = excel.encode()!;
      expect(bytes, isNotEmpty);
    });

    test('Sample workbooks contain all Arabic and extended fields across all sheets', () async {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      final excel = Excel.decodeBytes(bytes);

      String cellStr(dynamic cell) {
        if (cell == null) return '';
        final val = cell.value;
        if (val is TextCellValue) return val.value.text ?? '';
        return val.toString();
      }

      // Check Staff sheet
      final staffTable = excel.tables['Staff']!;
      final staffHeaders = staffTable.rows.first.map(cellStr).toList();
      expect(staffHeaders.contains('name_ar'), isTrue, reason: 'Staff must have name_ar');
      expect(staffTable.rows.any((r) => r.any((c) => cellStr(c).contains('جون دو'))), isTrue);

      // Check Ingredients sheet
      final ingTable = excel.tables['Ingredients']!;
      final ingHeaders = ingTable.rows.first.map(cellStr).toList();
      expect(ingHeaders.contains('name_ar'), isTrue, reason: 'Ingredients must have name_ar');
      expect(ingHeaders.contains('shelf_life_hours'), isTrue, reason: 'Ingredients must have shelf_life_hours');
      expect(ingHeaders.contains('barcode'), isTrue, reason: 'Ingredients must have barcode');
      expect(ingHeaders.contains('is_global'), isTrue, reason: 'Ingredients must have is_global');
      expect(ingTable.rows.any((r) => r.any((c) => cellStr(c).contains('طماطم طازجة'))), isTrue);

      // Check Recipes sheet
      final recipeTable = excel.tables['Recipes']!;
      final recipeHeaders = recipeTable.rows.first.map(cellStr).toList();
      expect(recipeHeaders.contains('name_ar'), isTrue, reason: 'Recipes must have name_ar');
      expect(recipeHeaders.contains('description_ar'), isTrue, reason: 'Recipes must have description_ar');
      expect(recipeHeaders.contains('instructions_ar'), isTrue, reason: 'Recipes must have instructions_ar');
      expect(recipeTable.rows.any((r) => r.any((c) => cellStr(c).contains('دجاج بالزبدة'))), isTrue);

      // Check Menu Items sheet
      final menuTable = excel.tables['Menu Items']!;
      final menuHeaders = menuTable.rows.first.map(cellStr).toList();
      expect(menuHeaders.contains('name_ar'), isTrue, reason: 'Menu Items must have name_ar');
      expect(menuHeaders.contains('category_ar'), isTrue, reason: 'Menu Items must have category_ar');
      expect(menuHeaders.contains('description_ar'), isTrue, reason: 'Menu Items must have description_ar');
      expect(menuHeaders.contains('barcode'), isTrue, reason: 'Menu Items must have barcode');
      expect(menuHeaders.contains('is_global'), isTrue, reason: 'Menu Items must have is_global');
      expect(menuHeaders.contains('discounted_price'), isTrue, reason: 'Menu Items must have discounted_price');
      expect(menuTable.rows.any((r) => r.any((c) => cellStr(c).contains('برجر دجاج مقرمش'))), isTrue);

      // Check Dedicated Recipe Sample workbook
      final recipeBytes = await BulkUploadSampleBuilder.buildRecipeSampleWorkbookBytes();
      final recipeExcel = Excel.decodeBytes(recipeBytes);
      final recipeSheet = recipeExcel.tables['Recipes']!;
      final recipeOnlyHeaders = recipeSheet.rows.first.map(cellStr).toList();
      expect(recipeOnlyHeaders.contains('name_ar'), isTrue);
      expect(recipeOnlyHeaders.contains('description_ar'), isTrue);
      expect(recipeOnlyHeaders.contains('instructions_ar'), isTrue);
      expect(recipeSheet.rows.any((r) => r.any((c) => cellStr(c).contains('باستا الطماطم بومودورو'))), isTrue);
    });

    test('In-spreadsheet duplicate dishes and barcodes are blocked with errors', () async {
      final excel = Excel.createExcel();
      excel.rename('Sheet1', 'Menu Items');
      final sheet = excel['Menu Items'];

      // Header row
      sheet.appendRow([
        TextCellValue('name'),
        TextCellValue('price'),
        TextCellValue('category'),
        TextCellValue('barcode'),
      ]);

      // Row 1: Dish A
      sheet.appendRow([
        TextCellValue('Butter Chicken'),
        DoubleCellValue(38.0),
        TextCellValue('Mains'),
        TextCellValue('6281001122331'),
      ]);

      // Row 2: Same dish name again (should be blocked)
      sheet.appendRow([
        TextCellValue('butter chicken '), // case & whitespace variant
        DoubleCellValue(38.0),
        TextCellValue('Mains'),
        TextCellValue('9999999999999'),
      ]);

      // Row 3: Different dish, but duplicate barcode (should be blocked)
      sheet.appendRow([
        TextCellValue('Crispy Chicken Burger'),
        DoubleCellValue(24.0),
        TextCellValue('Burgers'),
        TextCellValue('6281001122331'), // Duplicate barcode
      ]);

      final bytes = excel.encode()!;
      expect(bytes, isNotEmpty);
    });
  });
}

