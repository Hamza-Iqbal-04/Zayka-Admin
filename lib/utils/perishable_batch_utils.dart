import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../Widgets/TimeUtils.dart';

class PerishableBatchMutation {
  final List<Map<String, dynamic>> batches;
  final List<Map<String, dynamic>> allocations;
  final double appliedQuantity;
  final bool clamped;

  const PerishableBatchMutation({
    required this.batches,
    required this.allocations,
    required this.appliedQuantity,
    required this.clamped,
  });
}

class PerishableBatchStats {
  final double totalQuantity;
  final double usableQuantity;
  final double expiredQuantity;
  final double expiringSoonQuantity;
  final double unknownExpiryQuantity;
  final DateTime? earliestExpiryDate;

  const PerishableBatchStats({
    required this.totalQuantity,
    required this.usableQuantity,
    required this.expiredQuantity,
    required this.expiringSoonQuantity,
    required this.unknownExpiryQuantity,
    this.earliestExpiryDate,
  });
}

class PerishableBatchUtils {
  const PerishableBatchUtils._();

  static const String statusActive = 'active';
  static const String statusExpired = 'expired';
  static const String statusUnknownExpiry = 'unknown_expiry';

  static DateTime? expiryFromShelfLife({
    required DateTime receivedAt,
    required int? shelfLifeDays,
  }) {
    if (shelfLifeDays == null || shelfLifeDays <= 0) return null;
    return TimeUtils.endOfRestaurantDay(
      receivedAt.add(Duration(days: shelfLifeDays)),
    );
  }

  static Map<String, List<Map<String, dynamic>>> parseBranchExpiryBatches(
    Map<String, dynamic> data, {
    required Map<String, double> branchStocks,
  }) {
    final result = <String, List<Map<String, dynamic>>>{};
    final rawMap = data['branchExpiryBatches'] is Map
        ? data['branchExpiryBatches'] as Map
        : {};
    final unit = (data['unit'] ?? '').toString();
    final costPerUnit = _safeDouble(data['costPerUnit']);
    final shelfLifeDays = _safeInt(data['shelfLifeDays']);
    final fallbackExpiry = _safeDate(data['expiryDate']);

    final branchIds = <String>{
      ...branchStocks.keys,
      ...rawMap.keys.map((key) => key.toString()),
    };

    for (final branchId in branchIds) {
      final branchStock = branchStocks[branchId] ?? 0.0;
      final rawList = rawMap[branchId] is Iterable
          ? List<dynamic>.from(rawMap[branchId] as Iterable)
          : const <dynamic>[];
      final normalized = normalizeBatchList(
        rawList,
        branchId: branchId,
        stockUnit: unit,
        costPerUnit: costPerUnit,
        fallbackExpiryDate: fallbackExpiry,
        shelfLifeDays: shelfLifeDays,
      );

      final normalizedTotal = normalized.fold<double>(
        0,
        (runningSum, batch) => runningSum + _safeDouble(batch['quantity']),
      );
      if (branchStock > normalizedTotal + 0.0001) {
        normalized.add(_normalizeBatch(
          const <String, dynamic>{},
          branchId: branchId,
          index: normalized.length,
          stockUnit: unit,
          costPerUnit: costPerUnit,
          fallbackQuantity: branchStock - normalizedTotal,
          fallbackExpiryDate: fallbackExpiry,
          shelfLifeDays: shelfLifeDays,
        ));
      }

      if (normalized.isNotEmpty) {
        result[branchId] = normalized;
      }
    }

    return result;
  }

