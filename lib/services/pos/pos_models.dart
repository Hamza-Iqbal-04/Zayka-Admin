// lib/services/pos/pos_models.dart
// Data models for the POS system

/// Represents a single item in the POS cart
class PosCartItem {
  final String productId;
  final String name;
  final String? nameAr; // Arabic name for bilingual receipt
  final double price;
  final String? imageUrl;
  final String? categoryId;
  final String? categoryName;
  int quantity;
  String notes; // Kitchen notes
  double discountPercent; // Per-item discount (0-100)
  List<PosAddon> addons;
  bool isAddOn; // Flag for items added to an existing order
  final String lineId; // Stable KDS line identifier for item-level bumping
  final double? dishCost; // Immutable historical COGS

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
    this.discountPercent = 0,
    this.addons = const [],
    this.isAddOn = false,
    this.dishCost,
    String? lineId,
  }) : lineId = lineId ?? _newLineId(productId);

  static String _newLineId(String productId) {
    final safeProduct = productId
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final prefix = safeProduct.isEmpty ? 'item' : safeProduct;
    return 'pos_${prefix}_${DateTime.now().microsecondsSinceEpoch}';
  }

  double get subtotal {
    double addonTotal = addons.fold(0.0, (acc, a) => acc + a.price * quantity);
    double itemTotal = price * quantity;
    double discount = itemTotal * (discountPercent / 100);
    // Round to 2 decimal places to prevent floating point inaccuracies in currency
    return double.parse((itemTotal - discount + addonTotal).toStringAsFixed(2));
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

/// Addon item for a cart product
class PosAddon {
  final String name;
  final double price;

  PosAddon({required this.name, required this.price});

  Map<String, dynamic> toMap() => {'name': name, 'price': price};
}

/// Payment record
class PosPayment {
  final String method; // 'cash', 'card', 'online'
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

  /// ISSUE #5: Per-person item breakdown for split bills.
  /// Keys are person names, values are lists of {name, qty, amount} maps.
  final Map<String, List<Map<String, dynamic>>>? itemAssignments;
  final DateTime timestamp;

  PosPayment({
    required this.method,
    this.label,
    required this.amount,
    this.change = 0,
    double? appliedAmount,
    List<PosPayment> splits = const [],
    this.walletHoldId,
    this.walletAccountId,
    this.walletPoints,
    this.walletValueMinor,
    this.walletRateVersion,
    this.itemAssignments,
    DateTime? timestamp,
  })  : appliedAmount = _roundMoney(
          appliedAmount ?? ((amount - change) < 0 ? 0 : (amount - change)),
        ),
        splits = List<PosPayment>.unmodifiable(splits),
        timestamp = timestamp ?? DateTime.now();

  bool get isSplit => splits.isNotEmpty;

  double get remainingFromTendered => _roundMoney(amount - change);

  bool get hasWalletPayment => walletHoldIds.isNotEmpty;

  List<String> get walletHoldIds {
    final ids = <String>{};
    final source = splits.isNotEmpty ? splits : <PosPayment>[this];
    for (final payment in source) {
      final id = payment.walletHoldId?.trim() ?? '';
      if (id.isNotEmpty) ids.add(id);
      if (payment.splits.isNotEmpty) {
        ids.addAll(payment.walletHoldIds);
      }
    }
    return ids.toList(growable: false)..sort();
  }

  String get paymentMode {
    if (itemAssignments != null && itemAssignments!.isNotEmpty) {
      return 'itemized_split';
    }
    if (isSplit || method.trim().toLowerCase() == 'split') {
      return 'split_bill';
    }
    return 'full_bill';
  }

  List<Map<String, dynamic>> toPaymentPartMaps() {
    final source = splits.isNotEmpty ? splits : <PosPayment>[this];
    return source.map((payment) => payment._toPaymentPartMap()).toList();
  }

  Map<String, dynamic> _toPaymentPartMap() => {
        'method': method.trim().toLowerCase().isEmpty
            ? 'cash'
            : method.trim().toLowerCase(),
        if (label != null && label!.trim().isNotEmpty) 'label': label!.trim(),
        'amount': _roundMoney(amount),
        'change': _roundMoney(change),
        'appliedAmount': _roundMoney(appliedAmount),
        if (walletHoldId != null && walletHoldId!.trim().isNotEmpty)
          'walletHoldId': walletHoldId!.trim(),
        if (walletAccountId != null && walletAccountId!.trim().isNotEmpty)
          'walletAccountId': walletAccountId!.trim(),
        if (walletPoints != null && walletPoints! > 0)
          'walletPoints': walletPoints,
        if (walletValueMinor != null && walletValueMinor! > 0)
          'walletValueMinor': walletValueMinor,
        if (walletRateVersion != null && walletRateVersion! > 0)
          'walletRateVersion': walletRateVersion,
        // Use ms epoch integer — Timestamp is not JSON-serializable for callable.call()
        'timestampMs': timestamp.millisecondsSinceEpoch,
      };

  Map<String, dynamic> toMap() => {
        'method': method,
        if (label != null && label!.isNotEmpty) 'label': label,
        'paymentMode': paymentMode,
        'amount': _roundMoney(amount),
        'change': _roundMoney(change),
        'appliedAmount': _roundMoney(appliedAmount),
        if (walletHoldId != null && walletHoldId!.trim().isNotEmpty)
          'walletHoldId': walletHoldId!.trim(),
        if (walletAccountId != null && walletAccountId!.trim().isNotEmpty)
          'walletAccountId': walletAccountId!.trim(),
        if (walletPoints != null && walletPoints! > 0)
          'walletPoints': walletPoints,
        if (walletValueMinor != null && walletValueMinor! > 0)
          'walletValueMinor': walletValueMinor,
        if (walletRateVersion != null && walletRateVersion! > 0)
          'walletRateVersion': walletRateVersion,
        // Use ms epoch integer — Timestamp is not JSON-serializable for callable.call()
        'timestampMs': timestamp.millisecondsSinceEpoch,
        'paymentParts': toPaymentPartMaps(),
        if (splits.isNotEmpty)
          'payments': splits.map((payment) => payment.toMap()).toList(),
        if (itemAssignments != null && itemAssignments!.isNotEmpty)
          'itemAssignments': itemAssignments,
      };

  static double _roundMoney(double value) =>
      double.parse(value.toStringAsFixed(2));
}

/// Order types for POS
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
        return 'dine_in';
      case PosOrderType.takeaway:
        return 'takeaway';
      case PosOrderType.delivery:
        return 'delivery';
      case PosOrderType.walkIn:
        return 'walk_in';
      case PosOrderType.appointment:
        return 'appointment';
      case PosOrderType.jobCard:
        return 'job_card';
      case PosOrderType.homeVisit:
        return 'home_visit';
      case PosOrderType.prescription:
        return 'prescription';
    }
  }

  String get displayName {
    switch (this) {
      case PosOrderType.dineIn:
        return 'Dine-in';
      case PosOrderType.takeaway:
        return 'Takeaway';
      case PosOrderType.delivery:
        return 'Delivery';
      case PosOrderType.walkIn:
        return 'Walk-in Sale';
      case PosOrderType.appointment:
        return 'Appointment';
      case PosOrderType.jobCard:
        return 'Job Card';
      case PosOrderType.homeVisit:
        return 'Home Service';
      case PosOrderType.prescription:
        return 'Prescription';
    }
  }

  IconDataLike get icon {
    switch (this) {
      case PosOrderType.dineIn:
        return IconDataLike(0xe56c); // Icons.restaurant
      case PosOrderType.takeaway:
        return IconDataLike(0xef49); // Icons.takeout_dining
      case PosOrderType.delivery:
        return IconDataLike(0xe1d7); // Icons.delivery_dining
      case PosOrderType.walkIn:
        return IconDataLike(0xe59c); // Icons.shopping_bag
      case PosOrderType.appointment:
        return IconDataLike(0xe8df); // Icons.calendar_today
      case PosOrderType.jobCard:
        return IconDataLike(0xe8b8); // Icons.build
      case PosOrderType.homeVisit:
        return IconDataLike(0xe88a); // Icons.home
      case PosOrderType.prescription:
        return IconDataLike(0xe0ee); // Icons.medical_services
    }
  }

  /// Safely parse a string into a PosOrderType. Falls back to [takeaway].
  static PosOrderType fromString(String? value) {
    if (value == null || value.isEmpty) return PosOrderType.takeaway;
    final cleaned =
        value.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    if (cleaned == 'dine_in' || cleaned == 'dinein') return PosOrderType.dineIn;
    if (cleaned == 'delivery') return PosOrderType.delivery;
    if (cleaned == 'walk_in' || cleaned == 'walkin') return PosOrderType.walkIn;
    if (cleaned == 'appointment') return PosOrderType.appointment;
    if (cleaned == 'job_card' || cleaned == 'jobcard') return PosOrderType.jobCard;
    if (cleaned == 'home_visit' || cleaned == 'homeservice') return PosOrderType.homeVisit;
    if (cleaned == 'prescription') return PosOrderType.prescription;
    return PosOrderType.takeaway;
  }
}

/// Placeholder so we don't need to import material in this model file
class IconDataLike {
  final int codePoint;
  IconDataLike(this.codePoint);
}
