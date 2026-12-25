import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/spreadsheet_security.dart';

void main() {
  group('SpreadsheetSecurity.sanitizeCell', () {
    test('neutralizes formula trigger characters', () {
      expect(SpreadsheetSecurity.sanitizeCell('=CMD|"/C calc"!A0'), "'=CMD|\"/C calc\"!A0");
      expect(SpreadsheetSecurity.sanitizeCell('+1+1'), "'+1+1");
      expect(SpreadsheetSecurity.sanitizeCell('-2*3'), "'-2*3");
      expect(SpreadsheetSecurity.sanitizeCell('@SUM(A1)'), "'@SUM(A1)");
    });

    test('neutralizes formulas preceded by leading whitespace', () {
      expect(SpreadsheetSecurity.sanitizeCell('  =1+1'), "'  =1+1");
      expect(SpreadsheetSecurity.sanitizeCell('   +cmd'), "'   +cmd");
      expect(SpreadsheetSecurity.sanitizeCell(' -100'), "' -100");
      expect(SpreadsheetSecurity.sanitizeCell('  @A1'), "'  @A1");
    });

    test('neutralizes leading tab, carriage return, and newline characters', () {
      expect(SpreadsheetSecurity.sanitizeCell('\tfoo'), "'\tfoo");
      expect(SpreadsheetSecurity.sanitizeCell('\rbar'), "'\rbar");
      expect(SpreadsheetSecurity.sanitizeCell('\nbaz'), "'\nbaz");
      expect(SpreadsheetSecurity.sanitizeCell('\t=1+1'), "'\t=1+1");
    });

    test('preserves normal strings, numbers, booleans, and null', () {
      expect(SpreadsheetSecurity.sanitizeCell('Chowking Doha'), 'Chowking Doha');
      expect(SpreadsheetSecurity.sanitizeCell(''), '');
      expect(SpreadsheetSecurity.sanitizeCell('   '), '   ');
      expect(SpreadsheetSecurity.sanitizeCell('A=B'), 'A=B');
      expect(SpreadsheetSecurity.sanitizeCell(42), '42');
      expect(SpreadsheetSecurity.sanitizeCell(-5), '-5');
      expect(SpreadsheetSecurity.sanitizeCell(3.14), '3.14');
      expect(SpreadsheetSecurity.sanitizeCell(true), 'true');
      expect(SpreadsheetSecurity.sanitizeCell(false), 'false');
      expect(SpreadsheetSecurity.sanitizeCell(null), '');
    });
  });
}