  static List<Map<String, dynamic>> normalizeBatchList(
    Iterable<dynamic> rawList, {
    required String branchId,
    required String stockUnit,
    required double costPerUnit,
    DateTime? fallbackExpiryDate,
    int? shelfLifeDays,
  }) {
    final result = <Map<String, dynamic>>[];
    var index = 0;
    for (final raw in rawList) {
      if (raw is! Map) {
        index += 1;
        continue;
      }
      final batch = _normalizeBatch(
        Map<String, dynamic>.from(raw),
        branchId: branchId,
        index: index,
        stockUnit: stockUnit,
        costPerUnit: costPerUnit,
        fallbackExpiryDate: fallbackExpiryDate,
        shelfLifeDays: shelfLifeDays,
      );
      if (_safeDouble(batch['quantity']) > 0) {
        result.add(batch);
      }
      index += 1;
    }
    result.sort(_batchSort);
    return result;
  }

  static List<Map<String, dynamic>> formatBatches(
    Iterable<Map<String, dynamic>> batches,
  ) {
    return batches
        .where((batch) => _safeDouble(batch['quantity']) > 0)
        .map((batch) {
      final formatted = Map<String, dynamic>.from(batch);
      for (final key in const ['expiryDate', 'receivedAt']) {
        final date = _safeDate(formatted[key]);
        if (date != null) {
          formatted[key] = Timestamp.fromDate(date);
        } else {
          formatted.remove(key);
        }
      }
      return formatted;
    }).toList()
      ..sort(_batchSort);
  }

  static List<Map<String, dynamic>> batchesForBranch(
    Map<String, dynamic> ingredientData,
    String branchId,
  ) {
    final rawMap = ingredientData['branchExpiryBatches'] is Map
        ? ingredientData['branchExpiryBatches'] as Map
        : const {};
    final rawList = rawMap[branchId] is Iterable
        ? List<dynamic>.from(rawMap[branchId] as Iterable)
        : const <dynamic>[];
    final branchStocks = ingredientData['branchStocks'] as Map? ?? const {};
    final stock = _safeDouble(branchStocks[branchId]);
    final normalized = normalizeBatchList(
      rawList,
      branchId: branchId,
      stockUnit: (ingredientData['unit'] ?? '').toString(),
      costPerUnit: _safeDouble(ingredientData['costPerUnit']),
      fallbackExpiryDate: _safeDate(ingredientData['expiryDate']),
      shelfLifeDays: _safeInt(ingredientData['shelfLifeDays']),
    );
    final normalizedTotal = normalized.fold<double>(
      0,
      (runningSum, batch) => runningSum + _safeDouble(batch['quantity']),
    );
    if (stock > normalizedTotal + 0.0001) {
      normalized.add(_normalizeBatch(
        const <String, dynamic>{},
        branchId: branchId,
        index: normalized.length,
        stockUnit: (ingredientData['unit'] ?? '').toString(),
        costPerUnit: _safeDouble(ingredientData['costPerUnit']),
        fallbackQuantity: stock - normalizedTotal,
        fallbackExpiryDate: _safeDate(ingredientData['expiryDate']),
        shelfLifeDays: _safeInt(ingredientData['shelfLifeDays']),
      ));
    }
    return normalized;
  }

  static PerishableBatchStats stats(
    Iterable<Map<String, dynamic>> batches, {
    DateTime? now,
    int expiringSoonDays = 3,
  }) {
    final current = now ?? TimeUtils.nowQatar();
    final soonCutoff = current.add(Duration(days: expiringSoonDays));
    var total = 0.0;
    var usable = 0.0;
    var expired = 0.0;
    var expiringSoon = 0.0;
    var unknown = 0.0;
    DateTime? earliest;

    for (final batch in batches) {
      final qty = _safeDouble(batch['quantity']);
      if (qty <= 0) continue;
      total += qty;
      final rawExpiry = _safeDate(batch['expiryDate']);
      if (rawExpiry == null) {
        unknown += qty;
        continue;
      }
      final expiry = (rawExpiry.hour == 0 && rawExpiry.minute == 0 && rawExpiry.second == 0)
          ? DateTime(rawExpiry.year, rawExpiry.month, rawExpiry.day, 23, 59, 59, 999)
          : rawExpiry;

      if (isExpired(expiry, now: current)) {
        expired += qty;
        continue;
      }
      usable += qty;
      if (!expiry.isAfter(soonCutoff)) {
        expiringSoon += qty;
      }
      if (earliest == null || expiry.isBefore(earliest)) {
        earliest = expiry;
      }
    }

    return PerishableBatchStats(
      totalQuantity: total,
      usableQuantity: usable,
      expiredQuantity: expired,
      expiringSoonQuantity: expiringSoon,
      unknownExpiryQuantity: unknown,
      earliestExpiryDate: earliest,
    );
  }

