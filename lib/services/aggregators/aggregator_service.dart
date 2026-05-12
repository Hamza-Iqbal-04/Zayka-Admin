import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../constants.dart';

class AggregatorBranchRate {
  final String branchId;
  final bool isEnabled;
  final double commissionPercent;
  final double commissionPerOrder;
  final double riderRatePerDelivery;
  final String riderMode;

  const AggregatorBranchRate({
    required this.branchId,
    required this.isEnabled,
    required this.commissionPercent,
    required this.commissionPerOrder,
    required this.riderRatePerDelivery,
    required this.riderMode,
  });

  factory AggregatorBranchRate.fromMap(String branchId, dynamic value) {
    final data = value is Map ? Map<String, dynamic>.from(value) : {};
    return AggregatorBranchRate(
      branchId: branchId,
      isEnabled: data['isEnabled'] != false,
      commissionPercent: _clampMoney(data['commissionPercent'], max: 100),
      commissionPerOrder: _clampMoney(data['commissionPerOrder']),
      riderRatePerDelivery: _clampMoney(data['riderRatePerDelivery']),
      riderMode: AggregatorService.normalizeRiderMode(data['riderMode']),
    );
  }

  bool get hasAnyRate =>
      commissionPercent > 0 ||
      commissionPerOrder > 0 ||
      riderRatePerDelivery > 0;

  Map<String, dynamic> toFirestore() {
    return {
      'isEnabled': isEnabled,
      'commissionPercent': commissionPercent.clamp(0, 100),
      'commissionPerOrder': commissionPerOrder < 0 ? 0 : commissionPerOrder,
      'riderRatePerDelivery':
          riderRatePerDelivery < 0 ? 0 : riderRatePerDelivery,
      'riderMode': AggregatorService.normalizeRiderMode(riderMode),
    };
  }
}

class AggregatorConfig {
  final String id;
  final String name;
  final String sourceKey;
  final bool isActive;
  final bool isBuiltIn;
  final double commissionPercent;
  final double commissionPerOrder;
  final double riderRatePerDelivery;
  final String riderMode; // aggregator | own
  final Map<String, AggregatorBranchRate> branchRates;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const AggregatorConfig({
    required this.id,
    required this.name,
    required this.sourceKey,
    required this.isActive,
    required this.isBuiltIn,
    required this.commissionPercent,
    required this.commissionPerOrder,
    required this.riderRatePerDelivery,
    required this.riderMode,
    this.branchRates = const {},
    this.createdAt,
    this.updatedAt,
  });

  factory AggregatorConfig.fromFirestore(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data() ?? {};
    final name =
        _string(data['name']).isNotEmpty ? _string(data['name']) : doc.id;
    final rawSource = _string(data['sourceKey']).isNotEmpty
        ? _string(data['sourceKey'])
        : _string(data['source']).isNotEmpty
            ? _string(data['source'])
            : name;

    return AggregatorConfig(
      id: doc.id,
      name: name,
      sourceKey: AggregatorService.normalizeSource(rawSource),
      isActive: data['isActive'] != false,
      isBuiltIn: data['isBuiltIn'] == true,
      commissionPercent: _clampMoney(data['commissionPercent'], max: 100),
      commissionPerOrder: _clampMoney(data['commissionPerOrder']),
      riderRatePerDelivery: _clampMoney(data['riderRatePerDelivery']),
      riderMode: AggregatorService.normalizeRiderMode(
          data['riderMode'] ?? data['deliveryBy']),
      branchRates: _branchRates(data['branchRates']),
      createdAt: _date(data['createdAt']),
      updatedAt: _date(data['updatedAt']),
    );
  }

  factory AggregatorConfig.fallback({
    required String id,
    required String name,
    required String sourceKey,
  }) {
    return AggregatorConfig(
      id: id,
      name: name,
      sourceKey: AggregatorService.normalizeSource(sourceKey),
      isActive: true,
      isBuiltIn: true,
      commissionPercent: 0,
      commissionPerOrder: 0,
      riderRatePerDelivery: 0,
      riderMode: AggregatorService.riderModeAggregator,
      branchRates: const {},
    );
  }

