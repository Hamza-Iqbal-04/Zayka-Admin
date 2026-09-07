import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../../../Widgets/TimeUtils.dart';
import '../../../../../services/aggregators/aggregator_service.dart';

class KdsData {
  const KdsData._();

  static List<Map<String, dynamic>> mapList(dynamic value) {
    final Iterable<dynamic> rows;
    if (value is Map) {
      rows = value.values;
    } else if (value is Iterable) {
      rows = value;
    } else {
      return const <Map<String, dynamic>>[];
    }

    final result = <Map<String, dynamic>>[];
    for (final item in rows) {
      if (item is Map) {
        result.add(Map<String, dynamic>.from(item));
      }
    }
    return result;
  }

  static List<String> addonLabels(dynamic value) {
    final Iterable<dynamic> rows;
    if (value is Map) {
      final name = value['name']?.toString().trim() ?? value['title']?.toString().trim() ?? '';
      final rawCount = value['count'] ?? value['quantity'] ?? value['qty'] ?? 1;
      final count = (rawCount is num)
          ? rawCount.toInt()
          : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
      final prefix = count > 1 ? '${count}x ' : '';
      if (name.isNotEmpty) return ['$prefix$name'];
      rows = value.values;
    } else if (value is Iterable) {
      rows = value;
    } else {
      return const <String>[];
    }

    final labels = <String>[];
    for (final addon in rows) {
      if (addon is Map) {
        final name = addon['name']?.toString().trim() ?? addon['title']?.toString().trim() ?? '';
        final rawCount = addon['count'] ?? addon['quantity'] ?? addon['qty'] ?? 1;
        final count = (rawCount is num)
            ? rawCount.toInt()
            : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
        final prefix = count > 1 ? '${count}x ' : '';
        if (name.isNotEmpty) labels.add('$prefix$name');
      } else {
        final label = addon?.toString().trim() ?? '';
        if (label.isNotEmpty) labels.add(label);
      }
    }
    return labels;
  }

  static List<dynamic> list(dynamic value) {
    if (value is Iterable) return List<dynamic>.from(value);
    return const <dynamic>[];
  }

  static int intValue(dynamic value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) {
      final trimmed = value.trim();
      return int.tryParse(trimmed) ??
          double.tryParse(trimmed)?.toInt() ??
          fallback;
    }
    return fallback;
  }

  static DateTime? dateTime(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    try {
      final converted = (value as dynamic).toDate();
      if (converted is DateTime) return converted;
    } catch (_) {
      // Ignore malformed legacy timestamps.
    }
    return null;
  }

  static int elapsedMinutes(dynamic timestamp, {DateTime? now}) {
    final date = dateTime(timestamp);
    if (date == null) return 0;
    final elapsed = (now ?? TimeUtils.nowQatar()).difference(date).inMinutes;
    return elapsed < 0 ? 0 : elapsed;
  }

  static String source(Map<String, dynamic> data) {
    final source = AggregatorService.sourceFromOrder(data);
    return source.isNotEmpty ? source : (data['source']?.toString() ?? 'app');
  }
}
