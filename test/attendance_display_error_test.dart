import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/staff_service.dart';

void main() {
  group('StaffService.displayError sanitization and unwrapping', () {
    test('unwraps converted Future containing already clocked in', () {
      final error = Exception(
          'Dart exception thrown from converted Future: FirebaseFunctionsException: [already-exists] Staff member is already clocked in.');
      final result = StaffService.displayError(error);
      expect(result, equals('This staff member is already clocked in.'));
    });

    test('unwraps converted Future containing already clocked out', () {
      final error = Exception(
          'Dart exception thrown from converted Future: already clocked out for today');
      final result = StaffService.displayError(error);
      expect(result, contains('already clocked out'));
    });

    test('unwraps converted Future containing approved leave', () {
      final error = Exception(
          'Dart exception thrown from converted Future: Staff member has an approved leave record (approved_leave)');
      final result = StaffService.displayError(error);
      expect(result, contains('approved leave request'));
    });

    test('unwraps converted Future containing not scheduled', () {
      final error = Exception(
          'Dart exception thrown from converted Future: Staff member is not scheduled to work today.');
      final result = StaffService.displayError(error);
      expect(result, contains('not scheduled'));
    });

    test('replaces generic converted Future runtime error with friendly message', () {
      final error = Exception('Dart exception thrown from converted Future: [object Object]');
      final result = StaffService.displayError(error);
      expect(result, contains('Unable to complete attendance action due to a temporary connection or service interruption'));
      expect(result.toLowerCase(), isNot(contains('converted future')));
      expect(result.toLowerCase(), isNot(contains('dart exception')));
      expect(result.toLowerCase(), isNot(contains('[object')));
    });

    test('replaces plain Dart exception thrown from converted Future with friendly message', () {
      final error = Exception('Dart exception thrown from converted Future.');
      final result = StaffService.displayError(error);
      expect(result, contains('Unable to complete attendance action due to a temporary connection or service interruption'));
      expect(result.toLowerCase(), isNot(contains('converted future')));
      expect(result.toLowerCase(), isNot(contains('dart exception')));
    });

    test('unwraps converted Future containing permission-denied', () {
      final error = Exception(
          'Dart exception thrown from converted Future: FirebaseError: [code=permission-denied]: Missing or insufficient permissions.');
      final result = StaffService.displayError(error);
      expect(result, equals('Permission denied. Please contact your administrator.'));
      expect(result.toLowerCase(), isNot(contains('converted future')));
    });

    test('handles null error gracefully', () {
      final result = StaffService.displayError(null);
      expect(result, equals('An unexpected error occurred.'));
    });
  });
}
