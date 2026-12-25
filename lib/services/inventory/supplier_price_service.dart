import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';

import '../../Models/IngredientModel.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/supplier_item_price.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../constants.dart';
import '../core/branch_query_snapshot_helper.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/unit_utils.dart';
import '../../utils/excel_sanitizer.dart';
import '../../utils/spreadsheet_security.dart';
import '../../utils/web_download_stub.dart'
    if (dart.library.js_interop) '../../utils/web_download_web.dart';

class PriceVarianceAuditResult {
  final bool hasContractPrice;
  final bool isOverrun;
  final double priceVariancePercent;
  final double varianceAmount;

  const PriceVarianceAuditResult({
    required this.hasContractPrice,
    required this.isOverrun,
    required this.priceVariancePercent,
    required this.varianceAmount,
  });
}

class SupplierPriceImportResult {
  final int createdCount;
  final int updatedCount;
  final int skippedCount;
  final List<String> warnings;

  const SupplierPriceImportResult({
    required this.createdCount,
    required this.updatedCount,
    required this.skippedCount,
    this.warnings = const [],
  });
}

class SupplierPriceService {
  SupplierPriceService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _priceCol =>
      _db.collection(AppConstants.collectionSupplierItemPrices);

  Stream<List<SupplierItemPrice>> streamSupplierPrices(
    String supplierId,
    List<String> branchIds,
  ) {
    final cleanSupplierId = supplierId.trim();
    final cleanBranchIds = _normalizeBranchIds(branchIds);
    if (cleanSupplierId.isEmpty) return Stream.value(const []);
    final baseQuery = _priceCol.where('supplierId', isEqualTo: cleanSupplierId);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: baseQuery,
      branchIds: cleanBranchIds,
      isSuperAdmin: cleanBranchIds.isEmpty,
      operation: 'Supplier prices',
    ).map((snap) {
      final prices = snap.docs
          .map((doc) => SupplierItemPrice.fromMap(doc.id, doc.data()))
          .where((price) => price.matchesBranches(cleanBranchIds))
          .toList()
        ..sort(_comparePriceRows);
      return prices;
    });
  }

  Future<List<SupplierItemPrice>> getSupplierPrices(
    String supplierId,
    List<String> branchIds,
  ) async {
    final cleanSupplierId = supplierId.trim();
    final cleanBranchIds = _normalizeBranchIds(branchIds);
    if (cleanSupplierId.isEmpty) return const [];
    final baseQuery = _priceCol.where('supplierId', isEqualTo: cleanSupplierId);
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: baseQuery,
      branchIds: cleanBranchIds,
      isSuperAdmin: cleanBranchIds.isEmpty,
      operation: 'Supplier prices',
    );
    final prices = docs
        .map((doc) => SupplierItemPrice.fromMap(doc.id, doc.data()))
        .where((price) => price.matchesBranches(cleanBranchIds))
        .toList()
      ..sort(_comparePriceRows);
    return prices;
  }

  Stream<List<SupplierItemPrice>> streamBranchPrices(List<String> branchIds) {
    final cleanBranchIds = _normalizeBranchIds(branchIds);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: _priceCol.limit(3000),
      branchIds: cleanBranchIds,
      isSuperAdmin: cleanBranchIds.isEmpty,
      operation: 'Supplier branch prices',
    ).map((snap) {
      final prices = snap.docs
          .map((doc) => SupplierItemPrice.fromMap(doc.id, doc.data()))
          .where((price) => price.matchesBranches(cleanBranchIds))
          .toList()
        ..sort(_comparePriceRows);
      return prices;
    });
  }

  Future<List<SupplierItemPrice>> getBranchPrices(
      List<String> branchIds) async {
    final cleanBranchIds = _normalizeBranchIds(branchIds);
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: _priceCol.limit(3000),
      branchIds: cleanBranchIds,
      isSuperAdmin: cleanBranchIds.isEmpty,
      operation: 'Supplier branch prices',
    );
    return docs
        .map((doc) => SupplierItemPrice.fromMap(doc.id, doc.data()))
        .where((price) => price.matchesBranches(cleanBranchIds))
        .toList()
      ..sort(_comparePriceRows);
  }

  Future<void> savePrice(
    SupplierItemPrice price, {
    required String updatedBy,
  }) async {
    await ConnectionUtils.requireOnline(action: 'save supplier price');
    final clean = _cleanPrice(price, updatedBy: updatedBy);
    final doc = clean.id.isEmpty ? _priceCol.doc() : _priceCol.doc(clean.id);
    await doc.set(clean.toMap(includeCreatedAt: clean.id.isEmpty),
        SetOptions(merge: true));
  }

  Future<void> deletePrice(String id) async {
    await ConnectionUtils.requireOnline(action: 'delete supplier price');
    await _priceCol.doc(id).delete();
  }

  Future<SupplierPriceImportResult?> pickAndImportPriceList({
    required List<String> branchIds,
    required List<Supplier> suppliers,
    required List<IngredientModel> ingredients,
    Supplier? defaultSupplier,
    required String updatedBy,
    required void Function(String message) onProgress,
  }) async {
    await ConnectionUtils.requireOnline(action: 'import supplier prices');
    final cleanBranchIds = _normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      throw const FormatException('Select a branch before importing prices.');
    }

    onProgress('Select supplier price file');
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['csv', 'xlsx', 'xls'],
      allowMultiple: false,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final file = picked.files.single;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      throw const FormatException('Unable to read the selected file.');
    }
    if (bytes.length > 15 * 1024 * 1024) {
      throw const FormatException('The selected file is larger than 15 MB.');
    }

    onProgress('Reading ${file.name}');
    final rows = _parseRows(file.name, bytes);
    if (rows.length < 2) {
      throw const FormatException('The selected price file is empty.');
    }

    final headerMap = _buildHeaderMap(rows.first);
    final supplierIndex = _resolveHeader(headerMap, const [
      'supplier_id',
      'supplier',
      'vendor',
      'vendor_name',
      'supplier_name',
    ]);
    final ingredientIndex = _resolveHeader(headerMap, const [
      'ingredient_id',
      'ingredient',
      'item',
      'item_name',
      'ingredient_name',
    ]);
    final purchaseUnitIndex = _resolveHeader(headerMap, const [
      'purchase_unit',
      'unit',
      'vendor_unit',
    ]);
    final stockUnitIndex = _resolveHeader(headerMap, const [
      'stock_unit',
      'base_unit',
      'inventory_unit',
    ]);
    final conversionIndex = _resolveHeader(headerMap, const [
      'conversion_factor',
      'conversion_factor_to_stock_unit',
      'factor',
    ]);
    final priceIndex = _resolveHeader(headerMap, const [
      'price',
      'unit_price',
      'price_per_purchase_unit',
      'cost',
    ]);
    final minQtyIndex = _resolveHeader(headerMap, const [
      'min_qty',
      'minimum_qty',
      'min_order_qty',
      'moq',
    ]);
    final leadTimeIndex = _resolveHeader(headerMap, const [
      'lead_time_days',
      'lead_time',
      'delivery_days',
    ]);
    final validFromIndex = _resolveHeader(headerMap, const ['valid_from']);
    final validToIndex = _resolveHeader(headerMap, const ['valid_to']);
    final vendorSkuIndex = _resolveHeader(headerMap, const [
      'vendor_sku',
      'supplier_sku',
      'sku',
    ]);
    final notesIndex = _resolveHeader(headerMap, const ['notes', 'note']);

    if (ingredientIndex == null || priceIndex == null) {
      throw const FormatException(
        'Missing required columns. Include ingredient and price.',
      );
    }
    if (supplierIndex == null && defaultSupplier == null) {
      throw const FormatException(
        'Missing supplier column. Add supplier/supplier_id or import from one supplier price list panel.',
      );
    }

    final supplierLookup = _SupplierLookup(suppliers);
    final ingredientLookup = _IngredientLookup(ingredients);
    final existing = await _fetchExistingPrices(
      branchIds: cleanBranchIds,
      supplierId: defaultSupplier?.id,
    );
    final existingByKey = <String, SupplierItemPrice>{
      for (final price in existing) price.dedupeKey: price,
    };

    final warnings = <String>[];
    var created = 0;
    var updated = 0;
    var skipped = 0;
    var batch = _db.batch();
    var writes = 0;

    for (var rowIndex = 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      if (_isRowEmpty(row)) continue;

      final supplier = supplierIndex == null
          ? defaultSupplier
          : supplierLookup.find(_readString(row, supplierIndex));
      final ingredient =
          ingredientLookup.find(_readString(row, ingredientIndex));
      final price = _readDouble(row, priceIndex);

      if (supplier == null || ingredient == null || price <= 0) {
        skipped++;
        warnings.add(
          'Row ${rowIndex + 1}: skipped. Supplier, ingredient, and positive price are required.',
        );
        continue;
      }

      final ingredientUnit = UnitUtils.normalize(ingredient.unit).isEmpty
          ? 'pieces'
          : UnitUtils.normalize(ingredient.unit);
      final purchaseUnit = UnitUtils.normalize(
        _readString(row, purchaseUnitIndex).isEmpty
            ? ingredientUnit
            : _readString(row, purchaseUnitIndex),
      );
      final stockUnit = UnitUtils.normalize(
        _readString(row, stockUnitIndex).isEmpty
            ? ingredientUnit
            : _readString(row, stockUnitIndex),
      );
      if (purchaseUnit.isEmpty || stockUnit.isEmpty) {
        skipped++;
        warnings.add(
          'Row ${rowIndex + 1}: skipped. Use an approved unit: ${UnitUtils.approvedUnits.join(', ')}.',
        );
        continue;
      }
      final autoConversion = UnitUtils.conversionFactorToStockUnit(
        purchaseUnit: purchaseUnit,
        stockUnit: stockUnit,
      );
      if (autoConversion == null ||
          !UnitUtils.areCompatible(stockUnit, ingredientUnit)) {
        skipped++;
        warnings.add(
          'Row ${rowIndex + 1}: skipped. $purchaseUnit cannot be converted to ${ingredient.unit}.',
        );
        continue;
      }
      final explicitConversion = _readDouble(row, conversionIndex);
      final conversion =
          explicitConversion > 0 ? explicitConversion : autoConversion;
      if (conversion <= 0) {
        skipped++;
        warnings.add('Row ${rowIndex + 1}: skipped. Conversion must be > 0.');
        continue;
      }
      final minQty = _readDouble(row, minQtyIndex);
      final leadTime = _readInt(row, leadTimeIndex);
      if (minQty < 0 || leadTime < 0) {
        skipped++;
        warnings.add(
          'Row ${rowIndex + 1}: skipped. Min qty and lead time must be zero or greater.',
        );
        continue;
      }
      final validFrom = _readDate(row, validFromIndex);
      final validTo = _readDate(row, validToIndex);
      if (validFrom != null && validTo != null && validTo.isBefore(validFrom)) {
        skipped++;
        warnings.add(
          'Row ${rowIndex + 1}: skipped. valid_to cannot be before valid_from.',
        );
        continue;
      }
      final probeKey = SupplierItemPrice(
        id: '',
        supplierId: supplier.id,
        supplierName: supplier.companyName,
        ingredientId: ingredient.id,
        ingredientName: ingredient.name,
        branchIds: cleanBranchIds,
        purchaseUnit: purchaseUnit,
        stockUnit: stockUnit,
        conversionFactorToStockUnit: conversion,
        pricePerPurchaseUnit: price,
        normalizedUnitCost: price / conversion,
      ).dedupeKey;
      final existingPrice = existingByKey[probeKey];
      final mergedBranchIds = _normalizeBranchIds([
        ...?existingPrice?.branchIds,
        ...cleanBranchIds,
      ]);
      final imported = SupplierItemPrice(
        id: existingPrice?.id ?? '',
        supplierId: supplier.id,
        supplierName: supplier.companyName,
        ingredientId: ingredient.id,
        ingredientName: ingredient.name,
        branchIds: mergedBranchIds,
        purchaseUnit: purchaseUnit,
        stockUnit: stockUnit,
        conversionFactorToStockUnit: conversion,
        pricePerPurchaseUnit: price,
        normalizedUnitCost: price / conversion,
        currency: CurrencyFormatter.defaultSymbol.trim().isEmpty
            ? 'QAR'
            : CurrencyFormatter.defaultSymbol.trim(),
        minOrderQty: minQty,
        leadTimeDays: leadTime,
        validFrom: validFrom,
        validTo: validTo,
        vendorSku: _readString(row, vendorSkuIndex),
        notes: _readString(row, notesIndex),
        source: 'import',
        updatedBy: updatedBy,
      );
      final docRef = existingPrice == null
          ? _priceCol.doc()
          : _priceCol.doc(existingPrice.id);
      batch.set(
        docRef,
        imported.toMap(includeCreatedAt: existingPrice == null),
        SetOptions(merge: true),
      );
      existingByKey[imported.dedupeKey] =
          imported.copyWith(id: existingPrice?.id ?? docRef.id);
      existingPrice == null ? created++ : updated++;
      writes++;
      if (writes >= 400) {
        onProgress('Saving supplier prices');
        await batch.commit();
        batch = _db.batch();
        writes = 0;
      }
    }

    if (writes > 0) {
      onProgress('Finalizing supplier prices');
      await batch.commit();
    }

    return SupplierPriceImportResult(
      createdCount: created,
      updatedCount: updated,
      skippedCount: skipped,
      warnings: warnings,
    );
  }

  void downloadTemplate({Supplier? supplier}) {
    final rows = <List<dynamic>>[
      [
        'supplier',
        'ingredient',
        'purchase_unit',
        'stock_unit',
        'conversion_factor',
        'price',
        'min_qty',
        'lead_time_days',
        'valid_from',
        'valid_to',
        'vendor_sku',
        'notes',
      ],
      [
        SpreadsheetSecurity.sanitizeCell(supplier?.companyName ?? 'Vendor A'),
        SpreadsheetSecurity.sanitizeCell('Onion'),
        SpreadsheetSecurity.sanitizeCell('kg'),
        SpreadsheetSecurity.sanitizeCell('kg'),
        SpreadsheetSecurity.sanitizeCell('1'),
        SpreadsheetSecurity.sanitizeCell('5.00'),
        SpreadsheetSecurity.sanitizeCell('1'),
        SpreadsheetSecurity.sanitizeCell('1'),
        SpreadsheetSecurity.sanitizeCell('2026-01-01'),
        SpreadsheetSecurity.sanitizeCell(''),
        SpreadsheetSecurity.sanitizeCell('ONION-1KG'),
        SpreadsheetSecurity.sanitizeCell('Example row'),
      ],
    ];
    final csv = const ListToCsvConverter().convert(rows);
    downloadCsvBytes(
      utf8.encode(csv),
      supplier == null
          ? 'supplier_price_list_template.csv'
          : '${_safeFileName(supplier.companyName)}_price_list_template.csv',
    );
  }

  static List<Map<String, dynamic>> buildComparisonOptions({
    required List<SupplierItemPrice> prices,
    required Map<String, Supplier> suppliersById,
    required String ingredientId,
    String ingredientName = '',
    required List<String> branchIds,
    required double requestedQty,
    required String requestedUnit,
    int limit = 5,
  }) {
    final now = DateTime.now();
    final cleanIngredientId = ingredientId.trim();
    final cleanIngredientName = _normalizeText(ingredientName);
    final byDedupeId = <String, SupplierItemPrice>{};
    for (final price in prices) {
      if (!price.matchesBranches(branchIds)) continue;
      final idMatch = cleanIngredientId.isNotEmpty &&
          price.ingredientId == cleanIngredientId;
      final nameMatch = cleanIngredientName.isNotEmpty &&
          _normalizeText(price.ingredientName) == cleanIngredientName;
      if (idMatch || nameMatch) {
        byDedupeId[price.id] = price;
      }
    }
    final filtered = byDedupeId.values.toList();
    final warningsById = <String, String>{
      for (final price in filtered)
        price.id: comparisonWarning(
          price: price,
          supplier: suppliersById[price.supplierId],
          now: now,
          requestedQty: requestedQty,
          requestedUnit: requestedUnit,
          branchIds: branchIds,
        ),
    };
    filtered.sort((a, b) {
      final supplierA = suppliersById[a.supplierId];
      final supplierB = suppliersById[b.supplierId];
      final selectableA = (warningsById[a.id] ?? '').isEmpty;
      final selectableB = (warningsById[b.id] ?? '').isEmpty;
      if (selectableA != selectableB) return selectableA ? -1 : 1;
      final costCompare = a.normalizedUnitCost.compareTo(b.normalizedUnitCost);
      if (costCompare != 0) return costCompare;
      final ratingCompare = _supplierRatingScore(supplierB).compareTo(
        _supplierRatingScore(supplierA),
      );
      if (ratingCompare != 0) return ratingCompare;
      final leadCompare = a.leadTimeDays.compareTo(b.leadTimeDays);
      if (leadCompare != 0) return leadCompare;
      return a.supplierName.toLowerCase().compareTo(
            b.supplierName.toLowerCase(),
          );
    });

    final recommended = filtered.cast<SupplierItemPrice?>().firstWhere(
          (price) => price != null && (warningsById[price.id] ?? '').isEmpty,
          orElse: () => null,
        );

    return filtered.take(limit).map((price) {
      final supplier = suppliersById[price.supplierId];
      final warning = warningsById[price.id] ?? '';
      final comparison = price.toComparisonMap(
        supplierRating: supplier?.rating ?? 0,
        supplierRatingAvg: supplier?.ratingAvg ?? 0,
        etaRatingAvg: supplier?.etaRatingAvg ?? 0,
        qualityRatingAvg: supplier?.qualityRatingAvg ?? 0,
        ratingCount: supplier?.ratingCount ?? 0,
        recommended: recommended?.id == price.id,
        warning: warning,
      );
      comparison['suggestedPurchaseQty'] = purchaseQtyForRequest(
        price: price,
        requestedQty: requestedQty,
        requestedUnit: requestedUnit,
      );
      comparison['requestedUnit'] = requestedUnit;
      return comparison;
    }).toList();
  }

  static double _supplierRatingScore(Supplier? supplier) {
    if (supplier == null) return 0;
    return supplier.effectiveRating;
  }

  static String comparisonWarning({
    required SupplierItemPrice price,
    required Supplier? supplier,
    required DateTime now,
    required double requestedQty,
    required String requestedUnit,
    required List<String> branchIds,
  }) {
    if (supplier == null) return 'Supplier not found';
    if (!supplier.isActive) return 'Supplier inactive';
    if (!price.isActive) return 'Price inactive';
    if (!price.matchesBranches(branchIds)) return 'Not valid for this branch';
    if (!price.hasValidConversion) return 'Conversion missing';
    if (!price.isDateValid(now)) return 'Price expired or not yet valid';
    final reqUnit = UnitUtils.normalize(requestedUnit);
    final purchaseUnit = UnitUtils.normalize(price.purchaseUnit);
    final stockUnit = UnitUtils.normalize(price.stockUnit);
    if (reqUnit.isNotEmpty &&
        purchaseUnit.isNotEmpty &&
        stockUnit.isNotEmpty &&
        !UnitUtils.areCompatible(reqUnit, stockUnit)) {
      return 'Unit conversion review';
    }
    final purchaseQty = purchaseQtyForRequest(
      price: price,
      requestedQty: requestedQty,
      requestedUnit: requestedUnit,
    );
    if (price.minOrderQty > 0 && purchaseQty + 0.0001 < price.minOrderQty) {
      return 'MOQ ${price.minOrderQty.toStringAsFixed(_fraction(price.minOrderQty))} ${price.purchaseUnit}';
    }
    if (reqUnit.isNotEmpty &&
        stockUnit.isNotEmpty &&
        !UnitUtils.areCompatible(reqUnit, stockUnit)) {
      return 'Unit conversion missing';
    }
    return '';
  }

  static double purchaseQtyForRequest({
    required SupplierItemPrice price,
    required double requestedQty,
    required String requestedUnit,
  }) {
    final reqUnit = UnitUtils.normalize(requestedUnit);
    final purchaseUnit = UnitUtils.normalize(price.purchaseUnit);
    final stockUnit = UnitUtils.normalize(price.stockUnit);
    if (requestedQty <= 0) return requestedQty;
    if (reqUnit.isNotEmpty && reqUnit == purchaseUnit) return requestedQty;
    if (reqUnit.isNotEmpty && price.conversionFactorToStockUnit > 0) {
      final requestedToStock = UnitUtils.conversionFactorToStockUnit(
        purchaseUnit: reqUnit,
        stockUnit: stockUnit,
      );
      if (requestedToStock != null) {
        return (requestedQty * requestedToStock) /
            price.conversionFactorToStockUnit;
      }
    }
    return requestedQty;
  }

  /// Audits invoiced purchasing unit price against master contracted price.
  /// Flags overrun if invoice price exceeds contract price beyond [tolerancePercent].
  static PriceVarianceAuditResult auditPriceVariance({
    required double invoicedUnitCost,
    required double contractedMasterPrice,
    double tolerancePercent = 2.0,
  }) {
    if (contractedMasterPrice <= 0 || invoicedUnitCost <= 0) {
      return const PriceVarianceAuditResult(
        hasContractPrice: false,
        isOverrun: false,
        priceVariancePercent: 0.0,
        varianceAmount: 0.0,
      );
    }
    final varianceAmount = invoicedUnitCost - contractedMasterPrice;
    final variancePercent = (varianceAmount / contractedMasterPrice) * 100;
    final isOverrun = variancePercent > tolerancePercent;

    return PriceVarianceAuditResult(
      hasContractPrice: true,
      isOverrun: isOverrun,
      priceVariancePercent: variancePercent,
      varianceAmount: varianceAmount,
    );
  }

  static int _comparePriceRows(SupplierItemPrice a, SupplierItemPrice b) {
    final ingredient = a.ingredientName.toLowerCase().compareTo(
          b.ingredientName.toLowerCase(),
        );
    if (ingredient != 0) return ingredient;
    final supplier = a.supplierName.toLowerCase().compareTo(
          b.supplierName.toLowerCase(),
        );
    if (supplier != 0) return supplier;
    return a.normalizedUnitCost.compareTo(b.normalizedUnitCost);
  }

  static String _normalizeText(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Future<List<SupplierItemPrice>> _fetchExistingPrices({
    required List<String> branchIds,
    String? supplierId,
  }) async {
    Query<Map<String, dynamic>> baseQuery = _priceCol;
    if (supplierId != null && supplierId.trim().isNotEmpty) {
      baseQuery = baseQuery.where('supplierId', isEqualTo: supplierId.trim());
    }
    final cleanBranchIds = _normalizeBranchIds(branchIds);
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: baseQuery,
      branchIds: cleanBranchIds,
      isSuperAdmin: cleanBranchIds.isEmpty,
      operation: 'Existing supplier prices',
    );
    return docs
        .map((doc) => SupplierItemPrice.fromMap(doc.id, doc.data()))
        .toList();
  }

  SupplierItemPrice _cleanPrice(
    SupplierItemPrice price, {
    required String updatedBy,
  }) {
    final purchaseUnit = UnitUtils.normalize(price.purchaseUnit).isEmpty
        ? UnitUtils.normalize(price.stockUnit)
        : UnitUtils.normalize(price.purchaseUnit);
    final stockUnit = UnitUtils.normalize(price.stockUnit).isEmpty
        ? purchaseUnit
        : UnitUtils.normalize(price.stockUnit);
    final autoConversion = UnitUtils.conversionFactorToStockUnit(
      purchaseUnit: purchaseUnit,
      stockUnit: stockUnit,
    );
    if (purchaseUnit.isEmpty || stockUnit.isEmpty || autoConversion == null) {
      throw const FormatException(
        'Choose approved compatible units before saving this vendor price.',
      );
    }
    final conversion = price.conversionFactorToStockUnit > 0
        ? price.conversionFactorToStockUnit
        : autoConversion;
    final activeCurrency = CurrencyFormatter.defaultSymbol.trim();
    return price.copyWith(
      branchIds: _normalizeBranchIds(price.branchIds),
      purchaseUnit: purchaseUnit,
      stockUnit: stockUnit,
      conversionFactorToStockUnit: conversion,
      normalizedUnitCost: price.pricePerPurchaseUnit / conversion,
      currency: activeCurrency.isEmpty ? 'QAR' : activeCurrency,
      source: price.source.trim().isEmpty ? 'manual' : price.source.trim(),
      updatedBy: updatedBy,
    );
  }

  List<List<dynamic>> _parseRows(String fileName, List<int> bytes) {
    final extension = fileName.split('.').last.toLowerCase();
    if (extension == 'csv') {
      final text = utf8.decode(bytes, allowMalformed: true).replaceFirst(
            '\u{feff}',
            '',
          );
      return const CsvToListConverter(shouldParseNumbers: false).convert(text);
    }
    final excel = ExcelSanitizer.decode(bytes);
    if (excel.tables.isEmpty) {
      throw const FormatException('The selected Excel file is empty.');
    }
    return excel.tables.values.first.rows
        .map((row) => row.map((cell) => cell?.value).toList())
        .toList();
  }

  Map<String, int> _buildHeaderMap(List<dynamic> headerRow) {
    final map = <String, int>{};
    for (var i = 0; i < headerRow.length; i++) {
      final key = _normalizeHeader(headerRow[i]?.toString() ?? '');
      if (key.isNotEmpty) map.putIfAbsent(key, () => i);
    }
    return map;
  }

  int? _resolveHeader(Map<String, int> headerMap, List<String> candidates) {
    for (final candidate in candidates) {
      final key = _normalizeHeader(candidate);
      if (headerMap.containsKey(key)) return headerMap[key];
    }
    return null;
  }

  String _normalizeHeader(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');

  bool _isRowEmpty(List<dynamic> row) {
    return row
        .every((value) => value == null || value.toString().trim().isEmpty);
  }

  String _readString(List<dynamic> row, int? index) {
    if (index == null || index >= row.length) return '';
    return (row[index] ?? '').toString().trim();
  }

  double _readDouble(List<dynamic> row, int? index, {double fallback = 0}) {
    final raw = _readString(row, index);
    if (raw.isEmpty) return fallback;
    return double.tryParse(raw.replaceAll(',', '')) ?? fallback;
  }

  int _readInt(List<dynamic> row, int? index) {
    final raw = _readString(row, index);
    if (raw.isEmpty) return 0;
    return int.tryParse(raw) ?? double.tryParse(raw)?.round() ?? 0;
  }

  DateTime? _readDate(List<dynamic> row, int? index) {
    final raw = _readString(row, index);
    if (raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static String _safeFileName(String value) {
    final safe = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return safe.isEmpty ? 'supplier' : safe;
  }

  static int _fraction(double value) =>
      value.truncateToDouble() == value ? 0 : 2;
}

class _SupplierLookup {
  _SupplierLookup(List<Supplier> suppliers) {
    for (final supplier in suppliers) {
      final keys = [
        supplier.id,
        supplier.companyName,
        supplier.email,
        supplier.phone,
      ].map(_key).where((key) => key.isNotEmpty);
      for (final key in keys) {
        _suppliersByKey.putIfAbsent(key, () => supplier);
      }
    }
  }

  final Map<String, Supplier> _suppliersByKey = {};

  Supplier? find(String value) => _suppliersByKey[_key(value)];
}

class _IngredientLookup {
  _IngredientLookup(List<IngredientModel> ingredients) {
    for (final ingredient in ingredients) {
      final keys = [
        ingredient.id,
        ingredient.name,
        ingredient.sku,
        ingredient.barcode,
      ].map(_key).where((key) => key.isNotEmpty);
      for (final key in keys) {
        _ingredientsByKey.putIfAbsent(key, () => ingredient);
      }
    }
  }

  final Map<String, IngredientModel> _ingredientsByKey = {};

  IngredientModel? find(String value) => _ingredientsByKey[_key(value)];
}

String _key(dynamic value) => (value ?? '')
    .toString()
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
    .replaceAll(RegExp(r'_+'), '_')
    .replaceAll(RegExp(r'^_|_$'), '');
