import 'package:cloud_firestore/cloud_firestore.dart';

import '../../utils/unit_utils.dart';

class SupplierItemPrice {
  final String id;
  final String supplierId;
  final String supplierName;
  final String ingredientId;
  final String ingredientName;
  final List<String> branchIds;
  final String purchaseUnit;
  final String stockUnit;
  final double conversionFactorToStockUnit;
  final double pricePerPurchaseUnit;
  final double normalizedUnitCost;
  final String currency;
  final double minOrderQty;
  final int leadTimeDays;
  final DateTime? validFrom;
  final DateTime? validTo;
  final bool isActive;
  final String vendorSku;
  final String notes;
  final String source;
  final DateTime? updatedAt;
  final String updatedBy;

  const SupplierItemPrice({
    required this.id,
    required this.supplierId,
    required this.supplierName,
    required this.ingredientId,
    required this.ingredientName,
    required this.branchIds,
    required this.purchaseUnit,
    required this.stockUnit,
    required this.conversionFactorToStockUnit,
    required this.pricePerPurchaseUnit,
    required this.normalizedUnitCost,
    this.currency = 'QAR',
    this.minOrderQty = 0,
    this.leadTimeDays = 0,
    this.validFrom,
    this.validTo,
    this.isActive = true,
    this.vendorSku = '',
    this.notes = '',
    this.source = 'manual',
    this.updatedAt,
    this.updatedBy = '',
  });

