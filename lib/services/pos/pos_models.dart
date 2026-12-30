import 'package:uuid/uuid.dart';
import '../../constants.dart';
import 'pos_money.dart';

const _uuid = Uuid();

/// POS Order Type
enum PosOrderType {
  dineIn,
  takeaway,
  delivery,
  walkIn,
  appointment,
  jobCard,
  homeVisit,
  prescription,
}

extension PosOrderTypeExtension on PosOrderType {
  String get firestoreValue {
    switch (this) {
      case PosOrderType.dineIn:
        return 'Dine-In';
      case PosOrderType.takeaway:
        return 'Takeaway';
      case PosOrderType.delivery:
        return 'Delivery';
      case PosOrderType.walkIn:
        return 'Walk-In';
      case PosOrderType.appointment:
        return 'Appointment';
      case PosOrderType.jobCard:
        return 'Job Card';
      case PosOrderType.homeVisit:
        return 'Home Visit';
      case PosOrderType.prescription:
        return 'Prescription';
    }
  }

  String get canonicalValue {
    switch (this) {
      case PosOrderType.dineIn:
        return AppConstants.orderTypeDineIn;
      case PosOrderType.takeaway:
        return AppConstants.orderTypeTakeaway;
      case PosOrderType.delivery:
        return AppConstants.orderTypeDelivery;
      case PosOrderType.walkIn:
        return AppConstants.orderTypeWalkIn;
      case PosOrderType.appointment:
        return AppConstants.orderTypeAppointment;
      case PosOrderType.jobCard:
        return AppConstants.orderTypeJobCard;
      case PosOrderType.homeVisit:
        return AppConstants.orderTypeHomeVisit;
      case PosOrderType.prescription:
        return AppConstants.orderTypePrescription;
    }
  }

  String get displayName => firestoreValue;

  static PosOrderType fromString(
    String? val, {
    PosOrderType fallback = PosOrderType.dineIn,
  }) {
    if (val == null) return fallback;
    final lower = val.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    switch (lower) {
      case 'takeaway':
      case 'pickup':
        return PosOrderType.takeaway;
      case 'delivery':
        return PosOrderType.delivery;
      case 'walkin':
        return PosOrderType.walkIn;
      case 'appointment':
        return PosOrderType.appointment;
      case 'jobcard':
        return PosOrderType.jobCard;
      case 'homevisit':
        return PosOrderType.homeVisit;
      case 'prescription':
        return PosOrderType.prescription;
      case 'dinein':
        return PosOrderType.dineIn;
      default:
        return fallback;
    }
  }
}

/// Cart item representation for POS
class PosCartItem {
  final String productId;
  final String name;
  final String? nameAr;
  final double price;
  final String? imageUrl;
  final String? categoryId;
  final String? categoryName;
  int _quantity;
  String notes;
  double _discountPercent;
  List<PosAddon> addons;
  bool isAddOn;
  final String lineId;
  final double? dishCost;
  final double taxPercent;
  final String taxLabel;
  final bool isTaxInclusive;
  /// Per-channel menu prices configured in Menu Management (`channelPrices`),
  /// e.g. `{'talabat': 28.0, 'snoonu': 27.0, 'keeta': 26.0, 'rafeeq': 27.5}`.
  final Map<String, double> channelPrices;
  /// Optional per-dish aggregator commission % overrides (`channelCommissions`).
  /// Leave empty to inherit live contract commission from Settings → Aggregators.
  final Map<String, double> channelCommissions;
  /// Optional audit fields recorded when punched via manual Aggregator flow.
  final double? originalPosPrice;
  final String? priceSource; // 'pos_base' | 'channel_auto' | 'manual_override'

  int get quantity => _quantity;
  set quantity(int value) {
    _quantity = value.clamp(1, 9999);
  }

  double get discountPercent => _discountPercent;
  set discountPercent(double value) {
    _discountPercent = value.clamp(0.0, 100.0);
  }

