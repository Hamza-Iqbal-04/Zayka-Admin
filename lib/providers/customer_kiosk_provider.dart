// lib/providers/customer_kiosk_provider.dart
// Customer self-service kiosk state — completely isolated from KioskModeProvider.
// DO NOT import or touch KioskModeProvider from this file.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../Models/promo_models.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/promotions/discount_engine.dart';
import '../../utils/qatar_phone_validator.dart';
import '../services/pos/pos_models.dart';

// ── Enums ──────────────────────────────────────────────────────────────────────

enum KioskOrderType { takeaway, dineIn }

enum KioskLanguage { english, arabic }

enum KioskPage { attract, diningOption, menu, cart, confirmation }

enum KioskPaymentChoice { none, counter, payHere }

enum KioskGatewayStatus {
  idle,
  connecting,
  waitingForCard,
  processing,
  approved,
  declined,
  error,
}

enum KioskComboMealType {
  none,
  mediumMeal,
  largeMeal,
}

// ── Cart Item ─────────────────────────────────────────────────────────────────

class KioskCartItem {
  final String productId;
  final String name;
  final String nameAr;
  final double price;
  final String? imageUrl;
  final String? categoryId;
  final String? categoryName;
  int quantity;
  String notes;
  List<PosAddon> addons;
  final double? dishCost;

  // McDonald's combo meal & customization support
  final KioskComboMealType comboType;
  final double comboPriceAddition;
  final String? selectedDrink;
  final String? selectedSide;
  final List<String> removedIngredients;
  // Firestore `combos` collection deal reference (distinct from `menu_items`)
  final bool isComboDeal;
  final String? comboDealId;
  final int? maxQuantityPerOrder;
  final double? taxPercent;
  final bool? isTaxInclusive;

  KioskCartItem({
    required this.productId,
    required this.name,
    required this.nameAr,
    required this.price,
    this.imageUrl,
    this.categoryId,
    this.categoryName,
    this.quantity = 1,
    this.notes = '',
    this.addons = const [],
    this.dishCost,
    this.comboType = KioskComboMealType.none,
    this.comboPriceAddition = 0.0,
    this.selectedDrink,
    this.selectedSide,
    this.removedIngredients = const [],
    this.isComboDeal = false,
    this.comboDealId,
    this.maxQuantityPerOrder,
    this.taxPercent,
    this.isTaxInclusive,
  });

  bool get isCombo => isComboDeal || comboType != KioskComboMealType.none;

  double get unitPrice {
    final addonTotal =
        addons.fold(0.0, (acc, a) => acc + (a.price * a.count));
    return price + comboPriceAddition + addonTotal;
  }

  double get subtotal {
    final addonTotal = addons.fold(
        0.0, (acc, a) => acc + (a.price * a.count * quantity));
    final baseAndCombo = (price + comboPriceAddition) * quantity;
    return double.parse((baseAndCombo + addonTotal).toStringAsFixed(2));
  }

  KioskCartItem copyWith({
    int? quantity,
    String? notes,
    List<PosAddon>? addons,
    double? dishCost,
    KioskComboMealType? comboType,
    double? comboPriceAddition,
    String? selectedDrink,
    String? selectedSide,
    List<String>? removedIngredients,
    bool? isComboDeal,
    String? comboDealId,
    int? maxQuantityPerOrder,
    double? taxPercent,
    bool? isTaxInclusive,
  }) {
    return KioskCartItem(
      productId: productId,
      name: name,
      nameAr: nameAr,
      price: price,
      imageUrl: imageUrl,
      categoryId: categoryId,
      categoryName: categoryName,
      quantity: quantity ?? this.quantity,
      notes: notes ?? this.notes,
      addons: addons ?? this.addons,
      dishCost: dishCost ?? this.dishCost,
      comboType: comboType ?? this.comboType,
      comboPriceAddition: comboPriceAddition ?? this.comboPriceAddition,
      selectedDrink: selectedDrink ?? this.selectedDrink,
      selectedSide: selectedSide ?? this.selectedSide,
      removedIngredients: removedIngredients ?? this.removedIngredients,
      isComboDeal: isComboDeal ?? this.isComboDeal,
      comboDealId: comboDealId ?? this.comboDealId,
      maxQuantityPerOrder: maxQuantityPerOrder ?? this.maxQuantityPerOrder,
      taxPercent: taxPercent ?? this.taxPercent,
      isTaxInclusive: isTaxInclusive ?? this.isTaxInclusive,
    );
  }

