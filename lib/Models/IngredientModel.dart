import 'package:cloud_firestore/cloud_firestore.dart';
import 'inventory/stock_status.dart';
import '../utils/perishable_batch_utils.dart';

class IngredientModel {
  final String id;
  final List<String> branchIds;
  final String name;
  final String? nameAr;
  final String category;
  final String unit;
  final double costPerUnit;
  final Map<String, double> branchStocks;
  final Map<String, double> branchMinThresholds;
  final Map<String, double> branchReservedStocks;
  final Map<String, double> branchInTransitStocks;
  final Map<String, double> branchParLevels;
  final Map<String, List<Map<String, dynamic>>> branchExpiryBatches;
  final List<String> supplierIds;
  final List<String> allergenTags;
  final bool isPerishable;
  final int? shelfLifeDays;
  final DateTime? expiryDate;
  final String? imageUrl;
  final String? barcode;
  final String? sku;
  final bool isActive;
  final bool
      isGlobal; // ✅ true = visible to all branches (shared across network)
  final DateTime createdAt;
  final DateTime updatedAt;
  final double yieldPercent;
  final int? shelfLifeHours;
  final String? purchaseUnit;
  final double? purchaseUnitSize;
  final int? reorderLeadTimeDays;
  final String? storageTemp;
  final List<String> certifications;
  final String? storageZone;
  final String? brand;
  final Map<String, String> supplierProductCodes;
  final String? notes;

  const IngredientModel({
    required this.id,
    required this.branchIds,
    required this.name,
    this.nameAr,
    required this.category,
    required this.unit,
    required this.costPerUnit,
    required this.branchStocks,
    required this.branchMinThresholds,
    this.branchReservedStocks = const {},
    this.branchInTransitStocks = const {},
    this.branchParLevels = const {},
    this.branchExpiryBatches = const {},
    required this.supplierIds,
    required this.allergenTags,
    required this.isPerishable,
    this.shelfLifeDays,
    this.expiryDate,
    this.imageUrl,
    this.barcode,
    this.sku,
    required this.isActive,
    this.isGlobal = false,
    required this.createdAt,
    required this.updatedAt,
    this.yieldPercent = 100.0,
    this.shelfLifeHours,
    this.purchaseUnit,
    this.purchaseUnitSize,
    this.reorderLeadTimeDays,
    this.storageTemp,
    this.certifications = const [],
    this.storageZone,
    this.brand,
    this.supplierProductCodes = const {},
    this.notes,
  });

  // ─── Stock & cost status helpers ──────────────────────────────────────────
  double get safeCostPerUnit =>
      costPerUnit.isFinite && costPerUnit > 0 ? costPerUnit : 0.0;

  /// Effective prep/trim yield percentage guaranteed in (0, 100].
  double get effectiveYieldPercent =>
      (yieldPercent.isFinite && yieldPercent > 0 && yieldPercent <= 100)
          ? yieldPercent
          : 100.0;

  /// Multiplier in (0, 1] used to scale net recipe quantities up to gross stock.
  double get effectiveYieldFactor => effectiveYieldPercent / 100.0;

  /// Yield-adjusted cost per stock unit (cost of 1 usable unit after trim loss).
  double get effectiveCostPerUnit => safeCostPerUnit / effectiveYieldFactor;

  double get currentStock =>
      branchStocks.values.fold(0.0, (sum, val) => sum + (val.isFinite ? val : 0.0));
  double get totalStock => currentStock;
  double getStock(String branchId) => branchStocks[branchId] ?? 0.0;
  double getMinThreshold(String branchId) =>
      branchMinThresholds[branchId] ?? 0.0;
  double getReserved(String branchId) => branchReservedStocks[branchId] ?? 0.0;
  double getInTransit(String branchId) =>
      branchInTransitStocks[branchId] ?? 0.0;
  double getParLevel(String branchId) => branchParLevels[branchId] ?? 0.0;

