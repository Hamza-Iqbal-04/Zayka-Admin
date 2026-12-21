// lib/providers/customer_kiosk_provider.dart
// Customer self-service kiosk state — completely isolated from KioskModeProvider.
// DO NOT import or touch KioskModeProvider from this file.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../services/kiosk/customer_kiosk_service.dart';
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
  });

  bool get isCombo => comboType != KioskComboMealType.none;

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
    );
  }

  /// Convert to PosCartItem for submission via PosFirestoreMutationService
  PosCartItem toPosCartItem() {
    final parts = <String>[];
    if (notes.trim().isNotEmpty) parts.add(notes.trim());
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
  String? _gatewayTransactionId;
  String? _gatewayErrorMessage;

  StreamSubscription<bool>? _branchStatusSub;

  // ── Cart state ──
  final List<KioskCartItem> _cartItems = [];

  // ── Last submitted order ──
  String? _lastOrderId;

  @override
  void dispose() {
    _branchStatusSub?.cancel();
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
  KioskSettings get settings => _settings;

  bool get isAccessibilityMode => _isAccessibilityMode;
  bool get isOutOfService => _isOutOfService;
  String get outOfServiceReason => _outOfServiceReason;
  bool get inactivityWarningVisible => _inactivityWarningVisible;
  int get inactivityCountdown => _inactivityCountdown;

  KioskPaymentChoice get paymentChoice => _paymentChoice;
  KioskGatewayStatus get gatewayStatus => _gatewayStatus;
  bool get isPaymentInProgress =>
      _gatewayStatus == KioskGatewayStatus.connecting ||
      _gatewayStatus == KioskGatewayStatus.waitingForCard ||
      _gatewayStatus == KioskGatewayStatus.processing;
  String? get gatewayTransactionId => _gatewayTransactionId;
  String? get gatewayErrorMessage => _gatewayErrorMessage;

  List<KioskCartItem> get cartItems => List.unmodifiable(_cartItems);

  bool get isEmpty => _cartItems.isEmpty;

  int get itemCount =>
      _cartItems.fold(0, (acc, item) => acc + item.quantity);

  double get subtotal =>
      double.parse(_cartItems.fold(0.0, (acc, item) => acc + item.subtotal).toStringAsFixed(2));

  double get taxAmount =>
      double.parse((subtotal * _settings.taxPercent / 100).toStringAsFixed(2)).clamp(0.0, 999999.0);

  double get total => double.parse((subtotal + taxAmount).toStringAsFixed(2));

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
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    
    try {
      _branchStatusSub?.cancel();
      _branchStatusSub = CustomerKioskService.instance
          .watchBranchStatus(branchId)
          .listen((isOpen) {
        _isBranchOpen = isOpen;
        notifyListeners();
      });
    } catch (_) {}

    notifyListeners();
  }

  void deactivate() {
    _isActive = false;
    _activeBranchId = '';
    _cartItems.clear();
    _lastOrderId = null;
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
    
    _branchStatusSub?.cancel();
    _branchStatusSub = null;
    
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

  void resetPayment() {
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    notifyListeners();
  }

  // ── Navigation ────────────────────────────────────────────────────────────────

  void goToPage(KioskPage page) {
    _currentPage = page;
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

  void addItem(KioskCartItem item) {
    if (item.productId.trim().isEmpty) return;

    // Merge if same product + same combo type + same addons + same removals + same drink/side
    final existingIndex = _cartItems.indexWhere((i) {
      if (i.productId != item.productId) return false;
      if (i.comboType != item.comboType) return false;
      if (i.selectedDrink != item.selectedDrink) return false;
      if (i.selectedSide != item.selectedSide) return false;
      if (i.removedIngredients.length != item.removedIngredients.length) return false;
      if (i.addons.length != item.addons.length) return false;

      // Sort addons by name to ensure consistent matching regardless of order
      final iAddons = List.from(i.addons)..sort((a, b) => a.name.compareTo(b.name));
      final itemAddons = List.from(item.addons)..sort((a, b) => a.name.compareTo(b.name));

      for (int k = 0; k < iAddons.length; k++) {
        if (iAddons[k].name != itemAddons[k].name ||
            iAddons[k].price != itemAddons[k].price) {
          return false;
        }
      }

      // Check removals
      final iRemovals = Set.from(i.removedIngredients);
      final itemRemovals = Set.from(item.removedIngredients);
      if (!iRemovals.containsAll(itemRemovals)) return false;

      return true;
    });

    final potentialNewTotal = itemCount + item.quantity;
    if (potentialNewTotal > 100) {
      debugPrint('⚠️ Kiosk cart full (max 100 items total)');
      return;
    }

    if (existingIndex != -1) {
      _cartItems[existingIndex].quantity =
          (_cartItems[existingIndex].quantity + item.quantity).clamp(1, 99);
    } else {
      if (_cartItems.length >= 50) {
        debugPrint('⚠️ Kiosk cart full (max 50 unique items)');
        return;
      }
      _cartItems.add(item);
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
      final itemOldQty = _cartItems[index].quantity;
      final difference = qty - itemOldQty;
      if (itemCount + difference > 100) {
        debugPrint('⚠️ Kiosk cart full (max 100 items total)');
        return;
      }
      _cartItems[index].quantity = qty.clamp(1, 99);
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
    _paymentChoice = KioskPaymentChoice.none;
    _gatewayStatus = KioskGatewayStatus.idle;
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    _inactivityWarningVisible = false;
    notifyListeners();
  }

  // ── Order completion ─────────────────────────────────────────────────────────

  void onOrderPlaced(String orderId) {
    _lastOrderId = orderId;
    _activeDraftOperationId = null;
    _cartItems.clear();
    _currentPage = KioskPage.confirmation;
    _inactivityWarningVisible = false;
    notifyListeners();
  }

  void resetAfterConfirmation() {
    _lastOrderId = null;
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
    _gatewayTransactionId = null;
    _gatewayErrorMessage = null;
    _inactivityWarningVisible = false;
    _currentPage = KioskPage.attract;
    notifyListeners();
  }
}