  /// Convert to PosCartItem for submission via PosFirestoreMutationService
  PosCartItem toPosCartItem() {
    final parts = <String>[];
    if (notes.trim().isNotEmpty) parts.add(notes.trim());
    if (isComboDeal && !notes.contains('[Combo Deal]')) {
      parts.add('[Combo Deal]');
    }
    if (comboType == KioskComboMealType.mediumMeal) parts.add('[Medium Meal]');
    if (comboType == KioskComboMealType.largeMeal) parts.add('[Large Meal]');
    if (selectedSide != null && selectedSide!.trim().isNotEmpty) parts.add('Side: ${selectedSide!.trim()}');
    if (selectedDrink != null && selectedDrink!.trim().isNotEmpty) parts.add('Drink: ${selectedDrink!.trim()}');
    if (removedIngredients.isNotEmpty) parts.add('No: ${removedIngredients.join(', ')}');

    final fullNotes = parts.join(' • ');

    return PosCartItem(
      productId: productId,
      name: name,
      nameAr: nameAr.isEmpty ? null : nameAr,
      price: price + comboPriceAddition,
      imageUrl: imageUrl,
      categoryId: categoryId,
      categoryName: categoryName,
      quantity: quantity,
      notes: fullNotes,
      addons: List<PosAddon>.from(addons),
      dishCost: dishCost,
      taxPercent: taxPercent ?? 0.0,
      isTaxInclusive: isTaxInclusive ?? false,
    );
  }
}

// ── Provider ──────────────────────────────────────────────────────────────────

class CustomerKioskProvider extends ChangeNotifier {
  // ── Session state ──
  bool _isActive = false;
  String _activeBranchId = '';
  KioskOrderType _orderType = KioskOrderType.takeaway;
  KioskLanguage _language = KioskLanguage.english;
  KioskPage _currentPage = KioskPage.attract;
  String? _tableNumber;
  String? _selectedTableId;
  String? _selectedTableName;
  String? _activeDraftOperationId;
  String _customerName = '';
  String _customerPhone = '';
  bool _isBranchOpen = true;
  KioskSettings _settings = const KioskSettings();

  // ── Reachability & Accessibility ──
  bool _isAccessibilityMode = false;

  // ── Out-of-Service / Maintenance mode ──
  bool _isOutOfService = false;
  String _outOfServiceReason = '';

  // ── Inactivity Countdown Warning ──
  bool _inactivityWarningVisible = false;
  int _inactivityCountdown = 15;

  // ── Payment state ──
  KioskPaymentChoice _paymentChoice = KioskPaymentChoice.none;
  KioskGatewayStatus _gatewayStatus = KioskGatewayStatus.idle;
  bool _isSubmittingOrder = false;
  String? _gatewayTransactionId;
  String? _gatewayErrorMessage;

  StreamSubscription<bool>? _branchStatusSub;
  StreamSubscription<List<PromoSaleModel>>? _promoSalesSub;
  List<PromoSaleModel> _activePromoSales = const [];

  // ── Cart state ──
  final List<KioskCartItem> _cartItems = [];

  // ── Last submitted order ──
  String? _lastOrderId;
  double? _lastOrderTotal;
  int? _lastOrderItemCount;
  String? _lastOrderPhone;
  KioskOrderType? _lastOrderType;
  String? _lastOrderTableName;

