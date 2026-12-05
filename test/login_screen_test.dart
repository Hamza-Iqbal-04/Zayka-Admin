// Login validation smoke tests.
//
// The full LoginScreen depends on Firebase Auth and is covered manually with
// the configured Firebase app. These tests keep the local suite deterministic
// by covering the validation rules that block bad submissions before Auth.

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/security_utils.dart';

void main() {
  group('Login validation', () {
    test('accepts normal work email addresses', () {
      expect(InputValidator.validateEmail('admin@example.com'), isNull);
      expect(InputValidator.validateEmail('INFO.INGRIDTECH@gmail.com'), isNull);
    });

    test('rejects empty and malformed email addresses', () {
      expect(InputValidator.validateEmail(''), isNotNull);
      expect(InputValidator.validateEmail('not-an-email'), isNotNull);
      expect(InputValidator.validateEmail('admin@'), isNotNull);
    });

    test('trims surrounding whitespace before validating', () {
      expect(InputValidator.validateEmail('  admin@example.com  '), isNull);
    });
  });
}
