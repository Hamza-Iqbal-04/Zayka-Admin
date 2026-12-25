import 'package:cloud_firestore/cloud_firestore.dart';
import '../Widgets/TimeUtils.dart';

DateTime? _parseDate(dynamic value) {
  DateTime? raw;
  if (value is Timestamp) {
    raw = value.toDate();
  } else if (value is DateTime) {
    raw = value;
  } else if (value is int) {
    raw = DateTime.fromMillisecondsSinceEpoch(value);
  } else if (value is num && value.isFinite) {
    raw = DateTime.fromMillisecondsSinceEpoch(value.toInt());
  } else if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isNotEmpty) {
      raw = DateTime.tryParse(trimmed);
    }
  }
  if (raw == null) return null;
  return TimeUtils.getRestaurantTime(raw);
}

double _parseDouble(dynamic value, {double fallback = 0.0}) {
  if (value is num) {
    final d = value.toDouble();
    return d.isFinite ? d : fallback;
  }
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    if (parsed != null && parsed.isFinite) return parsed;
  }
  return fallback;
}

double? _parseNullableDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) {
    final d = value.toDouble();
    return d.isFinite ? d : null;
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final parsed = double.tryParse(trimmed);
    return (parsed != null && parsed.isFinite) ? parsed : null;
  }
  return null;
}

int _parseInt(dynamic value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num && value.isFinite) return value.toInt();
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    if (parsed != null) return parsed;
    final asDouble = double.tryParse(value.trim());
    if (asDouble != null && asDouble.isFinite) return asDouble.toInt();
  }
  return fallback;
}

int? _parseNullableInt(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num && value.isFinite) return value.toInt();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final parsed = int.tryParse(trimmed);
    if (parsed != null) return parsed;
    final asDouble = double.tryParse(trimmed);
    return (asDouble != null && asDouble.isFinite) ? asDouble.toInt() : null;
  }
  return null;
}

bool _parseBool(dynamic value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  if (value is num) return value != 0;
  return fallback;
}