  PosCartItem({
    required this.productId,
    required this.name,
    this.nameAr,
    required this.price,
    this.imageUrl,
    this.categoryId,
    this.categoryName,
    int quantity = 1,
    this.notes = '',
    double discountPercent = 0.0,
    List<PosAddon>? addons,
    this.isAddOn = false,
    String? lineId,
    this.dishCost,
    this.taxPercent = 0.0,
    this.taxLabel = '',
    this.isTaxInclusive = true,
    Map<String, double>? channelPrices,
    Map<String, double>? channelCommissions,
    this.originalPosPrice,
    this.priceSource,
  })  : _quantity = quantity.clamp(1, 9999),
        _discountPercent = discountPercent.clamp(0.0, 100.0),
        addons = addons ?? [],
        channelPrices = channelPrices == null
            ? const <String, double>{}
            : Map<String, double>.unmodifiable(channelPrices),
        channelCommissions = channelCommissions == null
            ? const <String, double>{}
            : Map<String, double>.unmodifiable(channelCommissions),
        lineId = lineId ?? _generateLineId(productId);

  /// Safely extracts a positive numeric channel price map from a Firestore `menu_items` doc.
  static Map<String, double> parseChannelPrices(dynamic raw) {
    if (raw is! Map) return const <String, double>{};
    final out = <String, double>{};
    raw.forEach((key, value) {
      final k = key.toString().trim().toLowerCase();
      if (k.isEmpty) return;
      double? parsed;
      if (value is num) {
        parsed = value.toDouble();
      } else if (value is String) {
        parsed = double.tryParse(value.replaceAll(',', '').trim());
      }
      if (parsed != null && parsed.isFinite && parsed > 0) {
        out[k] = PosMoney.fromDouble(parsed).toDouble();
      }
    });
    return out;
  }

  /// Resolves the configured platform price for [sourceKey] (handling common aliases),
  /// or returns `null` when no dedicated price is set for that platform.
  double? priceForChannel(String sourceKey) {
    final key = sourceKey.trim().toLowerCase();
    if (key.isEmpty || channelPrices.isEmpty) return null;
    if (channelPrices[key] != null && channelPrices[key]! > 0) {
      return channelPrices[key];
    }
    const aliases = <String, List<String>>{
      'rafeeq': ['rafeq'],
      'keeta': ['keta'],
      'talabat': ['tlb'],
      'snoonu': ['snn'],
    };
    for (final alt in aliases[key] ?? const <String>[]) {
      final v = channelPrices[alt];
      if (v != null && v > 0) return v;
    }
    return null;
  }

  /// Safely extracts optional per-dish commission % overrides (`0..100`) from `menu_items`.
  static Map<String, double> parseChannelCommissions(dynamic raw) {
    if (raw is! Map) return const <String, double>{};
    final out = <String, double>{};
    raw.forEach((key, value) {
      final k = key.toString().trim().toLowerCase();
      if (k.isEmpty) return;
      double? parsed;
      if (value is num) {
        parsed = value.toDouble();
      } else if (value is String) {
        parsed = double.tryParse(value.replaceAll('%', '').trim());
      }
      if (parsed != null && parsed.isFinite && parsed >= 0 && parsed <= 100) {
        out[k] = parsed;
      }
    });
    return out;
  }

  /// Resolves an optional per-dish commission % override for [sourceKey],
  /// or returns `null` so the order inherits from Settings → Aggregators.
  double? commissionForChannel(String sourceKey) {
    final key = sourceKey.trim().toLowerCase();
    if (key.isEmpty || channelCommissions.isEmpty) return null;
    final direct = channelCommissions[key];
    if (direct != null && direct >= 0 && direct <= 100) return direct;
    const aliases = <String, List<String>>{
      'rafeeq': ['rafeq'],
      'keeta': ['keta'],
      'talabat': ['tlb'],
      'snoonu': ['snn'],
    };
    for (final alt in aliases[key] ?? const <String>[]) {
      final v = channelCommissions[alt];
      if (v != null && v >= 0 && v <= 100) return v;
    }
    return null;
  }

  static String _generateLineId(String productId) {
    final safeProduct = productId
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final prefix = safeProduct.isEmpty ? 'item' : safeProduct;
    return 'pos_${prefix}_${_uuid.v4().substring(0, 8)}';
  }

