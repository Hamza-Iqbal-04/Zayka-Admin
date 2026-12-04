import '../../constants.dart';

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
  int quantity;
  String notes;
  double discountPercent;
  List<PosAddon> addons;
  bool isAddOn;
  final String lineId;
  final double? dishCost;

  PosCartItem({
    required this.productId,
    required this.name,
    this.nameAr,
    required this.price,
    this.imageUrl,
    this.categoryId,
    this.categoryName,
    this.quantity = 1,
    this.notes = '',
    this.discountPercent = 0.0,
    List<PosAddon>? addons,
    this.isAddOn = false,
    String? lineId,
    this.dishCost,
  })  : addons = addons ?? [],
        lineId = lineId ?? _generateLineId(productId);

  static String _generateLineId(String productId) {
    final safeProduct = productId
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final prefix = safeProduct.isEmpty ? 'item' : safeProduct;
    return 'pos_${prefix}_${DateTime.now().microsecondsSinceEpoch}';
  }

  double get unitAddonsPrice =>
      addons.fold(0.0, (acc, a) => acc + (a.price * a.count));

  double get unitGrossPrice => price + unitAddonsPrice;

  double get subtotal {
    final double grossTotal = unitGrossPrice * quantity;
    final double discount = grossTotal * (discountPercent / 100);
    // Round to 2 decimal places to prevent floating point inaccuracies in currency
    return double.parse((grossTotal - discount).toStringAsFixed(2));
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
      if (imageUrl != null) 'imageUrl': imageUrl,
      if (dishCost != null) 'dishCost': dishCost,
      if (addons.isNotEmpty) 'addons': addons.map((a) => a.toMap()).toList(),
      if (isAddOn) 'isAddOn': true,
    };
  }

  PosCartItem copyWith({
    int? quantity,
    String? notes,
    double? discountPercent,
    List<PosAddon>? addons,
    double? dishCost,
  }) {
    return PosCartItem(
      productId: productId,
      name: name,
      nameAr: nameAr,
      price: price,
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

  double get totalPrice => price * (count > 0 ? count : 1);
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

/// Payment record
class PosPayment {
  final String method; // 'cash', 'card', 'online', 'wallet_points'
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

  /// Per-person item breakdown for split bills.
  /// Keys are person names, values are lists of {name, qty, amount} maps.
  final Map<String, List<Map<String, dynamic>>>? itemAssignments;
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
    this.itemAssignments,
    DateTime? timestamp,
  })  : appliedAmount = appliedAmount ?? (amount - change).clamp(0.0, amount),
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
      if (itemAssignments != null) 'itemAssignments': itemAssignments,
      'timestamp': timestamp.toIso8601String(),
    };
  }

  factory PosPayment.fromMap(Map<String, dynamic> map) {
    return PosPayment(
      method: map['method'] ?? 'cash',
      label: map['label'],
      amount: (map['amount'] as num?)?.toDouble() ?? 0.0,
      change: (map['change'] as num?)?.toDouble() ?? 0.0,
      appliedAmount: (map['appliedAmount'] as num?)?.toDouble(),
      splits: (map['splits'] as List<dynamic>?)
              ?.map((s) => PosPayment.fromMap(s as Map<String, dynamic>))
              .toList() ??
          [],
      walletHoldId: map['walletHoldId'] as String?,
      walletAccountId: map['walletAccountId'] as String?,
      walletPoints: map['walletPoints'] as int?,
      walletValueMinor: map['walletValueMinor'] as int?,
      walletRateVersion: map['walletRateVersion'] as int?,
      itemAssignments: (map['itemAssignments'] as Map<String, dynamic>?)?.map(
        (key, value) => MapEntry(
          key,
          (value as List<dynamic>)
              .map((item) => item as Map<String, dynamic>)
              .toList(),
        ),
      ),
      timestamp: map['timestamp'] != null
          ? DateTime.tryParse(map['timestamp']) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  String get paymentMode => isSplit ? 'split_bill' : 'full_bill';
  bool get isSplit => splits.isNotEmpty;

  /// Whether this payment includes a cash tender (full cash or split cash)
  bool get includesCash {
    if (method.trim().toLowerCase() == 'cash') return true;
    return splits.any((s) => s.includesCash);
  }

  /// Total cash amount tendered across this payment or its splits
  double get totalCashAmount {
    if (splits.isNotEmpty) {
      return splits.fold(0.0, (sum, s) => sum + s.totalCashAmount);
    }
    return method.trim().toLowerCase() == 'cash' ? amount : 0.0;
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