  static double usableQuantity(
    Iterable<Map<String, dynamic>> batches, {
    DateTime? now,
  }) {
    return stats(batches, now: now).usableQuantity;
  }

  static bool isExpired(DateTime expiryDate, {DateTime? now}) {
    final current = now ?? TimeUtils.nowQatar();
    final effectiveExpiry = (expiryDate.hour == 0 && expiryDate.minute == 0 && expiryDate.second == 0)
        ? DateTime(expiryDate.year, expiryDate.month, expiryDate.day, 23, 59, 59, 999)
        : expiryDate;
    return effectiveExpiry.isBefore(current);
  }

  static PerishableBatchMutation addBatch(
    Iterable<Map<String, dynamic>> existing, {
    required double quantity,
    required String branchId,
    required String unit,
    required double costPerUnit,
    required DateTime receivedAt,
    required String sourceType,
    String? sourceId,
    DateTime? expiryDate,
    DateTime? fallbackExpiryDate,
    int? shelfLifeDaysSnapshot,
    String? batchId,
    String? vendorBatchNumber,
    String? status,
    String? warning,
  }) {
    final batches = existing.map((e) => Map<String, dynamic>.from(e)).toList();
    if (quantity <= 0 || !quantity.isFinite) {
      return PerishableBatchMutation(
        batches: formatBatches(batches),
        allocations: const [],
        appliedQuantity: 0,
        clamped: true,
      );
    }

    final resolvedExpiry = expiryDate ??
        expiryFromShelfLife(
          receivedAt: receivedAt,
          shelfLifeDays: shelfLifeDaysSnapshot,
        ) ??
        fallbackExpiryDate;
    final resolvedStatus = status ??
        (resolvedExpiry == null
            ? statusUnknownExpiry
            : (isExpired(resolvedExpiry, now: receivedAt)
                ? statusExpired
                : statusActive));
    final resolvedBatchId = batchId?.trim().isNotEmpty == true
        ? batchId!.trim()
        : _newBatchId(branchId, sourceType, sourceId, receivedAt);

    final batch = <String, dynamic>{
      'batchId': resolvedBatchId,
      if (vendorBatchNumber?.trim().isNotEmpty == true)
        'vendorBatchNumber': vendorBatchNumber!.trim(),
      'quantity': quantity,
      'initialQuantity': quantity,
      'receivedAt': receivedAt,
      if (resolvedExpiry != null) 'expiryDate': resolvedExpiry,
      'shelfLifeDaysSnapshot': shelfLifeDaysSnapshot,
      'sourceType': sourceType,
      if (sourceId?.trim().isNotEmpty == true) 'sourceId': sourceId!.trim(),
      'unit': unit,
      'costPerUnit': costPerUnit,
      'status': resolvedStatus,
      if (warning?.trim().isNotEmpty == true)
        'warning': warning!.trim()
      else if (resolvedStatus == statusUnknownExpiry)
        'warning': 'Expiry date is unknown. This stock is not orderable.',
    };
    batches.add(batch);

    return PerishableBatchMutation(
      batches: formatBatches(batches),
      allocations: [formatAllocation(batch, quantity)],
      appliedQuantity: quantity,
      clamped: false,
    );
  }

