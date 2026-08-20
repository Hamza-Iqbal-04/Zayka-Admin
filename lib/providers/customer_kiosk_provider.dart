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

enum KioskPage { attract, menu, cart, confirmation }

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
  });

  double get unitPrice {
    final addonTotal = addons.fold(0.0, (acc, a) => acc + a.price);
    return price + addonTotal;
  }

  double get subtotal {
    final addonTotal = addons.fold(0.0, (acc, a) => acc + a.price * quantity);
    return double.parse((price * quantity + addonTotal).toStringAsFixed(2));
  }

  KioskCartItem copyWith({
    int? quantity,
    String? notes,
    List<PosAddon>? addons,
    double? dishCost,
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
    );
  }

  /// Convert to PosCartItem for submission via PosFirestoreMutationService
  PosCartItem toPosCartItem() {
    return PosCartItem(
      productId: productId,
      name: name,
      nameAr: nameAr.isEmpty ? null : nameAr,
      price: price,
      imageUrl: imageUrl,
      categoryId: categoryId,
      categoryName: categoryName,
      quantity: quantity,
      notes: notes,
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
  String _customerName = '';
  String _customerPhone = '';
  bool _isBranchOpen = true;
  KioskSettings _settings = const KioskSettings();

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
  KioskOrderType get orderType => _orderType;
  KioskLanguage get language => _language;
  KioskPage get currentPage => _currentPage;
  String? get tableNumber => _tableNumber;
  String get customerName => _customerName;
  String get customerPhone => _customerPhone;
  bool get isBranchOpen => _isBranchOpen;
  String? get lastOrderId => _lastOrderId;
  KioskSettings get settings => _settings;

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

  void activate({required String branchId, KioskOrderType orderType = KioskOrderType.takeaway, required KioskSettings settings}) {
    _isActive = true;
    _settings = settings;
    _activeBranchId = branchId;
    _orderType = orderType;
    _language = KioskLanguage.english;
    _currentPage = KioskPage.attract;
    _cartItems.clear();
    _lastOrderId = null;
    _tableNumber = null;
    _customerName = '';
    _customerPhone = '';
    
    _branchStatusSub?.cancel();
    _branchStatusSub = CustomerKioskService.instance.watchBranchStatus(branchId).listen((isOpen) {
      _isBranchOpen = isOpen;
      notifyListeners();
    });

    notifyListeners();
  }

  void deactivate() {
    _isActive = false;
    _activeBranchId = '';
    _cartItems.clear();
    _lastOrderId = null;
    _tableNumber = null;
    _customerName = '';
    _customerPhone = '';
    _currentPage = KioskPage.attract;
    
    _branchStatusSub?.cancel();
    _branchStatusSub = null;
    
    notifyListeners();
  }

  // ── Navigation ────────────────────────────────────────────────────────────────

  void goToPage(KioskPage page) {
    _currentPage = page;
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
    if (type == KioskOrderType.takeaway) _tableNumber = null;
    notifyListeners();
  }

  void setTableNumber(String? tableNo) {
    _tableNumber = tableNo?.trim().isEmpty == true ? null : tableNo?.trim();
    notifyListeners();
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

    // Merge if same product + same addons
    final existingIndex = _cartItems.indexWhere((i) {
      if (i.productId != item.productId) return false;
      if (i.addons.length != item.addons.length) return false;

      // Sort addons by name to ensure consistent matching regardless of order
      final iAddons = List.from(i.addons)..sort((a, b) => a.name.compareTo(b.name));
      final itemAddons = List.from(item.addons)..sort((a, b) => a.name.compareTo(b.name));

      for (int k = 0; k < iAddons.length; k++) {
        if (iAddons[k].name != itemAddons[k].name ||
            iAddons[k].price != itemAddons[k].price) return false;
      }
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
    _customerName = '';
    _customerPhone = '';
    _lastOrderId = null;
    notifyListeners();
  }

  // ── Order completion ─────────────────────────────────────────────────────────

  void onOrderPlaced(String orderId) {
    _lastOrderId = orderId;
    _cartItems.clear();
    _currentPage = KioskPage.confirmation;
    notifyListeners();
  }

  void resetAfterConfirmation() {
    _lastOrderId = null;
    _tableNumber = null;
    _customerName = '';
    _customerPhone = '';
    _currentPage = KioskPage.attract;
    notifyListeners();
  }
}