  @override
  void dispose() {
    _branchStatusSub?.cancel();
    _promoSalesSub?.cancel();
    super.dispose();
  }

  // ── Getters ──────────────────────────────────────────────────────────────────
  bool get isActive => _isActive;
  String get activeBranchId => _activeBranchId;
  List<String> get activeBranchIds =>
      _activeBranchId.isNotEmpty ? [_activeBranchId] : const [];
  KioskOrderType get orderType => _orderType;
  KioskLanguage get language => _language;
  KioskPage get currentPage => _currentPage;
  String? get tableNumber => _tableNumber;
  String? get selectedTableId => _selectedTableId;
  String? get selectedTableName => _selectedTableName;
  String? get activeDraftOperationId => _activeDraftOperationId;
  String get customerName => _customerName;
  String get customerPhone => _customerPhone;
  bool get isBranchOpen => _isBranchOpen;
  String? get lastOrderId => _lastOrderId;
  double? get lastOrderTotal => _lastOrderTotal;
  int? get lastOrderItemCount => _lastOrderItemCount;
  String? get lastOrderPhone => _lastOrderPhone;
  KioskOrderType? get lastOrderType => _lastOrderType;
  String? get lastOrderTableName => _lastOrderTableName;
  bool get hasValidCustomerPhone =>
      QatarPhoneValidator.isValidQatarMobile(_customerPhone);
  KioskSettings get settings => _settings;

  bool get isAccessibilityMode => _isAccessibilityMode;
  bool get isOutOfService => _isOutOfService;
  String get outOfServiceReason => _outOfServiceReason;
  bool get inactivityWarningVisible => _inactivityWarningVisible;
  int get inactivityCountdown => _inactivityCountdown;

  KioskPaymentChoice get paymentChoice => _paymentChoice;
  KioskGatewayStatus get gatewayStatus => _gatewayStatus;
  bool get isSubmittingOrder => _isSubmittingOrder;
  bool get isPaymentInProgress =>
      _isSubmittingOrder ||
      _gatewayStatus == KioskGatewayStatus.connecting ||
      _gatewayStatus == KioskGatewayStatus.waitingForCard ||
      _gatewayStatus == KioskGatewayStatus.processing;
  String? get gatewayTransactionId => _gatewayTransactionId;
  String? get gatewayErrorMessage => _gatewayErrorMessage;

  List<KioskCartItem> get cartItems => List.unmodifiable(_cartItems);

  bool get isEmpty => _cartItems.isEmpty;

  int get itemCount =>
      _cartItems.fold(0, (acc, item) => acc + item.quantity);

  List<PromoSaleModel> get activePromoSales =>
      List.unmodifiable(_activePromoSales);

  void setActivePromoSales(List<PromoSaleModel> sales) {
    _activePromoSales = List<PromoSaleModel>.unmodifiable(sales);
    notifyListeners();
  }

  PromoEvaluationResult get activePromoResult {
    if (_cartItems.isEmpty || _activePromoSales.isEmpty) {
      return PromoEvaluationResult.none;
    }
    final lines = _cartItems
        .map((i) => DiscountCartLine(
              productId: i.productId,
              categoryId: i.categoryId,
              unitPrice: i.unitPrice,
              quantity: i.quantity,
              lineSubtotal: i.subtotal,
              isComboDeal: i.isComboDeal,
            ))
        .toList();
    return DiscountEngine.evaluatePromoSales(
      sales: _activePromoSales,
      lines: lines,
      subtotal: subtotal,
      channel: 'kiosk',
      nowQatar: TimeUtils.nowQatar(),
    );
  }

  double get discountAmount => activePromoResult.discountAmount;