  static PerishableBatchMutation consumeFifo(
    Iterable<Map<String, dynamic>> existing, {
    required double quantity,
    DateTime? now,
    bool includeExpired = false,
    bool includeUnknown = false,
  }) {
    final current = now ?? TimeUtils.nowQatar();
    final batches = existing.map((e) => Map<String, dynamic>.from(e)).toList()
      ..sort((a, b) {
        final aExpiry = _safeDate(a['expiryDate']);
        final bExpiry = _safeDate(b['expiryDate']);
        if (aExpiry == null && bExpiry == null) return 0;
        if (aExpiry == null) return 1;
        if (bExpiry == null) return -1;
        return aExpiry.compareTo(bExpiry);
      });
    var remaining = max(0.0, quantity);
    final allocations = <Map<String, dynamic>>[];

    for (final batch in batches) {
      if (remaining <= 0) break;
      final qty = _safeDouble(batch['quantity']);
      if (qty <= 0) continue;
      final expiry = _safeDate(batch['expiryDate']);
      final status = (batch['status'] ?? '').toString();
      final unknown = expiry == null || status == statusUnknownExpiry;
      final expired = expiry != null && isExpired(expiry, now: current);
      if (unknown && !includeUnknown) continue;
      if (expired && !includeExpired) continue;

      final takeQty = min(qty, remaining);
      batch['quantity'] = qty - takeQty;
      remaining -= takeQty;
      allocations.add(formatAllocation(batch, takeQty));
    }

    return PerishableBatchMutation(
      batches: formatBatches(batches),
      allocations: allocations,
      appliedQuantity: quantity - remaining,
      clamped: remaining > 0.0001,
    );
  }

