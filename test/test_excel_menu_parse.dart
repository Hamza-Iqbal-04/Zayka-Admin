import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/excel_sanitizer.dart';
import 'package:excel/excel.dart';

void main() {
  test('test category resolution in arabic.xlsx', () async {
    final file = File('${Platform.environment['USERPROFILE']}\\Downloads\\arabic.xlsx');
    final bytes = await file.readAsBytes();
    final excel = ExcelSanitizer.decode(bytes);

    final menuSheet = excel.tables['Menu Items']!;
    final rows = menuSheet.rows.map((r) => r.map((c) => c?.value).toList()).toList();
    final headers = <String, int>{};
    for (var i = 0; i < rows.first.length; i++) {
      final v = rows.first[i]?.toString().trim().toLowerCase() ?? '';
      if (v.isNotEmpty) headers[v] = i;
    }

    final catCol = headers['category']!;
    final catArCol = headers['category_ar']!;

    final uniqueCats = <String>{};
    final catPairs = <String, String>{};

    for (var r = 1; r < rows.length; r++) {
      final cat = rows[r][catCol]?.toString().trim() ?? '';
      final catAr = rows[r][catArCol]?.toString().trim() ?? '';
      if (cat.isNotEmpty) {
        uniqueCats.add(cat);
        catPairs[cat] = catAr;
      }
    }

    print('Unique categories in Menu Items (${uniqueCats.length}):');
    for (final c in uniqueCats) {
      print('  "$c" -> Arabic: "${catPairs[c]}"');
    }
  });
}