  EffectiveTaxResult get _effectiveTaxResult {
    if (_cartItems.isEmpty) {
      return const EffectiveTaxResult(
        exclusiveTax: 0.0,
        inclusiveTax: 0.0,
        totalTax: 0.0,
        discountScale: 1.0,
      );
    }
    double rawExclusive = 0.0;
    double rawInclusive = 0.0;
    for (final item in _cartItems) {
      final pct = item.taxPercent ?? _settings.taxPercent;
      if (pct <= 0) continue;
      final isInclusive = item.isTaxInclusive ?? false;
      if (isInclusive) {
        rawInclusive += item.subtotal * (pct / (100.0 + pct));
      } else {
        rawExclusive += item.subtotal * (pct / 100.0);
      }
    }
    return DiscountEngine.computeEffectiveTax(
      subtotal: subtotal,
      orderDiscount: discountAmount,
      exclusiveTax: rawExclusive,
      inclusiveTax: rawInclusive,
    );
  }

  double get subtotal =>
      double.parse(_cartItems.fold(0.0, (acc, item) => acc + item.subtotal).toStringAsFixed(2));

  double get taxAmount =>
      _effectiveTaxResult.exclusiveTax.clamp(0.0, 999999.0);

  double get inclusiveTaxAmount =>
      _effectiveTaxResult.inclusiveTax.clamp(0.0, 999999.0);

  double get total => double.parse(
        ((subtotal - discountAmount).clamp(0.0, double.infinity) + taxAmount)
            .toStringAsFixed(2),
      );

  // ── Session control ───────────────────────────────────────────────────────────

  void activate({
    required String branchId,
    KioskOrderType orderType = KioskOrderType.takeaway,
    required KioskSettings settings,
  }) {
    _isActive = true;
    _settings = settings;
    _activeBranchId = branchId;
    _orderType = orderType;
    _language = KioskLanguage.english;
    _currentPage = KioskPage.attract;
    _cartItems.clear();
    _lastOrderId = null;
    _lastOrderTotal = null;
    _lastOrderItemCount = null;
    _lastOrderPhone = null;
    _lastOrderType = null;
    _lastOrderTableName = null;
    _tableNumber = null;
    _selectedTableId = null;
    _selectedTableName = null;
    _activeDraftOperationId = null;
    _customerName = '';
    _customerPhone = '';
    _isAccessibilityMode = false;
    _isOutOfService = settings.isOutOfService;
    _outOfServiceReason = settings.outOfServiceMessage;
    _inactivityWarningVisible = false;
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _isSubmittingOrder = false;
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    
    try {
      _branchStatusSub?.cancel();
      _branchStatusSub = CustomerKioskService.instance
          .watchBranchStatus(branchId)
          .listen(
        (isOpen) {
          _isBranchOpen = isOpen;
          notifyListeners();
        },
        onError: (_) {
          _isBranchOpen = false;
          notifyListeners();
        },
      );
    } catch (_) {}

    try {
      _promoSalesSub?.cancel();
      _promoSalesSub = CustomerKioskService.instance
          .watchActivePromoSales([branchId])
          .listen(
        (sales) {
          _activePromoSales = sales;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('⚠️ Kiosk promo sales stream error: $e');
        },
      );
    } catch (e) {
      debugPrint('⚠️ Failed to subscribe to kiosk promo sales: $e');
    }

    notifyListeners();
  }

  void deactivate() {
    _isActive = false;
    _activeBranchId = '';
    _cartItems.clear();
    _activePromoSales = const [];
    _lastOrderId = null;
    _lastOrderTotal = null;
    _lastOrderItemCount = null;
    _lastOrderPhone = null;
    _lastOrderType = null;
    _lastOrderTableName = null;
    _tableNumber = null;
    _selectedTableId = null;
    _selectedTableName = null;
    _activeDraftOperationId = null;
    _customerName = '';
    _customerPhone = '';
    _currentPage = KioskPage.attract;
    _isAccessibilityMode = false;
    _inactivityWarningVisible = false;
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _isSubmittingOrder = false;
    
    _branchStatusSub?.cancel();
    _branchStatusSub = null;
    _promoSalesSub?.cancel();
    _promoSalesSub = null;
    
    notifyListeners();
  }

  // ── Accessibility & Reachability ──────────────────────────────────────────────