  double get unitAddonsPrice {
    var total = PosMoney.zero();
    for (final a in addons) {
      final addonPrice = PosMoney.fromDouble(a.price);
      final count = a.count > 0 ? a.count : 1;
      total += addonPrice * count;
    }
    return total.toDouble();
  }

  double get unitGrossPrice {
    final basePrice = PosMoney.fromDouble(price);
    final addonsPrice = PosMoney.fromDouble(unitAddonsPrice);
    return (basePrice + addonsPrice).toDouble();
  }

  /// Tax amount per unit after line discount (exclusive or extracted from inclusive price)
  double get unitTaxAmount {
    if (taxPercent <= 0) return 0.0;
    final gross = PosMoney.fromDouble(unitGrossPrice);
    final effectiveUnit = discountPercent > 0
        ? (gross -
                PosMoney.fromDouble(gross.toDouble() * (discountPercent / 100)))
            .clampZero()
        : gross;
    if (isTaxInclusive) {
      // Extract tax: tax = price - (price / (1 + rate))
      final divisor = 1.0 + (taxPercent / 100.0);
      final preTax = PosMoney.fromDouble(effectiveUnit.toDouble() / divisor);
      return (effectiveUnit - preTax).toDouble();
    } else {
      // Add tax: tax = price * rate
      return PosMoney.fromDouble(
        effectiveUnit.toDouble() * (taxPercent / 100.0),
      ).toDouble();
    }
  }

  /// Total tax for this line item (quantity * unit tax)
  double get lineTaxAmount {
    return (PosMoney.fromDouble(unitTaxAmount) * quantity).toDouble();
  }

  double get subtotal {
    final gross = PosMoney.fromDouble(unitGrossPrice) * quantity;
    if (discountPercent <= 0) {
      return gross.toDouble();
    }
    final discount =
        PosMoney.fromDouble(gross.toDouble() * (discountPercent / 100));
    return (gross - discount).clampZero().toDouble();
  }

  /// Convert to Firestore-compatible map (matches existing order item schema)
  Map<String, dynamic> toOrderItemMap() {
    return {
      'productId': productId,
      // ── SYNC FIX: Also write menuItemId / itemId so InventoryService
      // deductForOrder can locate recipes linked to this menu item. ──
      'menuItemId': productId,
      'itemId': productId,
      'lineId': lineId,
      'name': name,
      if (nameAr != null) 'name_ar': nameAr,
      'price': price,
      'quantity': quantity,
      'total': subtotal,
      if (notes.isNotEmpty) 'notes': notes,
      if (discountPercent > 0) 'discountPercent': discountPercent,
      if (taxPercent > 0) ...{
        'taxPercent': taxPercent,
        'taxLabel': taxLabel,
        'taxAmount': lineTaxAmount,
        'isTaxInclusive': isTaxInclusive,
      },
      if (imageUrl != null) 'imageUrl': imageUrl,
      if (categoryId != null && categoryId!.trim().isNotEmpty)
        'categoryId': categoryId!.trim(),
      if (categoryName != null && categoryName!.trim().isNotEmpty)
        'categoryName': categoryName!.trim(),
      if (dishCost != null) 'dishCost': dishCost,
      if (addons.isNotEmpty) 'addons': addons.map((a) => a.toMap()).toList(),
      if (isAddOn) 'isAddOn': true,
      if (originalPosPrice != null) 'originalPosPrice': originalPosPrice,
      if (priceSource != null && priceSource!.isNotEmpty)
        'priceSource': priceSource,
    };
  }

