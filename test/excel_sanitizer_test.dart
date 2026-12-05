import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/bulk_import_models.dart';
import 'package:mdd/utils/excel_sanitizer.dart';

void main() {
  group('ExcelSanitizer Tests', () {
    test('successfully decodes user workbook with leading slashes and empty inlineStr cells', () async {
      const filePath = r'C:\Users\admin\OneDrive\Desktop\Final\aass\chowking_qatar_zayka_bulk_upload.xlsx';
      final file = File(filePath);
      if (!file.existsSync()) return;

      final bytes = await file.readAsBytes();
      final excel = ExcelSanitizer.decode(bytes);

      expect(excel.tables.keys, contains('Ingredients'));
      expect(excel.tables.keys, contains('Recipes'));
      expect(excel.tables.keys, contains('Menu Items'));
      expect(excel.tables.keys, contains('Staff'));

      final ingSheet = excel.tables['Ingredients']!;
      expect(ingSheet.rows.length, greaterThan(10));

      final recSheet = excel.tables['Recipes']!;
      expect(recSheet.rows.length, greaterThan(10));
    });
  });
}