  void toggleAccessibilityMode() {
    _isAccessibilityMode = !_isAccessibilityMode;
    notifyListeners();
  }

  // ── Out-of-Service / Maintenance ──────────────────────────────────────────────

  void setOutOfService(bool outOfService, {String reason = ''}) {
    _isOutOfService = outOfService;
    _outOfServiceReason = reason;
    notifyListeners();
  }

  // ── Inactivity Countdown Warning ──────────────────────────────────────────────

  void showInactivityWarning(int seconds) {
    _inactivityWarningVisible = true;
    _inactivityCountdown = seconds;
    notifyListeners();
  }

  void updateInactivityCountdown(int seconds) {
    _inactivityCountdown = seconds;
    notifyListeners();
  }

  void hideInactivityWarning() {
    _inactivityWarningVisible = false;
    notifyListeners();
  }

  // ── Payment Choice & Gateway ──────────────────────────────────────────────────

  void setPaymentChoice(KioskPaymentChoice choice) {
    _paymentChoice = choice;
    notifyListeners();
  }

  void setGatewayStatus(
    KioskGatewayStatus status, {
    String? txId,
    String? error,
  }) {
    _gatewayStatus = status;
    if (txId != null) _gatewayTransactionId = txId;
    if (error != null) _gatewayErrorMessage = error;
    notifyListeners();
  }

  void setSubmittingOrder(bool submitting) {
    if (_isSubmittingOrder == submitting) return;
    _isSubmittingOrder = submitting;
    if (submitting) _inactivityWarningVisible = false;
    notifyListeners();
  }

  void resetPayment() {
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _isSubmittingOrder = false;
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    notifyListeners();
  }

  // ── Navigation ────────────────────────────────────────────────────────────────

  void goToPage(KioskPage page) {
    // Single-flow Chowking kiosk skips Dine-In / Takeaway selection and goes
    // directly to the menu.
    _currentPage = page == KioskPage.diningOption ? KioskPage.menu : page;
    if (page == KioskPage.diningOption || page == KioskPage.menu) {
      _orderType = KioskOrderType.takeaway;
    }
    _inactivityWarningVisible = false;
    notifyListeners();
  }

  // ── Language ──────────────────────────────────────────────────────────────────

  void setLanguage(KioskLanguage lang) {
    _language = lang;
    notifyListeners();
  }

  void toggleLanguage() {
    _language = _language == KioskLanguage.english
        ? KioskLanguage.arabic
        : KioskLanguage.english;
    notifyListeners();
  }

  bool get isArabic => _language == KioskLanguage.arabic;

  // ── Order type ────────────────────────────────────────────────────────────────

  void setOrderType(KioskOrderType type) {
    _orderType = type;
    if (type == KioskOrderType.takeaway) {
      _tableNumber = null;
      _selectedTableId = null;
      _selectedTableName = null;
    }
    notifyListeners();
  }

  void setTableNumber(String? tableNo) {
    _tableNumber = tableNo?.trim().isEmpty == true ? null : tableNo?.trim();
    notifyListeners();
  }

  void setSelectedTable({
    required String tableId,
    required String tableNumber,
    required String tableName,
  }) {
    _selectedTableId = tableId.trim();
    _tableNumber = tableNumber.trim();
    _selectedTableName = tableName.trim();
    notifyListeners();
  }

  void clearSelectedTable() {
    _selectedTableId = null;
    _tableNumber = null;
    _selectedTableName = null;
    notifyListeners();
  }

  void updateSettings(KioskSettings newSettings) {
    _settings = newSettings;
    _isOutOfService = newSettings.isOutOfService;
    _outOfServiceReason = newSettings.outOfServiceMessage;
    notifyListeners();
  }

