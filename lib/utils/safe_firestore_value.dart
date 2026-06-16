import 'package:cloud_firestore/cloud_firestore.dart';

class SafeFirestoreValue {
  const SafeFirestoreValue._();

  static DateTime? timestamp(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is num) {
      return _dateFromMillis(value.toInt());
    }
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    final millis = int.tryParse(text);
    if (millis != null) return _dateFromMillis(millis);
    return DateTime.tryParse(text);
  }

  static double number(dynamic value, {double fallback = 0}) {
    if (value == null) return fallback;
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed : fallback;
    }
    final parsed = double.tryParse(value.toString().trim());
    return parsed != null && parsed.isFinite ? parsed : fallback;
  }

  static List<String> stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .where((item) => item != null)
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? const <String>[] : <String>[text];
  }

  static Map<String, dynamic> stringMap(dynamic value) {
    if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
    if (value is Map) {
      return value.map(
        (key, mapValue) => MapEntry(key.toString(), mapValue),
      );
    }
    return const <String, dynamic>{};
  }

  static String text(dynamic value, {String fallback = ''}) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? fallback : text;
  }

  static DateTime? _dateFromMillis(int millis) {
    try {
      return DateTime.fromMillisecondsSinceEpoch(millis);
    } catch (_) {
      return null;
    }
  }
}