List<String> _parseStringList(dynamic value,
    {List<String> fallback = const []}) {
  if (value is Iterable) {
    return value
        .map((e) => e?.toString().trim() ?? '')
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return List<String>.from(fallback);
}

List<int>? _parseNullableIntList(dynamic value) {
  if (value is Iterable) {
    final out = <int>[];
    for (final entry in value) {
      final parsed = _parseNullableInt(entry);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }
  return null;
}

List<String> _parseBranchIds(Map<String, dynamic> map) {
  final raw = map['branchIds'] ?? map['branchids'];
  return _parseStringList(raw);
}

Map<String, bool>? _parseChannelAvailability(dynamic value) {
  if (value is Map) {
    final result = <String, bool>{};
    value.forEach((key, val) {
      final k = key?.toString().trim() ?? '';
      if (k.isNotEmpty) {
        result[k] = _parseBool(val, fallback: true);
      }
    });
    return result;
  }
  return null;
}

String _normalizeDiscountType(dynamic value, {String fallback = 'percentage'}) {
  final normalized = value?.toString().trim().toLowerCase() ?? '';
  if (normalized == 'flat' || normalized == 'fixed') return 'fixed';
  if (normalized == 'percentage' || normalized == 'percent') {
    return 'percentage';
  }
  return fallback;
}

class CouponModel {
  final String id;
  final String code;
  final String title;
  final String titleAr;
  final String description;
  final String descriptionAr;
  final String type; // "percentage" or "fixed"
  final double value;
  final double minSubtotal;
  final double maxDiscount;
  final int maxUses;
  final int maxUsesPerUser;
  final int usageCount;
  final bool active;
  final DateTime? validFrom;
  final DateTime? validUntil;
  final List<String> branchIds;
  final List<String> channelScope;
  final bool isPublic;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final String? createdBy;
  final String? updatedBy;

  const CouponModel({
    required this.id,
    required this.code,
    required this.title,
    this.titleAr = '',
    this.description = '',
    this.descriptionAr = '',
    this.type = 'percentage',
    required this.value,
    this.minSubtotal = 0.0,
    this.maxDiscount = 0.0,
    this.maxUses = 0,
    this.maxUsesPerUser = 0,
    this.usageCount = 0,
    this.active = true,
    this.validFrom,
    this.validUntil,
    this.branchIds = const [],
    this.channelScope = const ['direct_web', 'pos'],
    this.isPublic = true,
    this.createdAt,
    this.updatedAt,
    this.createdBy,
    this.updatedBy,
  });

  factory CouponModel.fromMap(Map<String, dynamic> map, String id) {
    final hasChannelScope = map['channelScope'] is Iterable;
    final rawCode = (map['code'] ?? id).toString().trim().toUpperCase();
    return CouponModel(
      id: id,
      code: rawCode,
      title: (map['title'] ?? '').toString(),
      titleAr: (map['title_ar'] ?? map['titleAr'] ?? '').toString(),
      description: (map['description'] ?? '').toString(),
      descriptionAr:
          (map['description_ar'] ?? map['descriptionAr'] ?? '').toString(),
      type: _normalizeDiscountType(map['type'], fallback: 'percentage'),
      value: _parseDouble(map['value']),
      minSubtotal: _parseDouble(map['min_subtotal'] ?? map['minSubtotal']),
      maxDiscount: _parseDouble(map['max_discount'] ?? map['maxDiscount']),
      maxUses: _parseInt(map['maxUses'] ?? map['max_uses']),
      maxUsesPerUser:
          _parseInt(map['maxUsesPerUser'] ?? map['max_uses_per_user']),
      usageCount: _parseInt(map['usageCount'] ?? map['usage_count']),
      active: _parseBool(map['active'], fallback: false),
      validFrom: _parseDate(map['valid_from'] ?? map['validFrom']),
      validUntil: _parseDate(map['valid_until'] ?? map['validUntil']),
      branchIds: _parseBranchIds(map),
      channelScope: hasChannelScope
          ? _parseStringList(map['channelScope'])
          : const ['direct_web', 'pos'],
      isPublic: _parseBool(map['isPublic'] ?? map['is_public'], fallback: true),
      createdAt: _parseDate(map['created_at'] ?? map['createdAt']),
      updatedAt: _parseDate(map['updated_at'] ?? map['updatedAt']),
      createdBy: (map['created_by'] ?? map['createdBy'])?.toString(),
      updatedBy: (map['updated_by'] ?? map['updatedBy'])?.toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'code': code,
      'title': title,
      'title_ar': titleAr,
      'description': description,
      'description_ar': descriptionAr,
      'type': _normalizeDiscountType(type, fallback: 'percentage'),
      'value': value,
      'min_subtotal': minSubtotal,
      'max_discount': maxDiscount,
      'maxUses': maxUses,
      'maxUsesPerUser': maxUsesPerUser,
      'usageCount': usageCount,
      'active': active,
      'valid_from': validFrom != null ? Timestamp.fromDate(validFrom!) : null,
      'valid_until':
          validUntil != null ? Timestamp.fromDate(validUntil!) : null,
      'branchIds': branchIds,
      'channelScope': channelScope,
      'isPublic': isPublic,
      if (createdAt != null) 'created_at': Timestamp.fromDate(createdAt!),
      if (updatedAt != null) 'updated_at': Timestamp.fromDate(updatedAt!),
      if (createdBy != null && createdBy!.isNotEmpty) 'created_by': createdBy,
      if (updatedBy != null && updatedBy!.isNotEmpty) 'updated_by': updatedBy,
    };
  }
}

class ComboModel {
  final String comboId;
  final String name;
  final String? nameAr;
  final String description;
  final String? descriptionAr;
  final String? imageUrl;
  final List<String> itemIds; // References to menu_items collection
  final double originalTotalPrice;
  final double comboPrice;
  final bool isActive;
  final bool isLimitedTime;
  final DateTime? startDate;
  final DateTime? endDate;
  final List<int>? availableDays; // 1=Mon, 7=Sun
  final int? availableStartHour;
  final int? availableEndHour;
  final int maxQuantityPerOrder;
  final int sortOrder;
  final int orderCount;
  final List<String> branchIds;
  final List<String> channelScope;
  final Map<String, bool>? channelAvailability;

  ComboModel({
    required this.comboId,
    required this.name,
    this.nameAr,
    required this.description,
    this.descriptionAr,
    this.imageUrl,
    required this.itemIds,
    required this.originalTotalPrice,
    required this.comboPrice,
    required this.isActive,
    required this.isLimitedTime,
    this.startDate,
    this.endDate,
    this.availableDays,
    this.availableStartHour,
    this.availableEndHour,
    this.maxQuantityPerOrder = 5,
    required this.sortOrder,
    this.orderCount = 0,
    required this.branchIds,
    this.channelScope = const ['direct_web', 'pos'],
    this.channelAvailability,
  });

  factory ComboModel.fromMap(Map<String, dynamic> map, String id) {
    final hasChannelScope = map['channelScope'] is Iterable;
    final rawNameAr = (map['nameAr'] ?? map['name_ar'])?.toString().trim();
    final rawDescAr =
        (map['descriptionAr'] ?? map['description_ar'])?.toString().trim();
    final rawImage = map['imageUrl']?.toString().trim();

    return ComboModel(
      comboId: id,
      name: (map['name'] ?? '').toString(),
      nameAr: (rawNameAr != null && rawNameAr.isNotEmpty) ? rawNameAr : null,
      description: (map['description'] ?? '').toString(),
      descriptionAr:
          (rawDescAr != null && rawDescAr.isNotEmpty) ? rawDescAr : null,
      imageUrl: (rawImage != null && rawImage.isNotEmpty) ? rawImage : null,
      itemIds: _parseStringList(map['itemIds']),
      originalTotalPrice: _parseDouble(map['originalTotalPrice']),
      comboPrice: _parseDouble(map['comboPrice']),
      isActive: _parseBool(map['isActive'], fallback: false),
      isLimitedTime: _parseBool(map['isLimitedTime'], fallback: false),
      startDate: _parseDate(map['startDate']),
      endDate: _parseDate(map['endDate']),
      availableDays: _parseNullableIntList(map['availableDays']),
      availableStartHour: _parseNullableInt(map['availableStartHour']),
      availableEndHour: _parseNullableInt(map['availableEndHour']),
      maxQuantityPerOrder: _parseInt(map['maxQuantityPerOrder'], fallback: 5),
      sortOrder: _parseInt(map['sortOrder'], fallback: 0),
      orderCount: _parseInt(map['orderCount'], fallback: 0),
      branchIds: _parseBranchIds(map),
      channelScope: hasChannelScope
          ? _parseStringList(map['channelScope'])
          : const ['direct_web', 'pos'],
      channelAvailability: _parseChannelAvailability(map['channelAvailability']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'comboId': comboId,
      'name': name,
      if (nameAr != null && nameAr!.isNotEmpty) 'nameAr': nameAr,
      'description': description,
      if (descriptionAr != null && descriptionAr!.isNotEmpty)
        'descriptionAr': descriptionAr,
      'imageUrl': imageUrl,
      'itemIds': itemIds,
      'originalTotalPrice': originalTotalPrice,
      'comboPrice': comboPrice,
      'isActive': isActive,
      'isLimitedTime': isLimitedTime,
      'startDate': startDate != null ? Timestamp.fromDate(startDate!) : null,
      'endDate': endDate != null ? Timestamp.fromDate(endDate!) : null,
      'availableDays': availableDays,
      'availableStartHour': availableStartHour,
      'availableEndHour': availableEndHour,
      'maxQuantityPerOrder': maxQuantityPerOrder,
      'sortOrder': sortOrder,
      'orderCount': orderCount,
      'branchIds': branchIds,
      'channelScope': channelScope,
      if (channelAvailability != null)
        'channelAvailability': channelAvailability,
    };
  }
}

class PromoSaleModel {
  final String saleId;
  final String name;
  final String? nameAr;
  final String description;
  final String? descriptionAr;
  final String imageUrl;
  final String discountType; // "percentage" or "fixed"
  final double discountValue;
  final String targetType; // "specific_items", "category", or "all"
  final List<String>? targetItemIds;
  final List<String>? targetCategoryIds;
  final DateTime startDate;
  final DateTime endDate;
  final bool isActive;
  final bool stackableWithCoupons;
  final double? minOrderValue;
  final double? maxDiscountCap;
  final int priority;
  final List<String> branchIds;
  final List<String> channelScope;

  PromoSaleModel({
    required this.saleId,
    required this.name,
    this.nameAr,
    required this.description,
    this.descriptionAr,
    required this.imageUrl,
    required this.discountType,
    required this.discountValue,
    required this.targetType,
    this.targetItemIds,
    this.targetCategoryIds,
    required this.startDate,
    required this.endDate,
    required this.isActive,
    required this.stackableWithCoupons,
    this.minOrderValue,
    this.maxDiscountCap,
    required this.priority,
    required this.branchIds,
    this.channelScope = const ['direct_web', 'pos'],
  });

  factory PromoSaleModel.fromMap(Map<String, dynamic> map, String id) {
    final now = TimeUtils.nowQatar();
    final hasChannelScope = map['channelScope'] is Iterable;
    final rawNameAr = (map['nameAr'] ?? map['name_ar'])?.toString().trim();
    final rawDescAr =
        (map['descriptionAr'] ?? map['description_ar'])?.toString().trim();

    return PromoSaleModel(
      saleId: id,
      name: (map['name'] ?? '').toString(),
      nameAr: (rawNameAr != null && rawNameAr.isNotEmpty) ? rawNameAr : null,
      description: (map['description'] ?? '').toString(),
      descriptionAr:
          (rawDescAr != null && rawDescAr.isNotEmpty) ? rawDescAr : null,
      imageUrl: (map['imageUrl'] ?? '').toString(),
      discountType:
          _normalizeDiscountType(map['discountType'], fallback: 'percentage'),
      discountValue: _parseDouble(map['discountValue']),
      targetType: (map['targetType'] ?? 'all').toString(),
      targetItemIds: map['targetItemIds'] is Iterable
          ? _parseStringList(map['targetItemIds'])
          : null,
      targetCategoryIds: map['targetCategoryIds'] is Iterable
          ? _parseStringList(map['targetCategoryIds'])
          : null,
      startDate: _parseDate(map['startDate']) ?? now,
      endDate: _parseDate(map['endDate']) ?? now,
      isActive: _parseBool(map['isActive'], fallback: false),
      stackableWithCoupons:
          _parseBool(map['stackableWithCoupons'], fallback: false),
      minOrderValue: _parseNullableDouble(map['minOrderValue']),
      maxDiscountCap: _parseNullableDouble(map['maxDiscountCap']),
      priority: _parseInt(map['priority'], fallback: 0),
      branchIds: _parseBranchIds(map),
      channelScope: hasChannelScope
          ? _parseStringList(map['channelScope'])
          : const ['direct_web', 'pos'],
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'saleId': saleId,
      'name': name,
      if (nameAr != null && nameAr!.isNotEmpty) 'nameAr': nameAr,
      'description': description,
      if (descriptionAr != null && descriptionAr!.isNotEmpty)
        'descriptionAr': descriptionAr,
      'imageUrl': imageUrl,
      'discountType':
          _normalizeDiscountType(discountType, fallback: 'percentage'),
      'discountValue': discountValue,
      'targetType': targetType,
      'targetItemIds': targetItemIds,
      'targetCategoryIds': targetCategoryIds,
      'startDate': Timestamp.fromDate(startDate),
      'endDate': Timestamp.fromDate(endDate),
      'isActive': isActive,
      'stackableWithCoupons': stackableWithCoupons,
      'minOrderValue': minOrderValue,
      'maxDiscountCap': maxDiscountCap,
      'priority': priority,
      'branchIds': branchIds,
      'channelScope': channelScope,
    };
  }
}