  factory PosCartItem.fromOrderItemMap(Map<String, dynamic> map) {
    final addonsRaw = map['addons'] as List<dynamic>?;
    final addonsList = addonsRaw != null
        ? addonsRaw.map((a) => PosAddon.fromMap(a as Map<String, dynamic>)).toList()
        : <PosAddon>[];
    return PosCartItem(
      productId: (map['productId'] ?? map['menuItemId'] ?? map['itemId'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      nameAr: map['name_ar']?.toString(),
      price: (map['price'] as num?)?.toDouble() ?? 0.0,
      imageUrl: map['imageUrl']?.toString(),
      categoryId: map['categoryId']?.toString(),
      categoryName: map['categoryName']?.toString(),
      quantity: (map['quantity'] as num?)?.toInt() ?? 1,
      notes: (map['notes'] ?? '').toString(),
      discountPercent: (map['discountPercent'] as num?)?.toDouble() ?? 0.0,
      addons: addonsList,
      isAddOn: map['isAddOn'] == true,
      lineId: map['lineId']?.toString(),
      dishCost: (map['dishCost'] as num?)?.toDouble(),
      taxPercent: (map['taxPercent'] as num?)?.toDouble() ?? 0.0,
      taxLabel: (map['taxLabel'] ?? '').toString(),
      isTaxInclusive: map['isTaxInclusive'] != false,
    );
  }

  PosCartItem copyWith({
    double? price,
    int? quantity,
    String? notes,
    double? discountPercent,
    List<PosAddon>? addons,
    double? dishCost,
    double? taxPercent,
    String? taxLabel,
    bool? isTaxInclusive,
    Map<String, double>? channelPrices,
    Map<String, double>? channelCommissions,
    double? originalPosPrice,
    String? priceSource,
  }) {
    return PosCartItem(
      productId: productId,
      name: name,
      nameAr: nameAr,
      price: price ?? this.price,
      imageUrl: imageUrl,
      categoryId: categoryId,
      categoryName: categoryName,
      quantity: quantity ?? this.quantity,
      notes: notes ?? this.notes,
      discountPercent: discountPercent ?? this.discountPercent,
      addons: addons ?? this.addons,
      dishCost: dishCost ?? this.dishCost,
      isAddOn: isAddOn,
      lineId: lineId,
      taxPercent: taxPercent ?? this.taxPercent,
      taxLabel: taxLabel ?? this.taxLabel,
      isTaxInclusive: isTaxInclusive ?? this.isTaxInclusive,
      channelPrices: channelPrices ?? this.channelPrices,
      channelCommissions: channelCommissions ?? this.channelCommissions,
      originalPosPrice: originalPosPrice ?? this.originalPosPrice,
      priceSource: priceSource ?? this.priceSource,
    );
  }
}

/// Addon item for a cart product with optional inventory ingredient linkages and stackable quantities
class PosAddon {
  final String name;
  final double price;
  final int count;
  final int maxQuantity;
  final String? id;
  final String? recipeId;
  final String? ingredientId;
  final double? ingredientQuantity;
  final String? ingredientUnit;
  final List<Map<String, dynamic>>? ingredients;

  PosAddon({
    required this.name,
    required this.price,
    this.count = 1,
    this.maxQuantity = 10,
    this.id,
    this.recipeId,
    this.ingredientId,
    this.ingredientQuantity,
    this.ingredientUnit,
    this.ingredients,
  });

  double get totalPrice {
    final p = PosMoney.fromDouble(price);
    final c = count > 0 ? count : 1;
    return (p * c).toDouble();
  }
  double get effectiveIngredientQuantity =>
      (ingredientQuantity ?? 1.0) * (count > 0 ? count : 1);

  PosAddon copyWith({
    String? name,
    double? price,
    int? count,
    int? maxQuantity,
    String? id,
    String? recipeId,
    String? ingredientId,
    double? ingredientQuantity,
    String? ingredientUnit,
    List<Map<String, dynamic>>? ingredients,
  }) {
    return PosAddon(
      name: name ?? this.name,
      price: price ?? this.price,
      count: count ?? this.count,
      maxQuantity: maxQuantity ?? this.maxQuantity,
      id: id ?? this.id,
      recipeId: recipeId ?? this.recipeId,
      ingredientId: ingredientId ?? this.ingredientId,
      ingredientQuantity: ingredientQuantity ?? this.ingredientQuantity,
      ingredientUnit: ingredientUnit ?? this.ingredientUnit,
      ingredients: ingredients ?? this.ingredients,
    );
  }

  Map<String, dynamic> toMap() => {
        'name': name,
        'price': price,
        'count': count > 0 ? count : 1,
        'quantity': count > 0 ? count : 1,
        if (maxQuantity > 0) 'maxQuantity': maxQuantity,
        if (id != null && id!.isNotEmpty) 'id': id,
        if (recipeId != null && recipeId!.isNotEmpty) 'recipeId': recipeId,
        if (ingredientId != null && ingredientId!.isNotEmpty)
          'ingredientId': ingredientId,
        if (ingredientQuantity != null && ingredientQuantity! > 0)
          'ingredientQuantity': ingredientQuantity,
        if (ingredientUnit != null && ingredientUnit!.isNotEmpty)
          'ingredientUnit': ingredientUnit,
        if (ingredients != null && ingredients!.isNotEmpty)
          'ingredients': ingredients,
      };

  factory PosAddon.fromMap(Map<String, dynamic> map) {
    List<Map<String, dynamic>>? ingList;
    final rawIngs = map['ingredients'];
    if (rawIngs is Iterable) {
      ingList = rawIngs
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    }
    final rawCount = map['count'] ?? map['addonCount'] ?? map['quantity'] ?? map['qty'];
    final parsedCount = (rawCount is num) ? rawCount.toInt() : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
    final rawMax = map['maxQuantity'] ?? map['maxQty'] ?? map['max'];
    final parsedMax = (rawMax is num) ? rawMax.toInt() : (int.tryParse(rawMax?.toString() ?? '') ?? 10);

    return PosAddon(
      name: (map['name'] ?? map['title'] ?? '').toString(),
      price: ((map['price'] ?? map['variantprice'] ?? map['amount']) as num?)
              ?.toDouble() ??
          0.0,
      count: parsedCount > 0 ? parsedCount : 1,
      maxQuantity: parsedMax > 0 ? parsedMax : 10,
      id: map['id']?.toString(),
      recipeId: map['recipeId']?.toString(),
      ingredientId: map['ingredientId']?.toString(),
      ingredientQuantity:
          ((map['ingredientQuantity'] ?? map['quantityPerUnit'] ?? map['qtyPerUnit'])
                  as num?)
              ?.toDouble(),
      ingredientUnit: (map['ingredientUnit'] ?? map['unit'])?.toString(),
      ingredients: ingList,
    );
  }
}

/// Metadata captured when a cashier manually punches an aggregator order
/// (Talabat, Snoonu, Rafeeq, Keeta, Sendit, etc.) through the POS payment dialog.
class PosAggregatorPaymentDetails {
  final String sourceKey;
  final String displayName;
  final String aggregatorId;
  final String riderMode; // 'aggregator' | 'own'
  final String fulfillmentType; // 'delivery' | 'pickup'
  final String externalOrderId;
  final String customerName;
  final String customerPhone;
  final String deliveryAddress;
  final String kitchenNotes;
  final double deliveryFee;
  final double platformDiscount;
  final double commissionPercent;
  final double commissionAmount;
  final double fixedCommission;
  final double aggregatorRiderFee;
  final double ownRiderCost;
  final double totalDeduction;
  final double grossOrderAmount;
  final double netReceivable;
  final double netAfterOwnRiderCost;
  final List<PosCartItem> overriddenItems;
  final bool usedChannelAutoPrice;
  final bool usedManualPriceOverride;
  final bool commissionOverridden;
  final bool duplicateAcknowledged;

  const PosAggregatorPaymentDetails({
    required this.sourceKey,
    required this.displayName,
    this.aggregatorId = '',
    required this.riderMode,
    this.fulfillmentType = 'delivery',
    this.externalOrderId = '',
    this.customerName = '',
    this.customerPhone = '',
    this.deliveryAddress = '',
    this.kitchenNotes = '',
    this.deliveryFee = 0.0,
    this.platformDiscount = 0.0,
    this.commissionPercent = 0.0,
    this.commissionAmount = 0.0,
    this.fixedCommission = 0.0,
    this.aggregatorRiderFee = 0.0,
    this.ownRiderCost = 0.0,
    this.totalDeduction = 0.0,
    required this.grossOrderAmount,
    required this.netReceivable,
    required this.netAfterOwnRiderCost,
    this.overriddenItems = const <PosCartItem>[],
    this.usedChannelAutoPrice = false,
    this.usedManualPriceOverride = false,
    this.commissionOverridden = false,
    this.duplicateAcknowledged = false,
  });

  bool get usesAggregatorRider => riderMode == 'aggregator';
  bool get isDelivery => fulfillmentType != 'pickup';

  Map<String, dynamic> toMap() => {
        'sourceKey': sourceKey,
        'displayName': displayName,
        if (aggregatorId.isNotEmpty) 'aggregatorId': aggregatorId,
        'riderMode': riderMode,
        'fulfillmentType': fulfillmentType,
        if (externalOrderId.isNotEmpty) 'externalOrderId': externalOrderId,
        if (customerName.isNotEmpty) 'customerName': customerName,
        if (customerPhone.isNotEmpty) 'customerPhone': customerPhone,
        if (deliveryAddress.isNotEmpty) 'deliveryAddress': deliveryAddress,
        if (kitchenNotes.isNotEmpty) 'kitchenNotes': kitchenNotes,
        'deliveryFee': deliveryFee,
        'platformDiscount': platformDiscount,
        'commissionPercent': commissionPercent,
        'commissionAmount': commissionAmount,
        'fixedCommission': fixedCommission,
        'aggregatorRiderFee': aggregatorRiderFee,
        'ownRiderCost': ownRiderCost,
        'totalDeduction': totalDeduction,
        'grossOrderAmount': grossOrderAmount,
        'netReceivable': netReceivable,
        'netAfterOwnRiderCost': netAfterOwnRiderCost,
        'usedChannelAutoPrice': usedChannelAutoPrice,
        'usedManualPriceOverride': usedManualPriceOverride,
        'commissionOverridden': commissionOverridden,
        'duplicateAcknowledged': duplicateAcknowledged,
      };
}

/// Payment record
class PosPayment {
  final String method; // 'cash', 'card', 'online', 'wallet_points', or aggregator sourceKey
  final String? label;
  final double amount; // Tendered amount
  final double change;
  final double appliedAmount; // Amount actually applied to the order total
  final List<PosPayment> splits;
  final String? walletHoldId;
  final String? walletAccountId;
  final int? walletPoints;
  final int? walletValueMinor;
  final int? walletRateVersion;
  final double? taxAmount;
  final double? taxRate;
  final PosAggregatorPaymentDetails? aggregatorDetails;

  /// Per-person item breakdown for split bills.
  /// Keys are person names, values are lists of {name, qty, amount} maps.
  final Map<String, List<Map<String, dynamic>>>? itemAssignments;
  final List<String>? paidLineIds;
  final DateTime timestamp;

  PosPayment({
    required this.method,
    this.label,
    required this.amount,
    this.change = 0.0,
    double? appliedAmount,
    this.splits = const [],
    this.walletHoldId,
    this.walletAccountId,
    this.walletPoints,
    this.walletValueMinor,
    this.walletRateVersion,
    this.taxAmount,
    this.taxRate,
    this.aggregatorDetails,
    this.itemAssignments,
    this.paidLineIds,
    DateTime? timestamp,
  })  : appliedAmount = appliedAmount ??
            (PosMoney.fromDouble(amount) - PosMoney.fromDouble(change))
                .clampZero()
                .toDouble(),
        timestamp = timestamp ?? DateTime.now();

  Map<String, dynamic> toMap() {
    return {
      'method': method,
      if (label != null) 'label': label,
      'amount': amount,
      'change': change,
      'appliedAmount': appliedAmount,
      'splits': splits.map((s) => s.toMap()).toList(),
      if (walletHoldId != null) 'walletHoldId': walletHoldId,
      if (walletAccountId != null) 'walletAccountId': walletAccountId,
      if (walletPoints != null) 'walletPoints': walletPoints,
      if (walletValueMinor != null) 'walletValueMinor': walletValueMinor,
      if (walletRateVersion != null) 'walletRateVersion': walletRateVersion,
      if (taxAmount != null) 'taxAmount': taxAmount,
      if (taxRate != null) 'taxRate': taxRate,
      if (aggregatorDetails != null)
        'aggregatorDetails': aggregatorDetails!.toMap(),
      if (itemAssignments != null) 'itemAssignments': itemAssignments,
      if (paidLineIds != null && paidLineIds!.isNotEmpty)
        'paidLineIds': paidLineIds,
      'timestamp': timestamp.toIso8601String(),
    };
  }

  static int? _safeInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString().trim());
  }