  double getStockForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getStock(id));
  }

  double getMinThresholdForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getMinThreshold(id));
  }

  double getReservedForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getReserved(id));
  }

  double getAvailableForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getAvailable(id));
  }

  bool isOutOfStockForBranches(List<String> bIds) {
    return getAvailableForBranches(bIds) <= 0;
  }

  bool isLowStockForBranches(List<String> bIds) {
    final available = getAvailableForBranches(bIds);
    final threshold = getMinThresholdForBranches(bIds);
    return available > 0 && available <= threshold;
  }

  DateTime? getEarliestExpiryDate(String branchId) {
    if (!isPerishable) return null;

    if (branchExpiryBatches.isNotEmpty) {
      DateTime? earliest;
      final batches = branchExpiryBatches[branchId] ?? [];
      for (final b in batches) {
        final d = _safeDate(b['expiryDate']);
        final q = _safeDouble(b['quantity']);
        if (d != null && q > 0) {
          if (earliest == null || d.isBefore(earliest)) {
            earliest = d;
          }
        }
      }
      if (earliest != null) return earliest;
    }

    return expiryDate;
  }

  DateTime? getEarliestExpiryDateForBranches(List<String> bIds) {
    if (!isPerishable) return null;
    DateTime? earliest;
    for (final branchId in bIds) {
      final date = getEarliestExpiryDate(branchId);
      if (date != null) {
        if (earliest == null || date.isBefore(earliest)) {
          earliest = date;
        }
      }
    }
    return earliest ?? expiryDate;
  }

  int getActiveBatchCount(String branchId) {
    if (!isPerishable) return 0;
    final batches = branchExpiryBatches[branchId] ?? const [];
    return batches.where((b) => _safeDouble(b['quantity']) > 1e-6).length;
  }

  int getActiveBatchCountForBranches(List<String> bIds) {
    if (!isPerishable) return 0;
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0, (sum, id) => sum + getActiveBatchCount(id));
  }

  /// Available = On-hand − Reserved. This is what can actually be used/sold.
  double getAvailable(String branchId) {
    final onHand = getUsableStock(branchId);
    final reserved = getReserved(branchId);
    return (onHand - reserved).clamp(0.0, double.infinity);
  }

  double getUsableStock(String branchId) {
    if (!isPerishable) return getStock(branchId);
    return PerishableBatchUtils.usableQuantity(
      branchExpiryBatches[branchId] ?? const [],
    );
  }

  double getUsableStockForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getUsableStock(id));
  }

  double getExpiredStock(String branchId) {
    if (!isPerishable) return 0.0;
    return PerishableBatchUtils.stats(
      branchExpiryBatches[branchId] ?? const [],
    ).expiredQuantity;
  }

  double getExpiredStockForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getExpiredStock(id));
  }

  double getUnknownExpiryStock(String branchId) {
    if (!isPerishable) return 0.0;
    if (expiryDate != null) return 0.0;
    return PerishableBatchUtils.stats(
      branchExpiryBatches[branchId] ?? const [],
    ).unknownExpiryQuantity;
  }

  double getUnknownExpiryStockForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getUnknownExpiryStock(id));
  }

  double getExpiringSoonStock(String branchId) {
    if (!isPerishable) return 0.0;
    return PerishableBatchUtils.stats(
      branchExpiryBatches[branchId] ?? const [],
    ).expiringSoonQuantity;
  }

  double getExpiringSoonStockForBranches(List<String> bIds) {
    final effective = _effectiveBranchIds(bIds);
    return effective.fold(0.0, (sum, id) => sum + getExpiringSoonStock(id));
  }

  /// Full stock breakdown for a branch — used in the Global Visibility screen.
  StockBreakdown getStockBreakdown(String branchId, {String branchName = ''}) {
    final onHand = getStock(branchId);
    final usable = getUsableStock(branchId);
    final reserved = getReserved(branchId);
    final inTransit = getInTransit(branchId);
    final available = (usable - reserved).clamp(0.0, double.infinity);
    final par = getParLevel(branchId);
    final reorder = getMinThreshold(branchId);

    StockStatus status;
    if (usable <= 0) {
      status = StockStatus.outOfStock;
    } else if (available <= 0) {
      status = StockStatus.critical;
    } else if (reorder > 0 && available <= reorder) {
      status = StockStatus.low;
    } else if (par > 0 && available < par) {
      status = StockStatus.belowPar;
    } else if (par > 0 && available > par * 1.5) {
      status = StockStatus.overstocked;
    } else {
      status = StockStatus.normal;
    }

    return StockBreakdown(
      branchId: branchId,
      branchName: branchName,
      onHand: onHand,
      reserved: reserved,
      inTransit: inTransit,
      available: available,
      usable: usable,
      expired: getExpiredStock(branchId),
      unknownExpiry: getUnknownExpiryStock(branchId),
      expiringSoon: getExpiringSoonStock(branchId),
      parLevel: par,
      reorderPoint: reorder,
      status: status,
    );
  }

  /// Whether stock is at or below PAR level for a branch.
  bool isAtOrBelowPar(String branchId) {
    final par = getParLevel(branchId);
    if (par <= 0) return false;
    return getAvailable(branchId) <= par;
  }

  /// Available = On-hand − Reserved. Reservation-aware out-of-stock check.
  /// This ensures bulk order reservations properly reduce sellable stock.
  bool isOutOfStock(String branchId) => getAvailable(branchId) <= 0;
  bool isLowStock(String branchId) =>
      getAvailable(branchId) > 0 &&
      getAvailable(branchId) <= getMinThreshold(branchId);

  /// Returns true if ANY of the given branches has this ingredient out of stock.
  /// Used for alert counts so that a per-branch stockout isn't hidden by
  /// aggregation with other branches.
  bool isOutOfStockInAnyBranch(List<String> branchIds) {
    final effective = _effectiveBranchIds(branchIds);
    if (effective.isEmpty) return false;

    // Only check branches where this ingredient is actually assigned
    final relevant =
        effective.where((id) => this.branchIds.contains(id)).toList();
    if (relevant.isEmpty) return false;

    return relevant.any((bId) => getAvailable(bId) <= 0);
  }

  /// Returns true if ANY of the given branches has this ingredient at low stock.
  bool isLowStockInAnyBranch(List<String> branchIds) {
    final effective = _effectiveBranchIds(branchIds);
    if (effective.isEmpty) return false;

    // Only check branches where this ingredient is actually assigned
    final relevant =
        effective.where((id) => this.branchIds.contains(id)).toList();
    if (relevant.isEmpty) return false;

    return relevant.any((bId) {
      final s = getAvailable(bId);
      final t = getMinThreshold(bId);
      return s > 0 && t > 0 && s <= t;
    });
  }

  /// Returns per-branch stock status map for UI display.
  /// Each entry is branchId → 'out' | 'low' | 'ok'.
  Map<String, String> getPerBranchStockStatus(List<String> branchIds) {
    final effective = _effectiveBranchIds(branchIds);
    final result = <String, String>{};
    for (final bId in effective) {
      final s = getAvailable(bId);
      final t = getMinThreshold(bId);
      if (s <= 0) {
        result[bId] = 'out';
      } else if (t > 0 && s <= t) {
        result[bId] = 'low';
      } else {
        result[bId] = 'ok';
      }
    }
    return result;
  }

  bool get isExpiringSoon {
    if (!isPerishable) {
      if (expiryDate == null) return false;
      final diff = expiryDate!.difference(DateTime.now()).inDays;
      return diff >= 0 && diff <= 3;
    }
    return branchExpiryBatches.values.any(
      (batches) => PerishableBatchUtils.stats(batches).expiringSoonQuantity > 0,
    );
  }

  bool get isExpired {
    if (!isPerishable) {
      if (expiryDate == null) return false;
      return expiryDate!.isBefore(DateTime.now());
    }
    return branchExpiryBatches.values.any(
      (batches) => PerishableBatchUtils.stats(batches).expiredQuantity > 0,
    );
  }

  bool isExpiringSoonForBranches(List<String> bIds) {
    return getExpiringSoonStockForBranches(bIds) > 0;
  }

  bool isExpiredForBranches(List<String> bIds) {
    return getExpiredStockForBranches(bIds) > 0;
  }

  factory IngredientModel.fromFirestore(
      DocumentSnapshot<Map<String, dynamic>> doc) {
    return IngredientModel.fromMap(doc.id, doc.data() ?? {});
  }

  factory IngredientModel.fromMap(String id, Map<String, dynamic> data) {
    // Robust branch parsing
    final bIds = _parseBranchIds(data);
    final branchStocks = _parseBranchStocks(data);

    return IngredientModel(
      id: id,
      branchIds: bIds,
      name: data['name'] as String? ?? '',
      nameAr: (data['name_ar'] ?? data['nameAr'] ?? data['arabicName']) as String?,
      category: data['category'] as String? ?? 'other',
      unit: data['unit'] as String? ?? 'pieces',
      costPerUnit: _safeDouble(data['costPerUnit']),
      branchStocks: branchStocks,
      branchMinThresholds: _parseBranchThresholds(data),
      branchReservedStocks: _parseNumMap(data, 'branchReservedStocks'),
      branchInTransitStocks: _parseNumMap(data, 'branchInTransitStocks'),
      branchParLevels: _parseNumMap(data, 'branchParLevels'),
      branchExpiryBatches: PerishableBatchUtils.parseBranchExpiryBatches(
        data,
        branchStocks: branchStocks,
      ),
      supplierIds: _stringList(data['supplierIds']),
      allergenTags: _stringList(data['allergenTags']),
      isPerishable: data['isPerishable'] as bool? ?? false,
      shelfLifeDays: _safeInt(data['shelfLifeDays']),
      expiryDate: _safeDate(data['expiryDate']),
      imageUrl: data['imageUrl'] as String?,
      barcode: data['barcode'] as String?,
      sku: data['sku'] as String?,
      isActive: data['isActive'] as bool? ?? true,
      isGlobal: data['isGlobal'] as bool? ?? false,
      createdAt: _safeDate(data['createdAt']) ?? DateTime.now(),
      updatedAt: _safeDate(data['updatedAt']) ?? DateTime.now(),
      yieldPercent: _safeYieldPercent(data['yieldPercent']),
      shelfLifeHours: _safeInt(data['shelfLifeHours']),
      purchaseUnit: data['purchaseUnit'] as String?,
      purchaseUnitSize: _safeNullablePositiveDouble(data['purchaseUnitSize']),
      reorderLeadTimeDays: _safeInt(data['reorderLeadTimeDays']),
      storageTemp: data['storageTemp'] as String?,
      certifications: _stringList(data['certifications']),
      storageZone: data['storageZone'] as String?,
      brand: data['brand'] as String?,
      supplierProductCodes: _stringMap(data['supplierProductCodes']),
      notes: data['notes'] as String?,
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      'branchIds': branchIds,
      'name': name,
      if (nameAr != null && nameAr!.isNotEmpty) 'name_ar': nameAr,
      if (nameAr != null && nameAr!.isNotEmpty) 'nameAr': nameAr,
      'category': category,
      'unit': unit,
      'costPerUnit': costPerUnit,
      'branchStocks': branchStocks,
      'branchMinThresholds': branchMinThresholds,
      'branchReservedStocks': branchReservedStocks,
      'branchInTransitStocks': branchInTransitStocks,
      'branchParLevels': branchParLevels,
      'branchExpiryBatches': _formatBranchExpiryBatches(),
      'supplierIds': supplierIds,
      'allergenTags': allergenTags,
      'isPerishable': isPerishable,
      'shelfLifeDays': shelfLifeDays,
      'expiryDate': expiryDate != null ? Timestamp.fromDate(expiryDate!) : null,
      'imageUrl': imageUrl,
      'barcode': barcode,
      'sku': sku,
      'isActive': isActive,
      'isGlobal': isGlobal,
      'createdAt': Timestamp.fromDate(createdAt),
      'updatedAt': Timestamp.fromDate(updatedAt),
      'yieldPercent': yieldPercent,
      'shelfLifeHours': shelfLifeHours,
      'purchaseUnit': purchaseUnit,
      'purchaseUnitSize': purchaseUnitSize,
      'reorderLeadTimeDays': reorderLeadTimeDays,
      'storageTemp': storageTemp,
      'certifications': certifications,
      'storageZone': storageZone,
      'brand': brand,
      'supplierProductCodes': supplierProductCodes,
      'notes': notes,
    };
  }

  IngredientModel copyWith({
    String? id,
    List<String>? branchIds,
    String? name,
    String? nameAr,
    String? category,
    String? unit,
    double? costPerUnit,
    Map<String, double>? branchStocks,
    Map<String, double>? branchMinThresholds,
    Map<String, double>? branchReservedStocks,
    Map<String, double>? branchInTransitStocks,
    Map<String, double>? branchParLevels,
    Map<String, List<Map<String, dynamic>>>? branchExpiryBatches,
    List<String>? supplierIds,
    List<String>? allergenTags,
    bool? isPerishable,
    int? shelfLifeDays,
    DateTime? expiryDate,
    String? imageUrl,
    String? barcode,
    String? sku,
    bool? isActive,
    bool? isGlobal,
    DateTime? createdAt,
    DateTime? updatedAt,
    double? yieldPercent,
    int? shelfLifeHours,
    String? purchaseUnit,
    double? purchaseUnitSize,
    int? reorderLeadTimeDays,
    String? storageTemp,
    List<String>? certifications,
    String? storageZone,
    String? brand,
    Map<String, String>? supplierProductCodes,
    String? notes,
  }) {
    return IngredientModel(
      id: id ?? this.id,
      branchIds: branchIds ?? this.branchIds,
      name: name ?? this.name,
      nameAr: nameAr ?? this.nameAr,
      category: category ?? this.category,
      unit: unit ?? this.unit,
      costPerUnit: costPerUnit ?? this.costPerUnit,
      branchStocks: branchStocks ?? Map.from(this.branchStocks),
      branchMinThresholds:
          branchMinThresholds ?? Map.from(this.branchMinThresholds),
      branchReservedStocks: branchReservedStocks ?? this.branchReservedStocks,
      branchInTransitStocks:
          branchInTransitStocks ?? this.branchInTransitStocks,
      branchParLevels: branchParLevels ?? this.branchParLevels,
      branchExpiryBatches: branchExpiryBatches ?? this.branchExpiryBatches,
      supplierIds: supplierIds ?? this.supplierIds,
      allergenTags: allergenTags ?? this.allergenTags,
      isPerishable: isPerishable ?? this.isPerishable,
      shelfLifeDays: shelfLifeDays ?? this.shelfLifeDays,
      expiryDate: expiryDate ?? this.expiryDate,
      imageUrl: imageUrl ?? this.imageUrl,
      barcode: barcode ?? this.barcode,
      sku: sku ?? this.sku,
      isActive: isActive ?? this.isActive,
      isGlobal: isGlobal ?? this.isGlobal,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      yieldPercent: yieldPercent ?? this.yieldPercent,
      shelfLifeHours: shelfLifeHours ?? this.shelfLifeHours,
      purchaseUnit: purchaseUnit ?? this.purchaseUnit,
      purchaseUnitSize: purchaseUnitSize ?? this.purchaseUnitSize,
      reorderLeadTimeDays: reorderLeadTimeDays ?? this.reorderLeadTimeDays,
      storageTemp: storageTemp ?? this.storageTemp,
      certifications: certifications ?? this.certifications,
      storageZone: storageZone ?? this.storageZone,
      brand: brand ?? this.brand,
      supplierProductCodes: supplierProductCodes ?? this.supplierProductCodes,
      notes: notes ?? this.notes,
    );
  }

  static Map<String, double> _parseBranchStocks(Map<String, dynamic> data) {
    if (data['branchStocks'] is Map) {
      final map = data['branchStocks'] as Map;
      return _doubleMap(map);
    }
    // Migration logic from old structure
    if (data['currentStock'] != null &&
        data['branchIds'] is List &&
        (data['branchIds'] as List).isNotEmpty) {
      final oldStock = _safeDouble(data['currentStock']);
      final String firstBranch = (data['branchIds'] as List).first.toString();
      return {firstBranch: oldStock};
    }
    return {};
  }

  static Map<String, double> _parseBranchThresholds(Map<String, dynamic> data) {
    if (data['branchMinThresholds'] is Map) {
      final map = data['branchMinThresholds'] as Map;
      return _doubleMap(map);
    }
    // Migration logic
    if (data['minStockThreshold'] != null &&
        data['branchIds'] is List &&
        (data['branchIds'] as List).isNotEmpty) {
      final oldThreshold = _safeDouble(data['minStockThreshold']);
      final String firstBranch = (data['branchIds'] as List).first.toString();
      return {firstBranch: oldThreshold};
    }
    return {};
  }

  /// Generic num-map parser for reserved/inTransit/parLevel fields.
  static Map<String, double> _parseNumMap(
      Map<String, dynamic> data, String key) {
    if (data[key] is Map) {
      final map = data[key] as Map;
      return _doubleMap(map);
    }
    return {};
  }

  List<String> _effectiveBranchIds(List<String> branchIds) {
    // When the caller provides explicit filter branch IDs, use ONLY those.
    // This prevents unioning with the ingredient's own branchIds which
    // would inflate aggregated stock and mask per-branch stockouts.
    final filterIds = branchIds.where((id) => id.trim().isNotEmpty).toSet();
    if (filterIds.isNotEmpty) return filterIds.toList();

    // Fallback: no filter specified — use the ingredient's own branch list.
    final resolved = <String>{}
      ..addAll(this.branchIds.where((id) => id.trim().isNotEmpty));

    if (resolved.isEmpty) {
      resolved.addAll(branchStocks.keys.where((id) => id.trim().isNotEmpty));
    }
    if (resolved.isEmpty) {
      resolved.addAll(
        branchMinThresholds.keys.where((id) => id.trim().isNotEmpty),
      );
    }

    return resolved.toList();
  }

  // --- Static lookup maps ---
  static const List<String> categories = [
    'produce',
    'dairy',
    'meat',
    'spices',
    'dry_goods',
    'beverages',
    'sub_recipe',
    'other',
  ];

  static const List<String> units = [
    'kg',
    'g',
    'L',
    'mL',
    'pieces',
    'dozen',
    'bunch',
  ];

  static const List<String> allergens = [
    'gluten',
    'dairy',
    'nuts',
    'shellfish',
    'soy',
    'eggs',
    'sesame',
  ];

  static String categoryLabel(String cat) {
    const labels = {
      'produce': 'Produce',
      'dairy': 'Dairy',
      'meat': 'Meat',
      'spices': 'Spices',
      'dry_goods': 'Dry Goods',
      'beverages': 'Beverages',
      'sub_recipe': 'Sub-Recipe / Prep Item',
      'other': 'Other',
    };
    return labels[cat] ?? cat;
  }

  static String allergenLabel(String a) {
    const labels = {
      'gluten': 'Gluten',
      'dairy': 'Dairy',
      'nuts': 'Nuts',
      'shellfish': 'Shellfish',
      'soy': 'Soy',
      'eggs': 'Eggs',
      'sesame': 'Sesame',
    };
    return labels[a] ?? a;
  }

  static List<String> _parseBranchIds(Map<String, dynamic> data) {
    final ids = <String>{};
    for (final key in const ['branchIds', 'branchids']) {
      ids.addAll(_stringList(data[key]));
    }
    return ids.toList()..sort();
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((id) => id.toString().trim())
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static Map<String, double> _doubleMap(Map map) {
    final result = <String, double>{};
    map.forEach((key, value) {
      final id = key.toString().trim();
      if (id.isEmpty) return;
      result[id] = _safeDouble(value);
    });
    return result;
  }

  static double _safeDouble(dynamic value, {double fallback = 0.0}) {
    if (value == null) return fallback;
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed : fallback;
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return fallback;
  }

  static double? _safeNullablePositiveDouble(dynamic value) {
    if (value == null) return null;
    final parsed = _safeDouble(value, fallback: double.nan);
    if (!parsed.isFinite || parsed <= 0) return null;
    return parsed;
  }

  static double _safeYieldPercent(dynamic value) {
    final parsed = _safeDouble(value, fallback: 100.0);
    if (!parsed.isFinite || parsed <= 0 || parsed > 100) return 100.0;
    return parsed;
  }

  static int? _safeInt(dynamic value) {
    if (value == null) return null;
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed.toInt() : null;
    }
    if (value is String) {
      final cleaned = value.replaceAll(',', '').trim();
      final parsed = int.tryParse(cleaned);
      if (parsed != null) return parsed;
      final parsedDouble = double.tryParse(cleaned);
      if (parsedDouble != null && parsedDouble.isFinite) {
        return parsedDouble.toInt();
      }
    }
    return null;
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  Map<String, dynamic> _formatBranchExpiryBatches() {
    final result = <String, dynamic>{};
    branchExpiryBatches.forEach((key, list) {
      result[key] = PerishableBatchUtils.formatBatches(list);
    });
    return result;
  }

  static Map<String, String> _stringMap(dynamic data) {
    if (data == null || data is! Map) return {};
    return data.map((key, value) => MapEntry(key.toString(), value.toString()));
  }
}
