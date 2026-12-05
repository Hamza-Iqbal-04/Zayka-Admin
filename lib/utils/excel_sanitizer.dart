import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';

/// Utility to repair common OOXML / XLSX structural quirks before passing bytes
/// to `package:excel`.
///
/// Fixes:
/// 1. Relationship targets in `xl/_rels/workbook.xml.rels` containing leading slashes
///    or root prefixes (e.g. `Target="/xl/worksheets/sheet1.xml"` or `Target="/worksheets/..."`).
///    `package:excel` prepends `'xl/'` unconditionally, resulting in `'xl//xl/...'` which
///    returns null and crashes on `.decompress()` with "Null check operator used on a null value".
/// 2. Modern spreadsheet programs (Microsoft Excel 365, LibreOffice, Google Sheets) generate
///    styled empty cells like `<c r="A1" s="4" t="inlineStr"></c>` or `<c ... t="s"></c>` or
///    `<c ... t="inlineStr"/>` without `<v>` or `<t>` children. `package:excel` calls `.first`
///    on the missing elements, throwing "Bad state: No element" or null-check errors.
class ExcelSanitizer {
  ExcelSanitizer._();

  /// Pre-processes XLSX byte stream to sanitize relationships and empty typed cell tags.
  static List<int> sanitizeBytes(List<int> rawBytes) {
    try {
      final bytes = rawBytes is Uint8List ? rawBytes : Uint8List.fromList(rawBytes);
      final archive = ZipDecoder().decodeBytes(bytes);
      final newArchive = Archive();
      bool modified = false;

      for (final file in archive.files) {
        if (file.name == 'xl/_rels/workbook.xml.rels') {
          final contentStr = utf8.decode(file.content as List<int>);
          if (contentStr.contains('Target="/xl/') ||
              contentStr.contains('Target="xl/') ||
              contentStr.contains('Target="/')) {
            var fixedStr = contentStr
                .replaceAll('Target="/xl/', 'Target="')
                .replaceAll('Target="xl/', 'Target="')
                .replaceAll('Target="/', 'Target="');

            final fixedBytes = utf8.encode(fixedStr);
            newArchive.addFile(ArchiveFile(
              file.name,
              fixedBytes.length,
              fixedBytes,
            ));
            modified = true;
            continue;
          }
        } else if (file.name.startsWith('xl/worksheets/sheet') && file.name.endsWith('.xml')) {
          final contentStr = utf8.decode(file.content as List<int>);
          if (contentStr.contains('t="')) {
            // 1. Self-closing cell with t="..." has no value or text child
            var fixed = contentStr.replaceAllMapped(
              RegExp(r'<c\b([^>]*?)\bt="[a-zA-Z0-9_-]+"([^>]*?)\/>'),
              (m) => '<c${m.group(1)}${m.group(2)}/>',
            );

            // 2. Cell with closing </c> but no <v>, <t>, or <f> child (e.g. <c ... t="inlineStr"></c>)
            fixed = fixed.replaceAllMapped(
              RegExp(r'<c\b([^>]*?)\bt="[a-zA-Z0-9_-]+"([^>]*?)>([\s\S]*?)<\/c>'),
              (m) {
                final inner = m.group(3)!;
                if (!inner.contains('<v') && !inner.contains('<t') && !inner.contains('<f')) {
                  return '<c${m.group(1)}${m.group(2)}>$inner</c>';
                }
                return m.group(0)!;
              },
            );

            if (fixed != contentStr) {
              final fixedBytes = utf8.encode(fixed);
              newArchive.addFile(ArchiveFile(
                file.name,
                fixedBytes.length,
                fixedBytes,
              ));
              modified = true;
              continue;
            }
          }
        }
        newArchive.addFile(file);
      }

      if (modified) {
        final encoded = ZipEncoder().encode(newArchive);
        if (encoded != null) {
          return Uint8List.fromList(encoded);
        }
      }
    } catch (e) {
      debugPrint('[ExcelSanitizer] Warning while sanitizing XLSX bytes: $e');
    }
    return rawBytes;
  }

  /// Decodes Excel bytes safely by applying OOXML sanitization first.
  static Excel decode(List<int> rawBytes) {
    final cleanBytes = sanitizeBytes(rawBytes);
    return Excel.decodeBytes(cleanBytes);
  }
}