  static DateTime _safeDateTime(dynamic raw) {
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw) ?? DateTime.now();
    if (raw is num) return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    try {
      final dynamic converted = (raw as dynamic)?.toDate?.call();
      if (converted is DateTime) return converted;
    } catch (_) {}
    return DateTime.now();
  }

  factory PosPayment.fromMap(Map<String, dynamic> map) {
    Map<String, List<Map<String, dynamic>>>? parsedAssignments;
    final rawAssignments = map['itemAssignments'];
    if (rawAssignments is Map) {
      parsedAssignments = {};
      rawAssignments.forEach((key, value) {
        if (value is List) {
          parsedAssignments![key.toString()] = value
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList();
        }
      });
    }

    final rawSplits = map['splits'];
    final parsedSplits = rawSplits is List
        ? rawSplits
            .whereType<Map>()
            .map((s) => PosPayment.fromMap(Map<String, dynamic>.from(s)))
            .toList()
        : <PosPayment>[];

    final rawPaidLines = map['paidLineIds'];
    final parsedPaidLines = rawPaidLines is List
        ? rawPaidLines
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList()
        : null;

    return PosPayment(
      method: map['method']?.toString() ?? 'cash',
      label: map['label']?.toString(),
      amount: (map['amount'] as num?)?.toDouble() ?? 0.0,
      change: (map['change'] as num?)?.toDouble() ?? 0.0,
      appliedAmount: (map['appliedAmount'] as num?)?.toDouble(),
      splits: parsedSplits,
      walletHoldId: map['walletHoldId']?.toString(),
      walletAccountId: map['walletAccountId']?.toString(),
      walletPoints: _safeInt(map['walletPoints']),
      walletValueMinor: _safeInt(map['walletValueMinor']),
      walletRateVersion: _safeInt(map['walletRateVersion']),
      taxAmount: (map['taxAmount'] as num?)?.toDouble(),
      taxRate: (map['taxRate'] as num?)?.toDouble(),
      itemAssignments: parsedAssignments,
      paidLineIds: (parsedPaidLines != null && parsedPaidLines.isNotEmpty)
          ? parsedPaidLines
          : null,
      timestamp: _safeDateTime(map['timestamp'] ?? map['recordedAt']),
    );
  }

  String get paymentMode => isAggregator
      ? 'aggregator'
      : (isSplit ? 'split_bill' : 'full_bill');
  bool get isSplit => splits.isNotEmpty;
  bool get isAggregator => aggregatorDetails != null;

  /// Whether this payment includes a positive cash tender (full cash or split cash).
  /// Zero-amount cash legs and aggregator receivables never trigger the cash drawer.
  bool get includesCash {
    if (isAggregator) return false;
    if (splits.isNotEmpty) {
      return splits.any((s) => s.includesCash);
    }
    return method.trim().toLowerCase() == 'cash' &&
        (amount > 0.005 || appliedAmount > 0.005);
  }

  /// Total cash amount tendered across this payment or its splits.
  double get totalCashAmount {
    if (isAggregator) return 0.0;
    if (splits.isNotEmpty) {
      return splits.fold(0.0, (sum, s) => sum + s.totalCashAmount);
    }
    return method.trim().toLowerCase() == 'cash' && amount > 0 ? amount : 0.0;
  }

  List<String> get walletHoldIds {
    final list = <String>[];
    if (walletHoldId != null && walletHoldId!.isNotEmpty) list.add(walletHoldId!);
    for (final s in splits) {
      list.addAll(s.walletHoldIds);
    }
    return list;
  }

  List<Map<String, dynamic>> toPaymentPartMaps() {
    if (splits.isNotEmpty) {
      return splits.expand((s) => s.toPaymentPartMaps()).toList();
    }
    return [toMap()];
  }
}
