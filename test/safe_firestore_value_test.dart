import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/safe_firestore_value.dart';

void main() {
  group('SafeFirestoreValue.timestamp', () {
    test('accepts common Firestore and client timestamp shapes', () {
      final date = DateTime.utc(2026, 6, 6, 10, 30);
      final millis = date.millisecondsSinceEpoch;

      expect(
        SafeFirestoreValue.timestamp(Timestamp.fromDate(date))
            ?.millisecondsSinceEpoch,
        millis,
      );
      expect(
          SafeFirestoreValue.timestamp(date)?.millisecondsSinceEpoch, millis);
      expect(
          SafeFirestoreValue.timestamp(millis)?.millisecondsSinceEpoch, millis);
      expect(SafeFirestoreValue.timestamp('$millis')?.millisecondsSinceEpoch,
          millis);
      expect(
        SafeFirestoreValue.timestamp(date.toIso8601String())
            ?.millisecondsSinceEpoch,
        millis,
      );
    });

    test('returns null for missing or malformed timestamps', () {
      expect(SafeFirestoreValue.timestamp(null), isNull);
      expect(SafeFirestoreValue.timestamp(''), isNull);
      expect(SafeFirestoreValue.timestamp('not-a-date'), isNull);
      expect(SafeFirestoreValue.timestamp(<String, Object?>{}), isNull);
    });
  });

  group('SafeFirestoreValue.number', () {
    test('accepts numbers and numeric strings', () {
      expect(SafeFirestoreValue.number(12), 12);
      expect(SafeFirestoreValue.number(12.5), 12.5);
      expect(SafeFirestoreValue.number('42.75'), 42.75);
    });

    test('falls back for malformed or non-finite values', () {
      expect(SafeFirestoreValue.number(null, fallback: 9), 9);
      expect(SafeFirestoreValue.number('bad', fallback: 9), 9);
      expect(SafeFirestoreValue.number(double.nan, fallback: 9), 9);
      expect(SafeFirestoreValue.number(double.infinity, fallback: 9), 9);
    });
  });

  test('stringList trims, dedupes, and ignores blanks', () {
    expect(
      SafeFirestoreValue.stringList([' a ', '', 'b', 'a', 9]),
      ['a', 'b', '9'],
    );
    expect(SafeFirestoreValue.stringList('single'), ['single']);
    expect(SafeFirestoreValue.stringList(null), isEmpty);
  });

  test('stringMap accepts dynamic maps safely', () {
    expect(
      SafeFirestoreValue.stringMap({1: 'one', 'two': 2}),
      {'1': 'one', 'two': 2},
    );
    expect(SafeFirestoreValue.stringMap(null), isEmpty);
  });
}