  String ensureDraftOperationId(String branchId) {
    if (_activeDraftOperationId != null && _activeDraftOperationId!.isNotEmpty) {
      return _activeDraftOperationId!;
    }
    final cleanBranch = branchId.trim().isEmpty ? 'branch' : branchId.trim();
    _activeDraftOperationId =
        'kiosk_${cleanBranch}_${DateTime.now().microsecondsSinceEpoch}';
    return _activeDraftOperationId!;
  }

  void clearDraftOperationId() {
    _activeDraftOperationId = null;
  }

  void setCustomerName(String name) {
    _customerName = name.trim();
    notifyListeners();
  }

  void setCustomerPhone(String phone) {
    _customerPhone = phone;
    notifyListeners();
  }

  // ── Cart operations ───────────────────────────────────────────────────────────

  int _comboDealQuantityInCart(String comboDealId, {int? excludeIndex}) {
    final targetId = comboDealId.trim();
    if (targetId.isEmpty) return 0;
    int total = 0;
    for (int i = 0; i < _cartItems.length; i++) {
      if (excludeIndex != null && i == excludeIndex) continue;
      final ci = _cartItems[i];
      if (!ci.isComboDeal) continue;
      final cid = (ci.comboDealId ?? ci.productId).trim();
      if (cid == targetId) total += ci.quantity;
    }
    return total;
  }

  void addItem(KioskCartItem item) {
    if (item.productId.trim().isEmpty) return;

    int qtyToAdd = item.quantity;
    if (item.isComboDeal &&
        item.maxQuantityPerOrder != null &&
        item.maxQuantityPerOrder! > 0) {
      final cid = (item.comboDealId ?? item.productId).trim();
      final existingComboQty = _comboDealQuantityInCart(cid);
      final remaining = item.maxQuantityPerOrder! - existingComboQty;
      if (remaining <= 0) {
        debugPrint(
            '⚠️ Combo "$cid" reached maxQuantityPerOrder (${item.maxQuantityPerOrder})');
        return;
      }
      if (qtyToAdd > remaining) qtyToAdd = remaining;
    }

    // Merge only if product, combo deal, combo upgrade, drink/side, removals,
    // notes, and add-ons (including add-on quantities) all match exactly.
    final normalizedNotes = item.notes.trim();
    final existingIndex = _cartItems.indexWhere((i) {
      if (i.productId != item.productId) return false;
      if (i.isComboDeal != item.isComboDeal) return false;
      if (i.comboDealId != item.comboDealId) return false;
      if (i.comboType != item.comboType) return false;
      if (i.selectedDrink != item.selectedDrink) return false;
      if (i.selectedSide != item.selectedSide) return false;
      if (i.notes.trim() != normalizedNotes) return false;
      if (i.removedIngredients.length != item.removedIngredients.length) return false;
      if (i.addons.length != item.addons.length) return false;

      // Sort addons by canonical name/id so order never prevents merging
      final iAddons = List<PosAddon>.from(i.addons)
        ..sort((a, b) => '${a.id ?? ''}:${a.name}'.compareTo('${b.id ?? ''}:${b.name}'));
      final itemAddons = List<PosAddon>.from(item.addons)
        ..sort((a, b) => '${a.id ?? ''}:${a.name}'.compareTo('${b.id ?? ''}:${b.name}'));

      for (int k = 0; k < iAddons.length; k++) {
        if (iAddons[k].id != itemAddons[k].id ||
            iAddons[k].name != itemAddons[k].name ||
            iAddons[k].price != itemAddons[k].price ||
            iAddons[k].count != itemAddons[k].count) {
          return false;
        }
      }

      // Check removals
      final iRemovals = Set.from(i.removedIngredients);
      final itemRemovals = Set.from(item.removedIngredients);
      if (!iRemovals.containsAll(itemRemovals)) return false;

      return true;
    });

    final potentialNewTotal = itemCount + qtyToAdd;
    if (potentialNewTotal > 100) {
      debugPrint('⚠️ Kiosk cart full (max 100 items total)');
      return;
    }

    if (existingIndex != -1) {
      _cartItems[existingIndex].quantity =
          (_cartItems[existingIndex].quantity + qtyToAdd).clamp(1, 99);
    } else {
      if (_cartItems.length >= 50) {
        debugPrint('⚠️ Kiosk cart full (max 50 unique items)');
        return;
      }
      _cartItems.add(
        qtyToAdd == item.quantity ? item : item.copyWith(quantity: qtyToAdd),
      );
    }
    notifyListeners();
  }

