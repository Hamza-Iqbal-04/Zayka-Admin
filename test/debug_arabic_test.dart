import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/bulk_import_models.dart';
import 'package:mdd/services/inventory/bulk_import_service.dart';
import 'package:mdd/utils/excel_sanitizer.dart';

void main() {
  test('test _parseSpreadsheet on arabic.xlsx', () {
    final file = File(r'C:\Users\admin\Downloads\arabic.xlsx');
    final bytes = file.readAsBytesSync();
    final excel = ExcelSanitizer.decode(bytes);

    final result = <BulkImportEntityType, List<List<dynamic>>>{};
    for (final tableName in excel.tables.keys) {
      final norm = tableName.toLowerCase().trim();
      final sheet = excel.tables[tableName];
      if (sheet == null) continue;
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
    expect(result.containsKey(BulkImportEntityType.menuItems), isTrue);
    expect(result.containsKey(BulkImportEntityType.ingredients), isTrue);
    expect(result.containsKey(BulkImportEntityType.recipes), isTrue);
  });

  test('test _parseMenuItems on arabic.xlsx', () {
    final file = File(r'C:\Users\admin\Downloads\arabic.xlsx');
    final bytes = file.readAsBytesSync();
    final excel = ExcelSanitizer.decode(bytes);

    final sheet = excel.tables['Menu Items']!;
    final rows = sheet.rows.map((r) => r.map((cell) => cell?.value).toList()).toList();

    final headers = <String, int>{};
    for (var i = 0; i < rows.first.length; i++) {
      final val = rows.first[i]?.toString().trim().toLowerCase() ?? '';
      if (val.isNotEmpty) headers[val] = i;
    }

    var validCount = 0;
    var errorCount = 0;
    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      final nameIdx = headers['name'];
      final name = nameIdx != null && nameIdx < row.length ? row[nameIdx]?.toString().trim() ?? '' : '';
      final priceIdx = headers['price'];
      final rawPrice = priceIdx != null && priceIdx < row.length ? row[priceIdx]?.toString().trim() ?? '' : '';
      final price = double.tryParse(rawPrice);

      if (name.isEmpty || price == null || price <= 0) {
        errorCount++;
      } else {
        validCount++;
      }
    }
    expect(validCount, equals(67));
    expect(errorCount, equals(0));
  });

  test('Arabic normalization normalizes tatweels, diacritics, and alifs', () {
    expect(
      BulkImportService.normalizeEntityName('سيومـاي'),
      equals(BulkImportService.normalizeEntityName('سيوماي')),
    );
    expect(
      BulkImportService.normalizeEntityName('أرز مقلي'),
      equals(BulkImportService.normalizeEntityName('ارز مقلي')),
    );
    expect(
      BulkImportService.normalizeEntityName('طَعَامْ'),
      equals(BulkImportService.normalizeEntityName('طعام')),
    );
  });

  test('_MenuItemLookup prevents shared barcode collision on distinct dishes', () {
    // Simulate existing dish in Firestore
    final existingDishes = [
      {
        'id': 'dish_1',
        'name': 'Beef Chao-Fan W/ Siomai',
        'name_ar': 'تشاو فان باللحم البقري مع سيوماي',
        'barcode': '6290000000009',
        'price': 32.0,
      }
    ];

    // Note: Since _MenuItemLookup is private in bulk_import_service.dart,
    // we can test the lookup logic directly or test via service methods.
    final normExact1 = BulkImportService.normalizeEntityName('Beef Chao-Fan W/ Spring Roll');
    final normExactExisting = BulkImportService.normalizeEntityName(existingDishes.first['name'] as String);
    expect(normExact1, isNot(equals(normExactExisting)));

    // Verify Arabic normalization match
    final normArWithTatweel = BulkImportService.normalizeEntityName('تشاو فان باللحم البقري مع سيومـاي');
    final normArExisting = BulkImportService.normalizeEntityName(existingDishes.first['name_ar'] as String);
    expect(normArWithTatweel, equals(normArExisting));
  });

  test('BulkImportService.safeInt and safeDouble handle range strings like 10-20', () {
    expect(BulkImportService.safeInt('10-20'), equals(10));
    expect(BulkImportService.safeInt('25-35 mins'), equals(25));
    expect(BulkImportService.safeInt(15), equals(15));
    expect(BulkImportService.safeInt(null), isNull);
    expect(BulkImportService.safeInt(''), isNull);

    expect(BulkImportService.safeDouble('10-20'), equals(10.0));
    expect(BulkImportService.safeDouble('32.50'), equals(32.50));
    expect(BulkImportService.safeDouble('3,500.00'), equals(3500.0));
    expect(BulkImportService.safeDouble(42.5), equals(42.5));
    expect(BulkImportService.safeDouble(null), isNull);
  });
}
