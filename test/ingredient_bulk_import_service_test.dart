import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/IngredientModel.dart';
import 'package:mdd/Models/inventory/supplier.dart';
import 'package:mdd/services/inventory/excel_import_service.dart';

void main() {
  const branchId = 'branch-1';

  ExcelImportService service({
    List<IngredientModel> existing = const [],
    List<Supplier> suppliers = const [],
  }) {
    return ExcelImportService(
      enforceFeatureGuard: false,
      enforceOnline: false,
      existingIngredientsLoader: (_) async => existing,
      suppliersLoader: () async => suppliers,
    );
  }

  IngredientImportPickedFile csvFile(String csv, {String name = 'import.csv'}) {
    return IngredientImportPickedFile(
      fileName: name,
      bytes: Uint8List.fromList(utf8.encode(csv)),
    );
  }

  Future<IngredientImportPreview> preview(
    ExcelImportService importService,
    String csv,
  ) {
    return importService.previewIngredientImport(
      file: csvFile(csv),
      branchId: branchId,
      onProgress: (_) {},
    );
  }

  IngredientModel ingredient({
    String id = 'ing-1',
    String name = 'Existing Tomato',
    String? sku = 'SKU-1',
    String? barcode,
  }) {
    final now = DateTime(2026, 6, 11);
    return IngredientModel(
      id: id,
      branchIds: const [branchId],
      name: name,
      category: 'produce',
      unit: 'kg',
      costPerUnit: 4,
      branchStocks: const {branchId: 2},
      branchMinThresholds: const {branchId: 1},
      supplierIds: const [],
      allergenTags: const [],
      isPerishable: false,
      barcode: barcode,
      sku: sku,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    );
  }

  String text(dynamic value) {
    if (value is TextCellValue) return value.value.text ?? '';
    return value?.toString() ?? '';
  }

  group('ExcelImportService sample workbook', () {
    test('contains instructions, template, accepted values, and headers',
        () async {
      final bytes = await service().buildSampleWorkbookBytes();
      final workbook = Excel.decodeBytes(bytes);

      expect(workbook.tables.keys, contains('Instructions'));
      expect(workbook.tables.keys, contains('Ingredients Template'));
      expect(workbook.tables.keys, contains('Accepted Values'));

      final headerRow = workbook.tables['Ingredients Template']!.rows.first;
      final headers = headerRow.map((cell) => text(cell?.value)).toList();
      expect(headers, containsAll(['name', 'cost_per_unit', 'stock']));
      expect(headers, contains('is_perishable'));
    });
  });

  group('ExcelImportService preview validation', () {
    test('blocks preview when required headers are missing', () async {
      final result = await preview(
        service(),
        'name,unit\nTomato,kg\n',
      );

      expect(result.canCommit, isFalse);
      expect(result.errorRows, 1);
      expect(result.issues.single.field, 'cost_per_unit');
    });

    test('matches existing ingredients by SKU before name or barcode',
        () async {
      final result = await preview(
        service(existing: [ingredient(name: 'Old Tomato', sku: 'SKU-9')]),
        'name,cost_per_unit,sku,barcode\nNew Tomato,6,SKU-9,999888777\n',
      );

      expect(result.canCommit, isTrue);
      expect(result.rows.single.action, 'update');
      expect(result.rows.single.existingIngredientId, 'ing-1');
    });

    test('reports duplicate SKU, barcode, and name inside the file', () async {
      final result = await preview(
        service(),
        'name,cost_per_unit,sku,barcode\n'
        'Tomato,4,SKU-1,123456\n'
        'Tomato,5,SKU-1,123456\n',
      );

      expect(result.canCommit, isFalse);
      expect(result.errorRows, 1);
      final secondRowIssues =
          result.rows.singleWhere((row) => row.rowNumber == 3).issues;
      expect(secondRowIssues.map((issue) => issue.field), contains('name'));
      expect(secondRowIssues.map((issue) => issue.field), contains('sku'));
      expect(secondRowIssues.map((issue) => issue.field), contains('barcode'));
    });

    test('blocks invalid numbers, unit, category, and perishable stock',
        () async {
      final result = await preview(
        service(),
        'name,cost_per_unit,category,unit,stock,is_perishable\n'
        'Milk,-1,unknown,bottle,5,true\n',
      );

      expect(result.canCommit, isFalse);
      final fields = result.issues.map((issue) => issue.field).toSet();
      expect(fields, contains('cost_per_unit'));
      expect(fields, contains('category'));
      expect(fields, contains('unit'));
      expect(fields, contains('shelf_life_days'));
    });

    test('allows warnings for unknown optional allergens and suppliers',
        () async {
      final result = await preview(
        service(),
        'name,cost_per_unit,allergens,supplier_names\n'
        'Tomato,4,dragonfruit,Farm Nobody\n',
      );

      expect(result.canCommit, isTrue);
      expect(result.warningRows, 1);
      expect(
        result.issues.where((issue) => !issue.isError).length,
        2,
      );
    });

    test('accepts perishable stock when expiry is provided', () async {
      final result = await preview(
        service(),
        'name,cost_per_unit,unit,stock,is_perishable,expiry_date\n'
        'Milk,6,L,8,true,2026-06-30\n',
      );

      expect(result.canCommit, isTrue);
      expect(result.validRows, 1);
      expect(result.issues, isEmpty);
    });
  });
}