  void removeItem(int index) {
    if (index >= 0 && index < _cartItems.length) {
      _cartItems.removeAt(index);
      notifyListeners();
    }
  }

  void updateQuantity(int index, int qty) {
    if (index < 0 || index >= _cartItems.length) return;
    if (qty <= 0) {
      _cartItems.removeAt(index);
    } else {
      final cartItem = _cartItems[index];
      int targetQty = qty.clamp(1, 99);
      if (cartItem.isComboDeal &&
          cartItem.maxQuantityPerOrder != null &&
          cartItem.maxQuantityPerOrder! > 0) {
        final cid = (cartItem.comboDealId ?? cartItem.productId).trim();
        final otherComboQty = _comboDealQuantityInCart(cid, excludeIndex: index);
        final maxForLine = (cartItem.maxQuantityPerOrder! - otherComboQty)
            .clamp(0, 99);
        if (maxForLine <= 0) return;
        if (targetQty > maxForLine) targetQty = maxForLine;
      }
      final itemOldQty = cartItem.quantity;
      final difference = targetQty - itemOldQty;
      if (itemCount + difference > 100) {
        debugPrint('⚠️ Kiosk cart full (max 100 items total)');
        return;
      }
      cartItem.quantity = targetQty;
    }
    notifyListeners();
  }

  void updateNotes(int index, String notes) {
    if (index >= 0 && index < _cartItems.length) {
      _cartItems[index].notes = notes;
      notifyListeners();
    }
  }

  void clearCart() {
    _cartItems.clear();
    _tableNumber = null;
    _selectedTableId = null;
    _selectedTableName = null;
    _activeDraftOperationId = null;
    _customerName = '';
    _customerPhone = '';
    _lastOrderId = null;
    _lastOrderTotal = null;
    _lastOrderItemCount = null;
    _lastOrderPhone = null;
    _lastOrderType = null;
    _lastOrderTableName = null;
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _isSubmittingOrder = false;
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    _inactivityWarningVisible = false;
    notifyListeners();
  }

  // ── Order completion ─────────────────────────────────────────────────────────

  void onOrderPlaced(
    String orderId, {
    double? totalAmount,
    int? itemCount,
    String? customerPhone,
    KioskOrderType? orderType,
    String? tableName,
  }) {
    _lastOrderId = orderId;
    _lastOrderTotal = totalAmount ?? total;
    _lastOrderItemCount = itemCount ?? this.itemCount;
    _lastOrderPhone = customerPhone ?? _customerPhone;
    _lastOrderType = orderType ?? _orderType;
    _lastOrderTableName = tableName ?? _selectedTableName ?? _tableNumber;
    _activeDraftOperationId = null;
    _isSubmittingOrder = false;
    _cartItems.clear();
    _currentPage = KioskPage.confirmation;
    _inactivityWarningVisible = false;
    notifyListeners();
  }

  void resetAfterConfirmation() {
    _lastOrderId = null;
    _lastOrderTotal = null;
    _lastOrderItemCount = null;
    _lastOrderPhone = null;
    _lastOrderType = null;
    _lastOrderTableName = null;
    _tableNumber = null;
    _selectedTableId = null;
    _selectedTableName = null;
    _activeDraftOperationId = null;
    _customerName = '';
    _customerPhone = '';
    _language = KioskLanguage.english;
    _isAccessibilityMode = false;
    _orderType = KioskOrderType.takeaway;
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _isSubmittingOrder = false;
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    _inactivityWarningVisible = false;
    _currentPage = KioskPage.attract;
    notifyListeners();
  }
}