  factory SupplierItemPrice.fromMap(String id, Map<String, dynamic> data) {
    final conversion = _doubleValue(data['conversionFactorToStockUnit'], 1);
    final price = _doubleValue(data['pricePerPurchaseUnit'], 0);
    final normalized = _doubleValue(
      data['normalizedUnitCost'],
      conversion > 0 ? price / conversion : price,
    );
    return SupplierItemPrice(
      id: id,
      supplierId: data['supplierId']?.toString() ?? '',
      supplierName: data['supplierName']?.toString() ?? '',
      ingredientId: data['ingredientId']?.toString() ?? '',
      ingredientName: data['ingredientName']?.toString() ?? '',
      branchIds: _stringList(data['branchIds']),
      purchaseUnit: UnitUtils.normalize(data['purchaseUnit']?.toString()),
      stockUnit: UnitUtils.normalize(data['stockUnit']?.toString()),
      conversionFactorToStockUnit: conversion,
      pricePerPurchaseUnit: price,
      normalizedUnitCost: normalized,
      currency: data['currency']?.toString() ?? 'QAR',
      minOrderQty: _doubleValue(data['minOrderQty'], 0),
      leadTimeDays: _intValue(data['leadTimeDays']),
      validFrom: _dateValue(data['validFrom']),
      validTo: _dateValue(data['validTo']),
      isActive: data['isActive'] != false,
      vendorSku: data['vendorSku']?.toString() ?? '',
      notes: data['notes']?.toString() ?? '',
      source: data['source']?.toString() ?? 'manual',
      updatedAt: _dateValue(data['updatedAt']),
      updatedBy: data['updatedBy']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toMap({bool includeCreatedAt = false}) {
    final conversion =
        conversionFactorToStockUnit > 0 ? conversionFactorToStockUnit : 1.0;
    final normalized = normalizedUnitCost > 0
        ? normalizedUnitCost
        : pricePerPurchaseUnit / conversion;
    final cleanPurchaseUnit = UnitUtils.normalize(purchaseUnit);
    final cleanStockUnit = UnitUtils.normalize(stockUnit);
    return {
      'supplierId': supplierId,
      'supplierName': supplierName,
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'branchIds': branchIds,
      'purchaseUnit':
          cleanPurchaseUnit.isEmpty ? purchaseUnit : cleanPurchaseUnit,
      'stockUnit': cleanStockUnit.isEmpty ? stockUnit : cleanStockUnit,
      'conversionFactorToStockUnit': conversion,
      'pricePerPurchaseUnit': pricePerPurchaseUnit,
      'normalizedUnitCost': normalized,
      'currency': currency.isEmpty ? 'QAR' : currency,
      'minOrderQty': minOrderQty,
      'leadTimeDays': leadTimeDays,
      'validFrom': validFrom == null ? null : Timestamp.fromDate(validFrom!),
      'validTo': validTo == null ? null : Timestamp.fromDate(validTo!),
      'isActive': isActive,
      'vendorSku': vendorSku,
      'notes': notes,
      'source': source.isEmpty ? 'manual' : source,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': updatedBy,
      'dedupeKey': dedupeKey,
      if (includeCreatedAt) 'createdAt': FieldValue.serverTimestamp(),
    };
  }

  String get dedupeKey =>
      '${supplierId.trim()}|${ingredientId.trim()}|${UnitUtils.normalize(purchaseUnit).toLowerCase()}|${minOrderQty.toStringAsFixed(3)}';

  bool matchesBranches(Iterable<String> filterBranchIds) {
    final filter = filterBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (filter.isEmpty || branchIds.isEmpty) return true;
    return branchIds.any(filter.contains);
  }

  bool get hasValidConversion => conversionFactorToStockUnit > 0;

  bool isDateValid(DateTime now) {
    if (validFrom != null && now.isBefore(validFrom!)) return false;
    if (validTo != null && now.isAfter(validTo!)) return false;
    return true;
  }

  bool canAutoSelect({
    required DateTime now,
    required double requestedQty,
    required Iterable<String> branchIds,
  }) {
    return isActive &&
        matchesBranches(branchIds) &&
        hasValidConversion &&
        isDateValid(now) &&
        (minOrderQty <= 0 || requestedQty + 0.0001 >= minOrderQty);
  }

  Map<String, dynamic> toComparisonMap({
    required int supplierRating,
    double supplierRatingAvg = 0,
    double etaRatingAvg = 0,
    double qualityRatingAvg = 0,
    int ratingCount = 0,
    required bool recommended,
    required String warning,
  }) {
    return {
      'supplierPriceListId': id,
      'supplierId': supplierId,
      'supplierName': supplierName,
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'purchaseUnit': purchaseUnit,
      'stockUnit': stockUnit,
      'conversionFactorToStockUnit': conversionFactorToStockUnit,
      'pricePerPurchaseUnit': pricePerPurchaseUnit,
      'normalizedUnitCost': normalizedUnitCost,
      'currency': currency,
      'minOrderQty': minOrderQty,
      'leadTimeDays': leadTimeDays,
      'validFrom': validFrom?.toIso8601String(),
      'validTo': validTo?.toIso8601String(),
      'supplierRating': supplierRating,
      'supplierRatingAvg': supplierRatingAvg,
      'etaRatingAvg': etaRatingAvg,
      'qualityRatingAvg': qualityRatingAvg,
      'ratingCount': ratingCount,
      'isActive': isActive,
      'recommended': recommended,
      'warning': warning,
      'vendorSku': vendorSku,
    };
  }

  SupplierItemPrice copyWith({
    String? id,
    String? supplierId,
    String? supplierName,
    String? ingredientId,
    String? ingredientName,
    List<String>? branchIds,
    String? purchaseUnit,
    String? stockUnit,
    double? conversionFactorToStockUnit,
    double? pricePerPurchaseUnit,
    double? normalizedUnitCost,
    String? currency,
    double? minOrderQty,
    int? leadTimeDays,
    DateTime? validFrom,
    DateTime? validTo,
    bool? isActive,
    String? vendorSku,
    String? notes,
    String? source,
    DateTime? updatedAt,
    String? updatedBy,
  }) {
    return SupplierItemPrice(
      id: id ?? this.id,
      supplierId: supplierId ?? this.supplierId,
      supplierName: supplierName ?? this.supplierName,
      ingredientId: ingredientId ?? this.ingredientId,
      ingredientName: ingredientName ?? this.ingredientName,
      branchIds: branchIds ?? this.branchIds,
      purchaseUnit: purchaseUnit ?? this.purchaseUnit,
      stockUnit: stockUnit ?? this.stockUnit,
      conversionFactorToStockUnit:
          conversionFactorToStockUnit ?? this.conversionFactorToStockUnit,
      pricePerPurchaseUnit: pricePerPurchaseUnit ?? this.pricePerPurchaseUnit,
      normalizedUnitCost: normalizedUnitCost ?? this.normalizedUnitCost,
      currency: currency ?? this.currency,
      minOrderQty: minOrderQty ?? this.minOrderQty,
      leadTimeDays: leadTimeDays ?? this.leadTimeDays,
      validFrom: validFrom ?? this.validFrom,
      validTo: validTo ?? this.validTo,
      isActive: isActive ?? this.isActive,
      vendorSku: vendorSku ?? this.vendorSku,
      notes: notes ?? this.notes,
      source: source ?? this.source,
      updatedAt: updatedAt ?? this.updatedAt,
      updatedBy: updatedBy ?? this.updatedBy,
    );
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((entry) => entry.toString().trim())
          .where((entry) => entry.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static double _doubleValue(dynamic value, double fallback) {
    if (value is num) return value.toDouble();
    final parsed = double.tryParse(value?.toString().replaceAll(',', '') ?? '');
    return parsed ?? fallback;
  }

  static int _intValue(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String && value.trim().isNotEmpty) {
      return DateTime.tryParse(value.trim());
    }
    return null;
  }
}
