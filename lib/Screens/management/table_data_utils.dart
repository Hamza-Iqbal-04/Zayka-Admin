class TableDataUtils {
  TableDataUtils._();

  static const int defaultSeats = 4;
  static const int minSeats = 1;
  static const int maxSeats = 99;

  static Map<String, dynamic> tablesFromBranch(Map<String, dynamic> data) {
    final merged = <String, dynamic>{};

    void merge(dynamic raw) {
      if (raw is! Map) return;
      raw.forEach((key, value) {
        final tableId = key.toString().trim();
        if (tableId.isEmpty) return;
        merged[tableId] = tableMap(value);
      });
    }

    merge(data['tables']);
    merge(data['Tables']);
    return merged;
  }

  static Map<String, dynamic> tableMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return Map<String, dynamic>.from(raw);
    if (raw is Map) return raw.map((key, value) => MapEntry('$key', value));
    return <String, dynamic>{};
  }

  static String name(String tableId, Map<String, dynamic> data) {
    final raw = data['name'] ?? data['label'] ?? data['tableName'];
    final value = raw?.toString().trim() ?? '';
    return value.isEmpty ? 'Table $tableId' : value;
  }

  static int seats(Map<String, dynamic> data, {int fallback = defaultSeats}) {
    return parseSeats(
          data['seats'] ??
              data['capacity'] ??
              data['seatCount'] ??
              data['tableCapacity'] ??
              data['maxSeats'] ??
              data['covers'] ??
              data['pax'] ??
              data['guests'],
        ) ??
        fallback.clamp(minSeats, maxSeats);
  }

  static int? parseSeats(dynamic value) {
    if (value is int) return _normalizeSeatCount(value);
    if (value is num) return _normalizeSeatCount(value.round());
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return null;
    final direct = int.tryParse(text);
    if (direct != null) return _normalizeSeatCount(direct);
    final match = RegExp(r'\d+').firstMatch(text);
    if (match == null) return null;
    return _normalizeSeatCount(int.tryParse(match.group(0) ?? ''));
  }

  static int? _normalizeSeatCount(int? value) {
    if (value == null || value < minSeats) return null;
    return value.clamp(minSeats, maxSeats);
  }

  static String seatLabel(int seats) => seats == 1 ? '1 seat' : '$seats seats';

  static String zone(Map<String, dynamic> data) {
    final value = (data['zone'] ?? data['floor'] ?? 'Main').toString().trim();
    return value.isEmpty ? 'Main' : value;
  }

  static String normalizeShape(dynamic raw) {
    final value = raw?.toString().trim().toLowerCase() ?? '';
    if (value == 'round' || value == 'circle') return 'circle';
    if (value == 'sofa' || value == 'booth') return 'booth';
    if (value == 'corner_booth' || value == 'corner_sofa') {
      return 'corner_sofa';
    }
    if (value == 'bar_stool' || value == 'stool') return 'bar_stool';
    if (value == 'square' || value == 'oval' || value == 'rectangle') {
      return value;
    }
    return 'rectangle';
  }

  static String normalizeStatus(dynamic raw) {
    final value = raw?.toString().trim().toLowerCase() ?? '';
    switch (value) {
      case 'reserved':
      case 'occupied':
      case 'available':
        return value;
      case 'dirty':
      case 'cleaning':
      case 'needs_cleaning':
      case 'needs cleaning':
      case 'needs_bussing':
      case 'needs bussing':
      case 'bussing':
        return 'dirty';
      case 'seated':
      case 'in_use':
      case 'in use':
        return 'occupied';
      default:
        return 'available';
    }
  }

  static bool hasActiveOrderReference(Map<String, dynamic> data) {
    final currentOrderId = data['currentOrderId']?.toString().trim() ?? '';
    final orderId = data['orderId']?.toString().trim() ?? '';
    return currentOrderId.isNotEmpty || orderId.isNotEmpty;
  }
}