  Map<String, dynamic> toFirestore({bool includeCreatedAt = false}) {
    return {
      'name': name.trim(),
      'sourceKey': AggregatorService.normalizeSource(sourceKey),
      'isActive': isActive,
      'isBuiltIn': isBuiltIn,
      'commissionPercent': commissionPercent.clamp(0, 100),
      'commissionPerOrder': commissionPerOrder < 0 ? 0 : commissionPerOrder,
      'riderRatePerDelivery':
          riderRatePerDelivery < 0 ? 0 : riderRatePerDelivery,
      'riderMode': AggregatorService.normalizeRiderMode(riderMode),
      'branchRates': branchRates.map(
        (branchId, rate) => MapEntry(branchId, rate.toFirestore()),
      ),
      if (includeCreatedAt) 'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  AggregatorConfig copyWith({
    String? id,
    String? name,
    String? sourceKey,
    bool? isActive,
    bool? isBuiltIn,
    double? commissionPercent,
    double? commissionPerOrder,
    double? riderRatePerDelivery,
    String? riderMode,
    Map<String, AggregatorBranchRate>? branchRates,
  }) {
    return AggregatorConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      sourceKey: sourceKey ?? this.sourceKey,
      isActive: isActive ?? this.isActive,
      isBuiltIn: isBuiltIn ?? this.isBuiltIn,
      commissionPercent: commissionPercent ?? this.commissionPercent,
      commissionPerOrder: commissionPerOrder ?? this.commissionPerOrder,
      riderRatePerDelivery: riderRatePerDelivery ?? this.riderRatePerDelivery,
      riderMode: riderMode ?? this.riderMode,
      branchRates: branchRates ?? this.branchRates,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

class AggregatorOrderCharge {
  final bool isAggregator;
  final String sourceKey;
  final String displayName;
  final String riderMode;
  final double grossOrderAmount;
  final double commissionPercent;
  final double commissionPercentAmount;
  final double commissionPerOrderAmount;
  final double aggregatorRiderFee;
  final double ownRiderCost;
  final double totalAggregatorDeduction;
  final double netReceivableFromAggregator;
  final double netAfterOwnRiderCost;

  const AggregatorOrderCharge({
    required this.isAggregator,
    required this.sourceKey,
    required this.displayName,
    required this.riderMode,
    required this.grossOrderAmount,
    required this.commissionPercent,
    required this.commissionPercentAmount,
    required this.commissionPerOrderAmount,
    required this.aggregatorRiderFee,
    required this.ownRiderCost,
    required this.totalAggregatorDeduction,
    required this.netReceivableFromAggregator,
    required this.netAfterOwnRiderCost,
  });

  bool get usesAggregatorRider =>
      riderMode == AggregatorService.riderModeAggregator;

  double get totalDeliveryCost => aggregatorRiderFee + ownRiderCost;

  double get totalCostImpact => totalAggregatorDeduction + ownRiderCost;

  Map<String, dynamic> toOrderSnapshotFields() {
    return {
      'isAggregatorOrder': isAggregator,
      'aggregatorSource': sourceKey,
      'aggregatorName': displayName,
      'aggregatorRiderMode': riderMode,
      'usingAggregatorRider': usesAggregatorRider,
      'aggregatorCommissionPercent': commissionPercent,
      'aggregatorCommissionAmount': commissionPercentAmount,
      'aggregatorFixedCommission': commissionPerOrderAmount,
      'aggregatorRiderFee': aggregatorRiderFee,
      'ownRiderDeliveryCost': ownRiderCost,
      'aggregatorDeductionAmount': totalAggregatorDeduction,
      'aggregatorNetReceivable': netReceivableFromAggregator,
      'aggregatorNetAfterOwnRiderCost': netAfterOwnRiderCost,
    };
  }
}

class AggregatorSummary {
  final int orderCount;
  final double grossSales;
  final double aggregatorDeductions;
  final double ownRiderCost;
  final double netReceivable;
  final double netAfterOwnRiderCost;
  final Map<String, int> countBySource;
  final Map<String, double> deductionsBySource;
  final Map<String, double> grossBySource;

  const AggregatorSummary({
    required this.orderCount,
    required this.grossSales,
    required this.aggregatorDeductions,
    required this.ownRiderCost,
    required this.netReceivable,
    required this.netAfterOwnRiderCost,
    required this.countBySource,
    required this.deductionsBySource,
    required this.grossBySource,
  });

  factory AggregatorSummary.empty() => const AggregatorSummary(
        orderCount: 0,
        grossSales: 0,
        aggregatorDeductions: 0,
        ownRiderCost: 0,
        netReceivable: 0,
        netAfterOwnRiderCost: 0,
        countBySource: {},
        deductionsBySource: {},
        grossBySource: {},
      );
}

class AggregatorService {
  static const String riderModeAggregator = 'aggregator';
  static const String riderModeOwn = 'own';

  static const Map<String, String> defaultAggregatorNames = {
    'snoonu': 'Snoonu',
    'talabat': 'Talabat',
    'rafeeq': 'Rafeeq',
    'keeta': 'Keeta',
  };

  static const Set<String> _nonAggregatorSources = {
    '',
    'pos',
    'app',
    'website',
    'web',
    'delivery',
    'pickup',
    'takeaway',
    'take_away',
    'dine_in',
    'dinein',
    'table',
    'reservation',
    'bulk',
    'event',
    'qr',
    'qr_table',
    'whatsapp',
  };

  final FirebaseFirestore _db;

  AggregatorService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _db.collection(AppConstants.collectionAggregators);

  Stream<List<AggregatorConfig>> streamConfigs() {
    return _collection.orderBy('name').snapshots().map((snapshot) {
      final configs =
          snapshot.docs.map(AggregatorConfig.fromFirestore).toList();
      configs.sort((a, b) {
        if (a.isBuiltIn != b.isBuiltIn) return a.isBuiltIn ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return configs;
    });
  }

  Future<List<AggregatorConfig>> getConfigsOnce() async {
    try {
      final snapshot = await _collection.get();
      return snapshot.docs.map(AggregatorConfig.fromFirestore).toList();
    } catch (e) {
      debugPrint('AggregatorService: failed to load configs: $e');
      return const [];
    }
  }

  Future<void> ensureDefaultAggregators() async {
    final batch = _db.batch();
    for (final entry in defaultAggregatorNames.entries) {
      final ref = _collection.doc(entry.key);
      final snap = await ref.get();
      if (snap.exists) continue;
      batch.set(ref, {
        'name': entry.value,
        'sourceKey': entry.key,
        'isActive': true,
        'isBuiltIn': true,
        'commissionPercent': 0,
        'commissionPerOrder': 0,
        'riderRatePerDelivery': 0,
        'riderMode': riderModeAggregator,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  Future<void> upsertConfig(AggregatorConfig config) async {
    final sourceKey = normalizeSource(config.sourceKey);
    if (sourceKey.isEmpty) {
      throw ArgumentError('Aggregator source key is required.');
    }
    if (_nonAggregatorSources.contains(sourceKey)) {
      throw ArgumentError('This source key is reserved by the system.');
    }
    final docId = config.id.trim().isNotEmpty ? config.id : sourceKey;
    final existingSnapshot = await _collection.get();
    for (final doc in existingSnapshot.docs) {
      if (doc.id == docId) continue;
      final existing = AggregatorConfig.fromFirestore(doc);
      if (normalizeSource(existing.sourceKey) == sourceKey) {
        throw ArgumentError(
          'Another aggregator already uses the source key "$sourceKey".',
        );
      }
    }

    await _collection.doc(docId).set(
          config.copyWith(sourceKey: sourceKey).toFirestore(
                includeCreatedAt: config.id.trim().isEmpty,
              ),
          SetOptions(merge: true),
        );
  }

  Future<void> deleteConfig(AggregatorConfig config) async {
    if (config.isBuiltIn) {
      await _collection.doc(config.id).update({
        'isActive': false,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return;
    }
    await _collection.doc(config.id).delete();
  }

  static String normalizeSource(dynamic value) {
    final raw = _string(value).trim().toLowerCase();
    if (raw.isEmpty) return '';
    final normalized = raw
        .replaceAll('&', 'and')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    if (normalized == 'rafeq' || normalized == 'rafeeq') return 'rafeeq';
    if (normalized == 'keta') return 'keeta';
    return normalized;
  }

  static String normalizeRiderMode(dynamic value) {
    final raw = _string(value).toLowerCase().trim();
    if (raw == 'own' ||
        raw == 'own_rider' ||
        raw == 'restaurant' ||
        raw == 'restaurant_rider') {
      return riderModeOwn;
    }
    return riderModeAggregator;
  }

  static bool isKnownAggregatorSource(dynamic source) {
    return defaultAggregatorNames.containsKey(normalizeSource(source));
  }

  static String sourceFromOrder(Map<String, dynamic> data) {
    for (final key in const [
      'aggregatorSource',
      'source',
      'Order_source',
      'order_source',
      'orderSource',
      'platform',
    ]) {
      final normalized = normalizeSource(data[key]);
      if (normalized.isNotEmpty) return normalized;
    }
    return '';
  }

  static List<String> branchIdsFromOrder(Map<String, dynamic> data) {
    final ids = <String>[];
    final rawList = data['branchIds'];
    if (rawList is Iterable) {
      ids.addAll(
          rawList.map((id) => id.toString()).where((id) => id.isNotEmpty));
    }
    return ids.toSet().toList();
  }

  static AggregatorBranchRate? resolveBranchRateForOrder(
    Map<String, dynamic> data,
    AggregatorConfig? config,
  ) {
    if (config == null || config.branchRates.isEmpty) return null;
    for (final branchId in branchIdsFromOrder(data)) {
      final rate = config.branchRates[branchId];
      if (rate != null && rate.isEnabled) return rate;
    }
    return null;
  }

  static String displayNameForSource(
    dynamic source, {
    List<AggregatorConfig> configs = const [],
    Map<String, dynamic>? orderData,
  }) {
    if (orderData != null) {
      final embeddedName = _string(orderData['aggregatorName']);
      if (embeddedName.isNotEmpty) return embeddedName;
    }

    final key = normalizeSource(source);
    if (key.isEmpty) return 'App';

    final config = resolveConfigForSource(key, configs);
    if (config != null) return config.name;

    final fallback = defaultAggregatorNames[key];
    if (fallback != null) return fallback;

    return key
        .split('_')
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  static bool isAggregatorOrderData(
    Map<String, dynamic> data, {
    List<AggregatorConfig> configs = const [],
  }) {
    if (data['isAggregatorOrder'] == true) return true;
    final sourceKey = sourceFromOrder(data);
    if (sourceKey.isEmpty || _nonAggregatorSources.contains(sourceKey)) {
      return false;
    }
    final configured = resolveConfigForSource(
      sourceKey,
      configs,
      includeInactive: true,
    );
    if (configured != null) return _isConfigActiveForOrder(data, configured);
    if (isKnownAggregatorSource(sourceKey)) return true;
    return _string(data['aggregatorName']).isNotEmpty ||
        _string(data['aggregatorId']).isNotEmpty;
  }

  static AggregatorConfig? resolveConfigForSource(
    dynamic source,
    List<AggregatorConfig> configs, {
    bool includeInactive = false,
  }) {
    final key = normalizeSource(source);
    if (key.isEmpty) return null;
    for (final config in configs) {
      final sourceMatches = normalizeSource(config.sourceKey) == key;
      final nameMatches = normalizeSource(config.name) == key;
      if (!sourceMatches && !nameMatches) continue;
      if (includeInactive || config.isActive) return config;
      return null;
    }
    return null;
  }

  static bool _isConfigActiveForOrder(
    Map<String, dynamic> data,
    AggregatorConfig config,
  ) {
    if (!config.isActive) return false;
    final orderBranchIds = branchIdsFromOrder(data);
    if (orderBranchIds.isEmpty || config.branchRates.isEmpty) {
      return config.isActive;
    }
    for (final branchId in orderBranchIds) {
      final rate = config.branchRates[branchId];
      if (rate != null) return rate.isEnabled;
    }
    return config.isActive;
  }

  static AggregatorOrderCharge calculateOrderCharge(
    Map<String, dynamic> data, {
    AggregatorConfig? config,
    List<AggregatorConfig> configs = const [],
  }) {
    final sourceKey = sourceFromOrder(data);
    final effectiveConfig =
        config ?? resolveConfigForSource(sourceKey, configs);
    final branchRate = resolveBranchRateForOrder(data, effectiveConfig);
    final isAggregator = isAggregatorOrderData(data, configs: configs);
    if (!isAggregator) {
      return const AggregatorOrderCharge(
        isAggregator: false,
        sourceKey: '',
        displayName: 'App',
        riderMode: riderModeAggregator,
        grossOrderAmount: 0,
        commissionPercent: 0,
        commissionPercentAmount: 0,
        commissionPerOrderAmount: 0,
        aggregatorRiderFee: 0,
        ownRiderCost: 0,
        totalAggregatorDeduction: 0,
        netReceivableFromAggregator: 0,
        netAfterOwnRiderCost: 0,
      );
    }

    final gross = _clampMoney(
      data['totalAmount'] ?? data['grandTotal'] ?? data['amount'],
    );
    final displayName = _string(data['aggregatorName']).isNotEmpty
        ? _string(data['aggregatorName'])
        : displayNameForSource(
            sourceKey,
            configs: configs,
            orderData: data,
          );
    final riderMode = normalizeRiderMode(
      data['aggregatorRiderMode'] ??
          data['riderMode'] ??
          (data['usingAggregatorRider'] == false ? riderModeOwn : null) ??
          branchRate?.riderMode ??
          effectiveConfig?.riderMode,
    );

    final pct = _clampMoney(
      data['aggregatorCommissionPercent'] ??
          branchRate?.commissionPercent ??
          effectiveConfig?.commissionPercent,
      max: 100,
    );
    final pctAmount = _firstPositive([
      data['aggregatorCommissionAmount'],
      data['commissionAmount'],
      gross * (pct / 100),
    ]);
    final fixed = _clampMoney(
      data['aggregatorFixedCommission'] ??
          data['commissionPerOrder'] ??
          branchRate?.commissionPerOrder ??
          effectiveConfig?.commissionPerOrder,
    );
    final configuredRiderRate = _clampMoney(
      data['riderRatePerDelivery'] ??
          branchRate?.riderRatePerDelivery ??
          effectiveConfig?.riderRatePerDelivery,
    );
    final aggregatorRiderFee = riderMode == riderModeAggregator
        ? _firstPositive([
            data['aggregatorRiderFee'],
            data['aggregatorDeliveryFee'],
            configuredRiderRate,
          ])
        : 0.0;
    final ownRiderCost = riderMode == riderModeOwn
        ? _firstPositive([
            data['ownRiderDeliveryCost'],
            data['ownRiderCost'],
            configuredRiderRate,
          ])
        : 0.0;

    final computedDeduction = pctAmount + fixed + aggregatorRiderFee;
    final totalDeduction = _firstPositive([
      data['aggregatorDeductionAmount'],
      data['aggregatorTotalDeduction'],
      computedDeduction,
    ]);
    final netReceivable = gross - totalDeduction;
    final netAfterOwnRider = netReceivable - ownRiderCost;

    return AggregatorOrderCharge(
      isAggregator: true,
      sourceKey: sourceKey.isNotEmpty
          ? sourceKey
          : normalizeSource(effectiveConfig?.sourceKey ?? displayName),
      displayName: displayName,
      riderMode: riderMode,
      grossOrderAmount: gross,
      commissionPercent: pct,
      commissionPercentAmount: _roundMoney(pctAmount),
      commissionPerOrderAmount: _roundMoney(fixed),
      aggregatorRiderFee: _roundMoney(aggregatorRiderFee),
      ownRiderCost: _roundMoney(ownRiderCost),
      totalAggregatorDeduction: _roundMoney(totalDeduction),
      netReceivableFromAggregator: _roundMoney(netReceivable),
      netAfterOwnRiderCost: _roundMoney(netAfterOwnRider),
    );
  }

  static AggregatorSummary summarizeOrders(
    Iterable<Map<String, dynamic>> orders, {
    List<AggregatorConfig> configs = const [],
    bool billableOnly = true,
  }) {
    int count = 0;
    double gross = 0;
    double deductions = 0;
    double ownRider = 0;
    double net = 0;
    double netAfterOwn = 0;
    final countBySource = <String, int>{};
    final deductionsBySource = <String, double>{};
    final grossBySource = <String, double>{};

    for (final order in orders) {
      if (billableOnly && !_isBillableOrder(order)) continue;
      final charge = calculateOrderCharge(order, configs: configs);
      if (!charge.isAggregator) continue;
      count++;
      gross += charge.grossOrderAmount;
      deductions += charge.totalAggregatorDeduction;
      ownRider += charge.ownRiderCost;
      net += charge.netReceivableFromAggregator;
      netAfterOwn += charge.netAfterOwnRiderCost;
      countBySource[charge.displayName] =
          (countBySource[charge.displayName] ?? 0) + 1;
      deductionsBySource[charge.displayName] =
          (deductionsBySource[charge.displayName] ?? 0) +
              charge.totalAggregatorDeduction;
      grossBySource[charge.displayName] =
          (grossBySource[charge.displayName] ?? 0) + charge.grossOrderAmount;
    }

    return AggregatorSummary(
      orderCount: count,
      grossSales: _roundMoney(gross),
      aggregatorDeductions: _roundMoney(deductions),
      ownRiderCost: _roundMoney(ownRider),
      netReceivable: _roundMoney(net),
      netAfterOwnRiderCost: _roundMoney(netAfterOwn),
      countBySource: countBySource,
      deductionsBySource: deductionsBySource,
      grossBySource: grossBySource,
    );
  }

  static Map<String, dynamic> buildOrderSnapshotFields({
    required AggregatorConfig config,
    required double totalAmount,
    List<String> branchIds = const [],
  }) {
    final charge = calculateOrderCharge(
      {
        'totalAmount': totalAmount,
        'source': config.sourceKey,
        'isAggregatorOrder': true,
        if (branchIds.isNotEmpty) 'branchIds': branchIds,
      },
      config: config,
    );
    return charge.toOrderSnapshotFields();
  }
}

String _string(dynamic value) => value?.toString().trim() ?? '';

DateTime? _date(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

Map<String, AggregatorBranchRate> _branchRates(dynamic value) {
  if (value is! Map) return const {};
  final parsed = <String, AggregatorBranchRate>{};
  value.forEach((key, rateData) {
    final branchId = key.toString();
    if (branchId.isEmpty) return;
    final rate = AggregatorBranchRate.fromMap(branchId, rateData);
    parsed[branchId] = rate;
  });
  return parsed;
}

double _clampMoney(dynamic value, {double max = double.infinity}) {
  double parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    parsed = double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
  } else {
    parsed = 0.0;
  }
  if (parsed.isNaN || parsed.isInfinite || parsed < 0) return 0.0;
  if (parsed > max) return max;
  return _roundMoney(parsed);
}

double _firstPositive(Iterable<dynamic> values) {
  for (final value in values) {
    final parsed = _clampMoney(value);
    if (parsed > 0) return parsed;
  }
  return 0.0;
}

double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

bool _isBillableOrder(Map<String, dynamic> order) {
  final status =
      AppConstants.normalizeStatus(order['status']?.toString()).toLowerCase();
  const billable = {
    'delivered',
    'paid',
    'completed',
    'collected',
    'done',
    'served',
    'settled',
    'closed',
  };
  return billable.contains(status) ||
      (order['isExchange'] == true && status == AppConstants.statusPreparing);
}