  static PerishableBatchMutation restoreAllocations(
    Iterable<Map<String, dynamic>> existing, {
    required Iterable<dynamic> allocations,
    required String branchId,
    required String unit,
    required double costPerUnit,
    required DateTime receivedAt,
    required String sourceType,
    String? sourceId,
    double fallbackQuantity = 0,
    DateTime? fallbackExpiryDate,
    int? shelfLifeDaysSnapshot,
    double? maxRestoreQuantity,
  }) {
    final batches = existing.map((e) => Map<String, dynamic>.from(e)).toList();
    final restored = <Map<String, dynamic>>[];

    final totalAllocated = allocations.fold<double>(
      0.0,
      (sum, a) => a is Map ? sum + _safeDouble(a['quantity']) : sum,
    );
    double remainingAllowed = maxRestoreQuantity ?? double.infinity;
    final double scale = (maxRestoreQuantity != null && totalAllocated > 0)
        ? (maxRestoreQuantity / totalAllocated).clamp(0.0, 1.0)
        : 1.0;

    for (final raw in allocations) {
      if (raw is! Map) continue;
      final allocation = Map<String, dynamic>.from(raw);
      final rawQty = _safeDouble(allocation['quantity']);
      if (rawQty <= 0) continue;

      final qty = maxRestoreQuantity != null
          ? double.parse((rawQty * scale).clamp(0.0, remainingAllowed).toStringAsFixed(4))
          : rawQty;
      if (qty <= 0) continue;
      if (maxRestoreQuantity != null) {
        remainingAllowed = max(0.0, remainingAllowed - qty);
      }
      final batchId = (allocation['batchId'] ?? '').toString();
      var matched = false;
      for (final batch in batches) {
        if ((batch['batchId'] ?? '').toString() == batchId &&
            batchId.isNotEmpty) {
          batch['quantity'] = _safeDouble(batch['quantity']) + qty;
          batch['initialQuantity'] = max(_safeDouble(batch['initialQuantity']),
              _safeDouble(batch['quantity']));
          matched = true;
          break;
        }
      }
      if (!matched) {
        final rawExpiry = _safeDate(allocation['expiryDate']);
        final shelfLife = _safeInt(allocation['shelfLifeDaysSnapshot']) ?? shelfLifeDaysSnapshot;
        final expiry = rawExpiry ??
            (shelfLife != null && shelfLife > 0
                ? expiryFromShelfLife(receivedAt: receivedAt, shelfLifeDays: shelfLife)
                : fallbackExpiryDate);
        final status = (allocation['status'] ?? '').toString();
        final resolvedStatus = status.isNotEmpty
            ? status
            : (expiry == null
                ? statusUnknownExpiry
                : (isExpired(expiry, now: receivedAt)
                    ? statusExpired
                    : statusActive));
        final vendorBatch = (allocation['vendorBatchNumber'] ?? allocation['lotNumber'])
            ?.toString()
            .trim();
        final restoredBatch = <String, dynamic>{
          'batchId': batchId.isNotEmpty
              ? batchId
              : _newBatchId(branchId, sourceType, sourceId, receivedAt),
          if (vendorBatch != null && vendorBatch.isNotEmpty)
            'vendorBatchNumber': vendorBatch,
          'quantity': qty,
          'initialQuantity': qty,
          'receivedAt': _safeDate(allocation['receivedAt']) ?? receivedAt,
          if (expiry != null) 'expiryDate': expiry,
          if (shelfLife != null && shelfLife > 0)
            'shelfLifeDaysSnapshot': shelfLife,
          'sourceType': allocation['sourceType'] ?? sourceType,
          if ((allocation['sourceId'] ?? sourceId)
                  ?.toString()
                  .trim()
                  .isNotEmpty ==
              true)
            'sourceId': (allocation['sourceId'] ?? sourceId).toString().trim(),
          'unit': (allocation['unit'] ?? unit).toString(),
          'costPerUnit': _safeDouble(allocation['costPerUnit']) > 0
              ? _safeDouble(allocation['costPerUnit'])
              : costPerUnit,
          'status': resolvedStatus,
        };
        batches.add(restoredBatch);
      }
      restored.add(formatAllocation(allocation, qty));
    }

    if (restored.isEmpty && fallbackQuantity > 0) {
      final add = addBatch(
        batches,
        quantity: fallbackQuantity,
        branchId: branchId,
        unit: unit,
        costPerUnit: costPerUnit,
        receivedAt: receivedAt,
        sourceType: sourceType,
        sourceId: sourceId,
        expiryDate: fallbackExpiryDate,
        shelfLifeDaysSnapshot: shelfLifeDaysSnapshot,
      );
      return add;
    }

    return PerishableBatchMutation(
      batches: formatBatches(batches),
      allocations: restored,
      appliedQuantity: restored.fold<double>(
          0, (runningSum, item) => runningSum + _safeDouble(item['quantity'])),
      clamped: false,
    );
  }

  static Map<String, dynamic> formatAllocation(
    Map<String, dynamic> batch,
    double quantity,
  ) {
    final expiry = _safeDate(batch['expiryDate']);
    final receivedAt = _safeDate(batch['receivedAt']);
    final vendorBatch = (batch['vendorBatchNumber'] ?? batch['lotNumber'])
        ?.toString()
        .trim();
    return {
      'batchId': (batch['batchId'] ?? '').toString(),
      if (vendorBatch != null && vendorBatch.isNotEmpty)
        'vendorBatchNumber': vendorBatch,
      'quantity': quantity,
      if (expiry != null) 'expiryDate': Timestamp.fromDate(expiry),
      if (receivedAt != null) 'receivedAt': Timestamp.fromDate(receivedAt),
      'shelfLifeDaysSnapshot': _safeInt(batch['shelfLifeDaysSnapshot']),
      'sourceType': batch['sourceType'],
      'sourceId': batch['sourceId'],
      'unit': batch['unit'],
      'costPerUnit': _safeDouble(batch['costPerUnit']),
      'status': batch['status'],
    };
  }

