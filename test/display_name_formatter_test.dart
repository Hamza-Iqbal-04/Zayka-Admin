import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/display_name_formatter.dart';

void main() {
  group('DisplayNameFormatter', () {
    test('returns plain displayName untouched', () {
      expect(
        DisplayNameFormatter.preferName(
          displayName: 'Aaron Mendoza',
          email: 'aaron.mendoza@chowking-darsalam.com',
        ),
        'Aaron Mendoza',
      );
    });

    test('derives readable name from email when displayName is missing', () {
      expect(
        DisplayNameFormatter.preferName(
          displayName: '',
          email: 'aaron.mendoza@chowking-darsalam.com',
        ),
        'Aaron Mendoza',
      );
      expect(
        DisplayNameFormatter.fromEmailOrName('john_mathew@email.com'),
        'John Mathew',
      );
      expect(
        DisplayNameFormatter.fromEmailOrName('john@email.com'),
        'John',
      );
    });

    test('strips trailing email parentheses from MOD labels', () {
      expect(
        DisplayNameFormatter.fromEmailOrName(
          'John Mathew (john@email.com)',
        ),
        'John Mathew',
      );
    });

    test('uses fallback when blank', () {
      expect(
        DisplayNameFormatter.fromEmailOrName('', fallback: 'Staff'),
        'Staff',
      );
      expect(
        DisplayNameFormatter.preferName(
          displayName: null,
          email: '  ',
          fallback: 'Staff',
        ),
        'Staff',
      );
    });
  });
}