  static Map<String, dynamic> _normalizeBatch(
    Map<String, dynamic> raw, {
    required String branchId,
    required int index,
    required String stockUnit,
    required double costPerUnit,
    double? fallbackQuantity,
    DateTime? fallbackExpiryDate,
    int? shelfLifeDays,
  }) {
    final quantity = _safeDouble(raw['quantity'] ?? fallbackQuantity);
    final expiry = _safeDate(raw['expiryDate']) ?? fallbackExpiryDate;
    final receivedAt = _safeDate(
          raw['receivedAt'] ?? raw['createdAt'] ?? raw['receivedDate'],
        ) ??
        TimeUtils.nowQatar();
    final status = (raw['status'] ?? '').toString().trim();
    final String resolvedStatus;
    if (expiry == null) {
      resolvedStatus = statusUnknownExpiry;
    } else if (status.isNotEmpty && status != statusUnknownExpiry) {
      resolvedStatus = status;
    } else {
      final now = TimeUtils.nowQatar();
      resolvedStatus = isExpired(expiry, now: now)
          ? statusExpired
          : (expiry.isBefore(now.add(const Duration(days: 3)))
              ? 'expiring_soon'
              : statusActive);
    }
    final batchId = (raw['batchId'] ?? '').toString().trim().isNotEmpty
        ? raw['batchId'].toString().trim()
        : 'legacy_${branchId}_${index}_${expiry?.millisecondsSinceEpoch ?? 'unknown'}';

    final vendorBatch = (raw['vendorBatchNumber'] ?? raw['lotNumber'])
        ?.toString()
        .trim();

    final rawWarning = (raw['warning'] ?? '').toString().trim();
    final effectiveWarning = resolvedStatus == statusUnknownExpiry
        ? 'Expiry date is unknown. This stock is not orderable.'
        : (rawWarning.isNotEmpty &&
                !rawWarning.toLowerCase().contains('unknown')
            ? rawWarning
            : null);

    return {
      'batchId': batchId,
      if (vendorBatch != null && vendorBatch.isNotEmpty)
        'vendorBatchNumber': vendorBatch,
      'quantity': quantity,
      'initialQuantity': max(_safeDouble(raw['initialQuantity']), quantity),
      'receivedAt': receivedAt,
      if (expiry != null) 'expiryDate': expiry,
      'shelfLifeDaysSnapshot':
          _safeInt(raw['shelfLifeDaysSnapshot'] ?? raw['shelfLifeDays']) ??
              shelfLifeDays,
      'sourceType': raw['sourceType'] ??
          (raw['poId'] != null ? 'purchase_order' : 'legacy'),
      'sourceId': raw['sourceId'] ?? raw['poId'],
      'unit': (raw['unit'] ?? stockUnit).toString(),
      'costPerUnit': _safeDouble(raw['costPerUnit']) > 0
          ? _safeDouble(raw['costPerUnit'])
          : costPerUnit,
      'status': resolvedStatus,
      if (effectiveWarning != null && effectiveWarning.isNotEmpty)
        'warning': effectiveWarning,
    };
  }

  static int _batchSort(Map<String, dynamic> a, Map<String, dynamic> b) {
    final aExpiry = _safeDate(a['expiryDate']);
    final bExpiry = _safeDate(b['expiryDate']);
    if (aExpiry == null && bExpiry == null) {
      return (a['batchId'] ?? '')
          .toString()
          .compareTo((b['batchId'] ?? '').toString());
    }
    if (aExpiry == null) return 1;
    if (bExpiry == null) return -1;
    return aExpiry.compareTo(bExpiry);
  }

  static String _newBatchId(
    String branchId,
    String sourceType,
    String? sourceId,
    DateTime receivedAt,
  ) {
    final source = (sourceId?.trim().isNotEmpty ?? false)
        ? sourceId!.trim()
        : receivedAt.microsecondsSinceEpoch.toString();
    return '${branchId}_${sourceType}_$source';
  }

  static double _safeDouble(dynamic value) {
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed : 0.0;
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return 0.0;
  }

  static int? _safeInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}
