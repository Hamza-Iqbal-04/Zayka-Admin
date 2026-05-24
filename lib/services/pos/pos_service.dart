// lib/services/pos/pos_service.dart
// POS session and cart management service
// ignore_for_file: unused_element

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import '../../constants.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../main.dart';
import 'payment_service.dart';
import 'pos_order_lifecycle.dart';
import 'pos_models.dart';

class _AllocatedPaymentPart {
  final String method;
  final String? label;
  final double amount;
  final double change;
  final double appliedAmount;
  final DateTime timestamp;

  const _AllocatedPaymentPart({
    required this.method,
    this.label,
    required this.amount,
    required this.change,
    required this.appliedAmount,
    required this.timestamp,
  });

  PosPayment toPayment() {
    return PosPayment(
      method: method,
      label: label,
      amount: amount,
      change: change,
      appliedAmount: appliedAmount,
      timestamp: timestamp,
    );
  }
}

enum OrderCancellationOutcome { cancelled, requested }

class OrderCancellationResult {
  final OrderCancellationOutcome outcome;
  final String message;

  const OrderCancellationResult({
    required this.outcome,
    required this.message,
  });

  bool get isCancelled => outcome == OrderCancellationOutcome.cancelled;
  bool get isRequested => outcome == OrderCancellationOutcome.requested;
}

class TableForceClearResult {
  final int ordersClosed;
  final int paidOrdersCompleted;
  final int unpaidOrdersCancelled;
  final int qrSessionsClosed;
  final int serviceRequestsResolved;

  const TableForceClearResult({
    required this.ordersClosed,
    required this.paidOrdersCompleted,
    required this.unpaidOrdersCancelled,
    required this.qrSessionsClosed,
    required this.serviceRequestsResolved,
  });
}

class PosService extends ChangeNotifier {
  static const String posOnlineRequiredMessage =
      'POS needs internet to submit orders safely. Reconnect and try again.';

  // ── Industry-grade limits ──────────────────────────────────
  static const int maxCartItems = 50;
  static const int maxQuantityPerItem = 999;
  static const Duration _firestoreWriteTimeout = Duration(seconds: 30);
  static const Duration _kitchenResponseTimeout = Duration(seconds: 30);
  static const double _currencyEpsilon = 0.01;
  static const String cancellationStatusPending = 'pending';
  static const String cancellationStatusApproved = 'approved';
  static const String cancellationStatusRejected = 'rejected';
  static const String cancellationStatusCancelled = 'cancelled';
  static final FirebaseFunctions _posFunctions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  static Map<String, dynamic> _onlineSyncRecoveryFields({String? by}) {
    return {
      'offlineUpdated': false,
      'offlineSyncStatus': 'synced',
      'offlineSyncedAt': FieldValue.serverTimestamp(),
      if (by != null && by.trim().isNotEmpty) 'offlineSyncedBy': by.trim(),
    };
  }

  static bool canApproveCancellation(UserScopeService userScope) {
    final role =
        userScope.role.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    return userScope.isSuperAdmin ||
        role == 'super_admin' ||
        role == 'superadmin' ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        role == 'branch_manager' ||
        role == 'branchmanager' ||
        role == 'manager' ||
        role == 'admin';
  }

  static bool canManageForceClearPin(UserScopeService userScope) {
    final role =
        userScope.role.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    return userScope.isDevAdmin ||
        userScope.isSuperAdmin ||
        role == 'dev_admin' ||
        role == 'devadmin' ||
        role == 'super_admin' ||
        role == 'superadmin' ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        role == 'branch_manager' ||
        role == 'branchmanager' ||
        role == 'manager' ||
        role == 'admin';
  }

  static String cancellationRequestStatus(Map<String, dynamic> data) {
    final nested = data['cancellationRequest'];
    if (nested is Map && nested['status'] != null) {
      return nested['status'].toString().trim().toLowerCase();
    }
    return (data['cancellationApprovalStatus'] ??
            data['cancellationRequestStatus'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
  }

  static bool hasPendingCancellationRequest(Map<String, dynamic> data) =>
      cancellationRequestStatus(data) == cancellationStatusPending;

  static String cancellationRequestReason(Map<String, dynamic> data) {
    final nested = data['cancellationRequest'];
    if (nested is Map && nested['reason'] != null) {
      return nested['reason'].toString();
    }
    return (data['cancellationRequestReason'] ?? '').toString();
  }

  static String cancellationRequestBy(Map<String, dynamic> data) {
    final nested = data['cancellationRequest'];
    if (nested is Map && nested['requestedBy'] != null) {
      return nested['requestedBy'].toString();
    }
    return (data['cancellationRequestedBy'] ?? '').toString();
  }

  static bool canCreateCancellationRequest(Map<String, dynamic> data) {
    if (hasPendingCancellationRequest(data)) return false;
    if (PosOrderLifecycle.isCancelled(data) ||
        PosOrderLifecycle.isCompleted(data)) {
      return false;
    }
    final status = AppConstants.normalizeStatus(data['status']?.toString());
    return status.isNotEmpty && !AppConstants.isTerminalStatus(status);
  }

  static String _sanitizeCancellationReason(String? reason) {
    final clean = (reason ?? '').trim();
    if (clean.isEmpty) {
      throw Exception('Cancellation reason is required.');
    }
    return clean.length > AppConstants.maxNotesLength
        ? clean.substring(0, AppConstants.maxNotesLength)
        : clean;
  }

  static List<String> _branchIdsFromData(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    final ids =
        raw is Iterable ? raw.map((id) => id.toString().trim()) : <String>[];
    final normalized = ids.where((id) => id.isNotEmpty).toSet().toList();
    if (normalized.isNotEmpty) return normalized;
    final legacyBranchId = data['branchId']?.toString().trim();
    if (legacyBranchId != null && legacyBranchId.isNotEmpty) {
      return [legacyBranchId];
    }
    return <String>[];
  }

  static double _safeMoney(dynamic value, {double fallback = 0}) {
    if (value is num && value.isFinite) {
      return _roundMoney(value.toDouble());
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return _roundMoney(parsed);
    }
    return fallback;
  }

  static int _safeQuantity(dynamic value, {int fallback = 1}) {
    if (value is num && value.isFinite) return value.round().clamp(1, 99999);
    if (value is String) {
      final parsed = num.tryParse(value.trim());
      if (parsed != null && parsed.isFinite) {
        return parsed.round().clamp(1, 99999);
      }
    }
    return fallback;
  }

  static List<Map<String, dynamic>> safeOrderItemsFromData(
    Map<String, dynamic> data,
  ) {
    final rawItems = data['items'] ?? data['orderItems'];
    if (rawItems is! Iterable) return <Map<String, dynamic>>[];
    return rawItems.whereType<Map>().map((raw) {
      final item = Map<String, dynamic>.from(raw);
      final qty = _safeQuantity(item['quantity']);
      final price = _safeMoney(item['price']);
      item['quantity'] = qty;
      item['price'] = price;
      item['total'] =
          _safeMoney(item['total'], fallback: _roundMoney(qty * price));
      item['name'] =
          (item['name'] ?? item['menuItemName'] ?? 'Item').toString();
      return item;
    }).toList(growable: false);
  }

  static Map<String, dynamic> normalizeOrderDataForPos(
    Map<String, dynamic> raw, {
    String? fallbackOrderId,
  }) {
    final data = Map<String, dynamic>.from(raw);
    final items = safeOrderItemsFromData(data);
    final subtotal = _roundMoney(items.fold<double>(
      0,
      (runningTotal, item) =>
          runningTotal +
          _safeMoney(item['price']) * _safeQuantity(item['quantity']),
    ));
    final discountPercent = _safeMoney(data['discountPercent']);
    final discount = _safeMoney(
      data['discount'],
      fallback: _roundMoney(subtotal * (discountPercent / 100)),
    );
    final total = _safeMoney(
      data['totalAmount'],
      fallback: _roundMoney(subtotal - discount),
    );

    data['id'] ??= fallbackOrderId;
    data['branchIds'] = _branchIdsFromData(data);
    data['items'] = items;
    data['subtotal'] = subtotal;
    data['discount'] = discount;
    data['totalAmount'] = total < 0 ? 0.0 : total;
    data['itemCount'] = items.fold<int>(
      0,
      (runningTotal, item) => runningTotal + _safeQuantity(item['quantity']),
    );
    data['Order_type'] = PosOrderLifecycle.orderTypeFromData(data);
    data['orderType'] = data['Order_type'];
    data['status'] = AppConstants.normalizeStatus(data['status']?.toString());
    data['_hadExplicitOrderStatus'] =
        (data['orderStatus']?.toString().trim() ?? '').isNotEmpty;
    data['orderStatus'] = PosOrderLifecycle.stageFromData(data);
    data['paymentStatus'] = PosOrderLifecycle.paymentStatusFromData(data);
    return data;
  }

  static bool isTerminalOrderData(Map<String, dynamic> data) {
    final normalized = normalizeOrderDataForPos(data);
    final status = normalized['status']?.toString() ?? '';
    return PosOrderLifecycle.isCancelled(normalized) ||
        PosOrderLifecycle.isCompleted(normalized) ||
        AppConstants.isTerminalStatus(status);
  }

  static void _assertMutableOrderData(
    Map<String, dynamic> data, {
    String action = 'change this order',
    bool allowPaid = false,
  }) {
    final normalized = normalizeOrderDataForPos(data);
    if (PosOrderLifecycle.isCancelled(normalized)) {
      throw Exception('This order is already cancelled. Refresh the screen.');
    }
    if (PosOrderLifecycle.isCompleted(normalized)) {
      throw Exception('This order is already completed. Refresh the screen.');
    }
    if (!allowPaid && PosOrderLifecycle.isPaymentCaptured(normalized)) {
      throw Exception('This order is already paid and cannot $action.');
    }
  }

  static bool _isDineInOrderData(Map<String, dynamic> data) {
    return AppConstants.isDineInOrder(
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
    );
  }

  static bool _stringEqualsLoose(String? a, String? b) {
    final left = a?.trim().toLowerCase();
    final right = b?.trim().toLowerCase();
    return left != null &&
        right != null &&
        left.isNotEmpty &&
        right.isNotEmpty &&
        left == right;
  }

  static bool _matchesTableReference(
    Map<String, dynamic> data, {
    String? tableId,
    String? tableName,
  }) {
    final candidates = <String>[
      data['tableId']?.toString() ?? '',
      data['tableName']?.toString() ?? '',
      data['tableNumber']?.toString() ?? '',
    ].where((value) => value.trim().isNotEmpty).toList();

    if ((tableId == null || tableId.trim().isEmpty) &&
        (tableName == null || tableName.trim().isEmpty)) {
      return true;
    }

    for (final candidate in candidates) {
      if (_stringEqualsLoose(candidate, tableId) ||
          _stringEqualsLoose(candidate, tableName)) {
        return true;
      }
    }
    return false;
  }

  static bool isActiveTableOccupyingOrderData(
    Map<String, dynamic> data, {
    String? tableId,
    String? tableName,
  }) {
    return PosOrderLifecycle.isActiveDineInTableOccupant(
      data,
      tableId: tableId,
      tableName: tableName,
    );
  }

  static bool _branchAccessAllowed({
    required UserScopeService userScope,
    required List<String> orderBranchIds,
  }) {
    if (userScope.isSuperAdmin) return true;
    if (orderBranchIds.isEmpty) return true;
    final assigned =
        userScope.branchIds.map((id) => id.trim().toLowerCase()).toSet();
    return orderBranchIds
        .map((id) => id.trim().toLowerCase())
        .any(assigned.contains);
  }

  // ── Cart State ──────────────────────────────────────────────
  final List<PosCartItem> _cartItems = [];
  PosOrderType _orderType = PosOrderType.dineIn;
  String? _selectedTableId;
  String? _selectedTableName;
  int? _guestCount;
  String _customerName = 'Walk-in Customer';
  String? _customerPhone;
  double _orderDiscount = 0; // Overall order discount %
  String _orderNotes = '';
  bool _isSubmitting = false; // Debounce guard
  final Set<String> _activeOperationIds = <String>{};
  String? _pendingSubmitOperationId;
  String? _existingOrderId; // Legacy: used to track the first active order
  List<DocumentSnapshot> _ongoingOrders = []; // Generalize to DocumentSnapshot
  String? _activeBranchId; // Explicit branch for this POS session
  String?
      _registerSessionId; // Active register session ID for order attribution
  StreamSubscription? _ordersSubscription;
  DateTime? _tableOccupiedAt; // NEW: track when table was seated
  String? _seatingHoldId;
  DateTime? _seatingHoldExpiresAt;

  @override
  void dispose() {
    _disposeSubscription();
    super.dispose();
  }

  /// ✅ NEW: Explicit reset for auth lifecycle
  void reset() {
    debugPrint("🧹 Resetting PosService...");
    _disposeSubscription();
    _cartItems.clear();
    _ongoingOrders = [];
    _activeBranchId = null;
    _existingOrderId = null;
    _selectedTableId = null;
    _selectedTableName = null;
    _guestCount = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _orderDiscount = 0;
    _orderNotes = '';
    _isSubmitting = false;
    _pendingSubmitOperationId = null;
    _tableOccupiedAt = null;
    _seatingHoldId = null;
    _seatingHoldExpiresAt = null;
    notifyListeners();
  }

  // ── Getters ─────────────────────────────────────────────────
  List<PosCartItem> get cartItems => List.unmodifiable(_cartItems);
  PosOrderType get orderType => _orderType;
  String? get selectedTableId => _selectedTableId;
  String? get selectedTableName => _selectedTableName;
  int? get guestCount => _guestCount;
  String get customerName => _customerName;
  String? get customerPhone => _customerPhone;
  double get orderDiscount => _orderDiscount;
  DateTime? get tableOccupiedAt => _tableOccupiedAt;
  String get orderNotes => _orderNotes;
  bool get isEmpty => _cartItems.isEmpty;
  bool get isBusy => _isSubmitting || _activeOperationIds.isNotEmpty;
  int get itemCount => _cartItems.fold(0, (acc, item) => acc + item.quantity);
  bool get isAppendMode => _existingOrderId != null;
  List<DocumentSnapshot> get ongoingOrders => _ongoingOrders;
  String? get activeBranchId => _activeBranchId;
  String? get registerSessionId => _registerSessionId;
  String? get seatingHoldId => _seatingHoldId;
  DateTime? get seatingHoldExpiresAt => _seatingHoldExpiresAt;

  void setRegisterSessionId(String? sessionId) {
    _registerSessionId = sessionId;
  }

  double get subtotal => double.parse(_cartItems
      .fold(0.0, (acc, item) => acc + item.subtotal)
      .toStringAsFixed(2));

  double get discountAmount =>
      double.parse((subtotal * (_orderDiscount / 100)).toStringAsFixed(2));

  double get total =>
      double.parse((subtotal - discountAmount).toStringAsFixed(2));

  double get ongoingTotal => double.parse(_ongoingOrders.fold(0.0, (acc, doc) {
        final raw = doc.data();
        final data = raw is Map<String, dynamic>
            ? normalizeOrderDataForPos(raw, fallbackOrderId: doc.id)
            : raw is Map
                ? normalizeOrderDataForPos(
                    raw.cast<String, dynamic>(),
                    fallbackOrderId: doc.id,
                  )
                : <String, dynamic>{};
        return acc + PosOrderLifecycle.outstandingAmount(data);
      }).toStringAsFixed(2));

  double get grandTotal =>
      double.parse((total + ongoingTotal).toStringAsFixed(2));

  static double _roundMoney(double value) =>
      double.parse(value.toStringAsFixed(2));

  static List<PosPayment> _allocatePaymentAcrossAmounts({
    required PosPayment payment,
    required List<double> dueAmounts,
  }) {
    if (dueAmounts.isEmpty) return const [];

    final normalizedDues = dueAmounts
        .map((amount) => _roundMoney(amount < 0 ? 0 : amount))
        .toList(growable: false);
    final totalDue = _roundMoney(
      normalizedDues.fold(0.0, (dueTotal, amount) => dueTotal + amount),
    );

    if ((payment.appliedAmount - totalDue).abs() > _currencyEpsilon) {
      throw Exception('Payment breakdown does not match the order total');
    }

    if (normalizedDues.length == 1) {
      return <PosPayment>[payment];
    }

    final sourceParts =
        payment.splits.isNotEmpty ? payment.splits : <PosPayment>[payment];
    final orderBreakdowns = List<List<_AllocatedPaymentPart>>.generate(
      normalizedDues.length,
      (_) => <_AllocatedPaymentPart>[],
    );
    final remainingDues = List<double>.from(normalizedDues);

    int currentOrderIndex = 0;
    int? lastTouchedOrderIndex;

    for (final part in sourceParts) {
      var remainingApplied = _roundMoney(part.appliedAmount);
      int? lastOrderForPart;

      while (remainingApplied > _currencyEpsilon &&
          currentOrderIndex < remainingDues.length) {
        final dueRemaining = remainingDues[currentOrderIndex];
        if (dueRemaining <= _currencyEpsilon) {
          currentOrderIndex++;
          continue;
        }

        final appliedSlice = _roundMoney(
          remainingApplied < dueRemaining ? remainingApplied : dueRemaining,
        );
        orderBreakdowns[currentOrderIndex].add(
          _AllocatedPaymentPart(
            method: part.method,
            label: part.label,
            amount: appliedSlice,
            change: 0,
            appliedAmount: appliedSlice,
            timestamp: part.timestamp,
          ),
        );

        remainingDues[currentOrderIndex] =
            _roundMoney(dueRemaining - appliedSlice);
        remainingApplied = _roundMoney(remainingApplied - appliedSlice);
        lastOrderForPart = currentOrderIndex;
        lastTouchedOrderIndex = currentOrderIndex;

        if (remainingDues[currentOrderIndex] <= _currencyEpsilon) {
          currentOrderIndex++;
        }
      }

      final change = _roundMoney(part.change);
      if (change > _currencyEpsilon) {
        final targetIndex = lastOrderForPart ??
            lastTouchedOrderIndex ??
            (normalizedDues.length - 1);
        final targetBreakdown = orderBreakdowns[targetIndex];
        if (targetBreakdown.isNotEmpty && lastOrderForPart == targetIndex) {
          final existing = targetBreakdown.removeLast();
          targetBreakdown.add(
            _AllocatedPaymentPart(
              method: existing.method,
              label: existing.label,
              amount: _roundMoney(existing.amount + change),
              change: _roundMoney(existing.change + change),
              appliedAmount: existing.appliedAmount,
              timestamp: existing.timestamp,
            ),
          );
        } else {
          targetBreakdown.add(
            _AllocatedPaymentPart(
              method: part.method,
              label: part.label,
              amount: change,
              change: change,
              appliedAmount: 0,
              timestamp: part.timestamp,
            ),
          );
        }
      }
    }

    if (remainingDues.any((amount) => amount > _currencyEpsilon)) {
      throw Exception('Unable to allocate guest payments across the order');
    }

    return orderBreakdowns.map((parts) {
      final payments = parts.map((part) => part.toPayment()).toList();
      final amount = _roundMoney(
        payments.fold(
            0.0, (tenderedTotal, part) => tenderedTotal + part.amount),
      );
      final change = _roundMoney(
        payments.fold(0.0, (changeTotal, part) => changeTotal + part.change),
      );
      final appliedAmount = _roundMoney(
        payments.fold(
          0.0,
          (appliedTotal, part) => appliedTotal + part.appliedAmount,
        ),
      );

      if (payments.length == 1) {
        return PosPayment(
          method: payments.first.method,
          label: payments.first.label,
          amount: amount,
          change: change,
          appliedAmount: appliedAmount,
          timestamp: payments.first.timestamp,
        );
      }

      return PosPayment(
        method: 'split',
        label: 'Split Bill',
        amount: amount,
        change: change,
        appliedAmount: appliedAmount,
        splits: payments,
        timestamp: payments.first.timestamp,
      );
    }).toList(growable: false);
  }

  @visibleForTesting
  static List<PosPayment> allocatePaymentAcrossAmountsForTesting({
    required PosPayment payment,
    required List<double> dueAmounts,
  }) {
    return _allocatePaymentAcrossAmounts(
      payment: payment,
      dueAmounts: dueAmounts,
    );
  }

  // ── Cart Operations ─────────────────────────────────────────
  void addItem(PosCartItem item) {
    // Guard: empty product ID
    if (item.productId.trim().isEmpty) return;

    // Check if same product with SAME addons already exists (merge quantities)
    final existingIndex = _cartItems.indexWhere((i) {
      if (i.productId != item.productId) return false;
      if (i.addons.length != item.addons.length) return false;

      // Check if all addons are the same
      for (int k = 0; k < i.addons.length; k++) {
        if (i.addons[k].name != item.addons[k].name ||
            i.addons[k].price != item.addons[k].price) {
          return false;
        }
      }
      return true;
    });

    if (existingIndex != -1) {
      final newQty = _cartItems[existingIndex].quantity + item.quantity;
      _cartItems[existingIndex].quantity = newQty.clamp(1, maxQuantityPerItem);
    } else {
      // Guard: max cart items
      if (_cartItems.length >= maxCartItems) {
        debugPrint('⚠️ Cart full: max $maxCartItems items allowed');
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

  void removeItemById(String productId) {
    _cartItems.removeWhere((i) => i.productId == productId);
    notifyListeners();
  }

  void updateQuantity(int index, int newQuantity) {
    if (index >= 0 && index < _cartItems.length) {
      if (newQuantity <= 0) {
        _cartItems.removeAt(index);
      } else {
        _cartItems[index].quantity = newQuantity.clamp(1, maxQuantityPerItem);
      }
      notifyListeners();
    }
  }

  void updateItemNotes(int index, String notes) {
    if (index >= 0 && index < _cartItems.length) {
      _cartItems[index].notes = notes;
      notifyListeners();
    }
  }

  void updateItemDiscount(int index, double discount) {
    if (index >= 0 && index < _cartItems.length) {
      _cartItems[index].discountPercent = discount.clamp(0, 100);
      notifyListeners();
    }
  }

  void clearCart() {
    _cartItems.clear();
    _selectedTableId = null;
    _selectedTableName = null;
    _guestCount = null;
    _existingOrderId = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _orderDiscount = 0;
    _orderNotes = '';
    _ongoingOrders = [];
    _tableOccupiedAt = null;
    _seatingHoldId = null;
    _seatingHoldExpiresAt = null;
    _disposeSubscription();
    notifyListeners();
  }

  // ── Order Configuration ─────────────────────────────────────
  void setOrderType(PosOrderType type) {
    _orderType = type;
    // Only dine-in needs a table; clear table for takeaway
    if (type == PosOrderType.takeaway) {
      _selectedTableId = null;
      _selectedTableName = null;
      _guestCount = null;
      _seatingHoldId = null;
      _seatingHoldExpiresAt = null;
    }
    notifyListeners();
  }

  void setActiveBranch(String? branchId) {
    _activeBranchId = branchId;
    notifyListeners();
  }

  void selectTable(String tableId, String tableName) {
    _selectedTableId = tableId;
    _selectedTableName = tableName;
    _seatingHoldId = null;
    _seatingHoldExpiresAt = null;
    notifyListeners();
  }

  void setCustomer(String name, {String? phone}) {
    _customerName = name;
    _customerPhone = phone;
    notifyListeners();
  }

  void setOrderDiscount(double discount) {
    _orderDiscount = discount.clamp(0, 100);
    notifyListeners();
  }

  void setOrderNotes(String notes) {
    _orderNotes = notes;
    notifyListeners();
  }

  // ── Cart Validation ─────────────────────────────────────────
  String? validateCart() {
    if (_cartItems.isEmpty) return 'Cart is empty';
    for (final item in _cartItems) {
      if (item.name.trim().isEmpty) return 'Item with empty name found';
      if (item.price < 0) return 'Item "${item.name}" has invalid price';
      if (item.quantity <= 0) return 'Item "${item.name}" has invalid quantity';
    }
    if (_orderType == PosOrderType.dineIn && _selectedTableId == null) {
      return 'Please select a table for dine-in orders';
    }
    return null; // Valid
  }

  // ── Order Submission ────────────────────────────────────────
  /// Loads an existing order into the POS cart for modification.
  /// Used by the Delivery/Orders panel "Load Order" feature.
  Future<void> loadExistingOrder(DocumentSnapshot doc) async {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final orderTypeStr = data['Order_type']?.toString();

    // 1. Clear current cart (NOT ongoing orders)
    _cartItems.clear();
    _orderDiscount = 0;
    _orderNotes = '';

    // 2. Set Context
    final branchId = data['branchIds'] is List
        ? (data['branchIds'] as List).first.toString()
        : '';
    _activeBranchId = branchId.isNotEmpty ? branchId : null;

    if (orderTypeStr == 'dine_in' && data['tableId'] != null) {
      // For dine-in, we use the full table loading logic which handles ongoing orders
      await loadTableContext(data['tableId'].toString(),
          data['tableNumber']?.toString() ?? 'Table',
          guestCount: data['guestCount'] is num
              ? (data['guestCount'] as num).toInt()
              : null,
          branchIds: [branchId]);
    } else {
      // For takeaway, we set append mode manually
      _orderType = PosOrderType.takeaway;
      _selectedTableId = data['tableId']?.toString();
      _selectedTableName = data['tableNumber']?.toString();
      _startSingleOrderListener(doc.id);
    }

    notifyListeners();
  }

  /// Submits the current cart as an order to Firestore.
  /// Returns the created order document ID.
  Future<String> submitOrder({
    required UserScopeService userScope,
    required List<String> branchIds,
    String initialStatus = AppConstants.statusPending,
  }) async {
    // Debounce: prevent double-tap submission
    if (_isSubmitting) {
      throw Exception('Order is already being submitted');
    }

    final validationError = validateCart();
    if (validationError != null) {
      throw Exception(validationError);
    }

    if (branchIds.isEmpty) {
      throw Exception('No branch selected');
    }
    // POS orders should only be associated with a single branch to avoid cross-branch blocking.
    final primaryBranchId = branchIds.first;
    final singleBranchList = [primaryBranchId];
    final isDineInSubmit =
        _orderType == PosOrderType.dineIn && _selectedTableId != null;
    final isOnline = await ConnectionUtils.hasInternetConnection();
    if (!isOnline) {
      throw const OfflineOperationException(posOnlineRequiredMessage);
    }

    // 🛠️ FIX: Allow appending for takeaway orders if they were manually loaded
    final canUseCachedTableContext =
        (isDineInSubmit || _orderType == PosOrderType.takeaway) &&
            _activeBranchId == primaryBranchId;

    if (canUseCachedTableContext && _existingOrderId != null) {
      try {
        return await _appendToExistingOrder(
          userScope: userScope,
          branchIds: singleBranchList,
          initialStatus: initialStatus,
        );
      } catch (e, stackTrace) {
        if (ConnectionUtils.isOfflineError(e)) {
          throw const OfflineOperationException(posOnlineRequiredMessage);
        }
        if (!_isRecoverableAppendTargetError(e)) rethrow;

        // If it was already prepaid or otherwise completed, we fall through
        // to create a new order instead of failing.
        _logError(
          'POS: Append target became stale or prepaid, falling back to new order',
          e,
          stackTrace: stackTrace,
        );

        if (isDineInSubmit) {
          await _syncSelectedTableOrders(singleBranchList, notify: false);
          if (_existingOrderId != null) {
            return _appendToExistingOrder(
              userScope: userScope,
              branchIds: singleBranchList,
              initialStatus: initialStatus,
            );
          }
        } else {
          // For takeaway, clear the existing order ID so we create a fresh one
          _existingOrderId = null;
        }
      }
    }

    _isSubmitting = true;
    notifyListeners();

    try {
      final result = await _submitCartOnServer(
        userScope: userScope,
        branchIds: singleBranchList,
        initialStatus: initialStatus,
      );
      final finalOrderId =
          result['orderId']?.toString().trim().isNotEmpty == true
              ? result['orderId'].toString().trim()
              : '';
      if (finalOrderId.isEmpty) {
        throw Exception(
            'Order could not be submitted. Refresh POS and try again.');
      }

      clearCart();
      return finalOrderId;
    } catch (e, stackTrace) {
      if (isDineInSubmit && _isActiveTableConflict(e)) {
        await _syncSelectedTableOrders(branchIds, notify: false);
        if (_existingOrderId != null) {
          return _appendToExistingOrder(
            userScope: userScope,
            branchIds: branchIds,
            initialStatus: initialStatus,
          );
        }
      }
      _logError('POS: Failed to submit order', e, stackTrace: stackTrace);
      if (ConnectionUtils.isOfflineError(e) && e is! TimeoutException) {
        throw const OfflineOperationException(posOnlineRequiredMessage);
      }
      if (e is TimeoutException) {
        throw Exception(
            'Network timeout. Check KDS/Orders list before retrying to prevent duplicates.');
      }
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  static String _getRecorder(UserScopeService userScope) {
    return userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');
  }

  static void _logError(String message, dynamic error,
      {StackTrace? stackTrace}) {
    final unboxedError = _extractBoxedError(error);
    debugPrint('🔴 $message: ${_errorSummary(unboxedError)}');
    if (!identical(unboxedError, error)) {
      debugPrint('🔴 $message (wrapper): ${_errorSummary(error)}');
    }
    if (stackTrace != null) {
      debugPrint('🧵 $message stack: $stackTrace');
    }
    final boxedStack = _extractBoxedStack(error);
    if (boxedStack != null && boxedStack.isNotEmpty) {
      debugPrint('🧵 $message boxed stack: $boxedStack');
    }
    // Integration point for Crashlytics or external logging
  }

  static String _friendlyActionError(
    dynamic error, {
    required String permissionMessage,
    required String internalMessage,
    required String convertedFutureMessage,
  }) {
    final unboxedError = _extractBoxedError(error);
    final message = _errorSummary(unboxedError);
    final normalized = message.toLowerCase();
    final functionReason = _functionErrorReason(unboxedError);

    switch (functionReason) {
      case 'feature_config_unavailable':
        return 'Feature access is temporarily unavailable. Reconnect and try again.';
      case 'feature_config_missing':
        return 'Feature access is not configured yet. Open App Control and apply a tier.';
      case 'feature_disabled':
        return 'This feature is not enabled for this tier.';
      case 'split_billing_disabled':
        return 'Split billing is not enabled for this tier.';
      case 'floor_management_disabled':
        return 'Dine-in floor management is not enabled for this tier. Use Takeaway or enable Floor Management.';
      case 'pos_disabled':
        return 'POS is not enabled for this tier.';
      case 'kds_disabled':
        return 'Kitchen Display is not enabled for this tier.';
      case 'bulk_orders_disabled':
        return 'Bulk Orders are not enabled for this tier.';
      case 'qr_ordering_disabled':
        return 'QR Ordering is not enabled for this tier.';
      case 'branch_denied':
      case 'missing_branch':
        return 'Select a branch assigned to your staff profile, then try again.';
      case 'pos_permission_denied':
        return 'Your staff profile does not have permission to create POS orders. Ask an admin to enable POS access.';
      case 'register_required':
      case 'register_missing':
      case 'register_closed':
        return 'Open the POS register for this branch, then submit the order again.';
      case 'payment_total_mismatch':
        return 'Collected payment does not match the current bill total. Refresh POS and try again.';
      case 'payment_allocation_failed':
        return 'The split payment could not be allocated across the active tickets. Refresh POS and try again.';
      case 'invalid_payment_amount':
        return 'Payment amount is invalid. Review the payment and try again.';
      case 'order_already_paid':
        return 'This order is already paid. Refresh POS before taking another payment.';
      case 'stale_order':
        return 'This order changed while payment was open. Refresh POS and try again.';
      case 'menu_item_unavailable':
        return message.replaceFirst(RegExp(r'^Firebase [^:]+:\s*'), '');
      case 'stock_guard_blocked':
        return message.replaceFirst(RegExp(r'^Firebase [^:]+:\s*'), '');
      case 'stock_guard_unavailable':
        return message.replaceFirst(RegExp(r'^Firebase [^:]+:\s*'), '');
      case 'stock_reservation_failed':
        return 'Stock could not be reserved safely. Refresh POS and try again.';
      case 'empty_cart':
        return 'Add at least one item before submitting.';
      case 'item_already_removed':
        return 'That item was already removed. Refresh the table order and try again.';
      case 'order_not_editable':
        return 'This order can no longer be edited from POS. Refresh the order and use the correct review flow.';
      case 'remove_final_paid_item':
        return 'Paid orders cannot have their final item removed from POS. Use the refund or cancellation review flow.';
      case 'table_has_active_orders':
        return 'This table still has active tickets. Serve or close them before marking it clean.';
      case 'table_already_occupied':
        return 'This table already has active tickets. Open the table or choose another table.';
      case 'table_seating_hold_conflict':
        return 'This table was just selected by another staff member. Refresh the floor plan and choose another table.';
      case 'table_dirty':
        return 'This table needs cleaning before it can be used.';
      case 'table_reserved':
        return 'This table is reserved. Confirm the reservation before using it.';
      case 'table_cleanup_read_cap':
        return 'This table has too many linked tickets to reconcile safely. Refresh the floor plan or ask a manager to force clear it.';
      case 'force_clear_pin_secret_missing':
      case 'force_clear_pin_not_configured':
        return 'Force Clear PIN is not configured. Set it in Table/POS settings first.';
      case 'force_clear_pin_invalid_format':
        return 'Enter the 4-8 digit Force Clear PIN.';
      case 'force_clear_pin_incorrect':
        return 'Force Clear PIN is incorrect.';
      case 'force_clear_pin_locked':
        return 'Too many wrong PIN attempts. Wait a few minutes and try again.';
      case 'force_clear_manager_required':
        return 'Only managers and admins can force clear tables.';
    }

    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      if (normalized.contains('pos is not enabled')) {
        return 'POS is not enabled for this tier.';
      }
      if (normalized.contains('floor management')) {
        return 'Dine-in floor management is not enabled for this tier.';
      }
      if (normalized.contains('pos order permission')) {
        return 'Your staff profile does not have permission to create POS orders. Ask an admin to enable POS access.';
      }
      if (normalized.contains('assigned branches') ||
          normalized.contains('assigned branch')) {
        return 'Select a branch assigned to your staff profile, then try again.';
      }
      return permissionMessage;
    }

    if (normalized.contains('pos needs internet to submit orders safely') ||
        normalized.contains('cannot submit pos orders while offline')) {
      return posOnlineRequiredMessage;
    }

    if (normalized.contains('while offline') ||
        normalized.contains('needs internet') ||
        normalized.contains('reconnect and try again')) {
      return 'This POS action needs internet. Reconnect and try again.';
    }

    if (normalized.contains('function') &&
        (normalized.contains('not-found') ||
            normalized.contains('not found') ||
            normalized.contains('not deployed'))) {
      return 'POS order service is still updating. Refresh POS in a minute and try again.';
    }

    if (normalized.contains('open the pos register') ||
        normalized.contains('pos register') ||
        normalized.contains('register is not open')) {
      return 'Open the POS register for this branch, then submit the order again.';
    }

    if (normalized.contains('menu item') ||
        normalized.contains('not available right now') ||
        normalized.contains('no valid selling price')) {
      return message.replaceFirst(RegExp(r'^Firebase [^:]+:\s*'), '');
    }

    if (normalized.contains('firebase internal') ||
        normalized.contains('functions/internal')) {
      return internalMessage;
    }

    if (normalized.contains('table already has an active order') ||
        normalized.contains('table was just taken by another device')) {
      return 'This table already has an active order. Wait a moment for POS to load it, then submit again.';
    }

    if (normalized.contains('dart exception thrown from converted future')) {
      return convertedFutureMessage;
    }

    return message;
  }

  static String displayError(dynamic error) {
    return _friendlyActionError(
      error,
      permissionMessage:
          'This order could not be updated because your current access does not allow that change. Refresh POS and try again.',
      internalMessage:
          'The order could not be updated. Refresh POS and try again.',
      convertedFutureMessage:
          'The order could not be updated. Refresh POS and try again.',
    );
  }

  static String displayPaymentError(dynamic error) {
    return _friendlyActionError(
      error,
      permissionMessage:
          'Payment could not be finalized because your current access does not allow that change. Refresh POS and try again.',
      internalMessage:
          'Payment could not be finalized. Please retry from the active table or order.',
      convertedFutureMessage:
          'Payment could not be finalized. Please retry from the active table or order.',
    );
  }

  static String displayKdsError(dynamic error) {
    return _friendlyActionError(
      error,
      permissionMessage:
          'Kitchen action could not be completed because your current access does not allow that change. Refresh KDS and try again.',
      internalMessage:
          'Kitchen action could not be completed. Refresh KDS and try again.',
      convertedFutureMessage:
          'Kitchen action could not be completed. Refresh KDS and try again.',
    );
  }

  static String displayDishStatusError(dynamic error) {
    return _friendlyActionError(
      error,
      permissionMessage:
          'Dish status could not be updated because your current access does not allow that change. Refresh KDS and try again.',
      internalMessage:
          'Dish status could not be updated. Refresh KDS and try again.',
      convertedFutureMessage:
          'Dish status could not be updated. Refresh KDS and try again.',
    );
  }

  static String displayTableActionError(dynamic error) {
    return _friendlyActionError(
      error,
      permissionMessage:
          'Table action could not be completed because your current access does not allow that change. Refresh the floor plan and try again.',
      internalMessage:
          'Table action could not be completed. Refresh the floor plan and try again.',
      convertedFutureMessage:
          'Table action could not be completed. Refresh the floor plan and try again.',
    );
  }

  static Map<String, dynamic> _callableMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) {
      return data.map((key, value) => MapEntry(key.toString(), value));
    }
    return <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _callPosAction(
      String name, Map<String, dynamic> payload,
      {String Function(dynamic error)? formatError}) async {
    final formatter = formatError ?? displayError;
    final startedAt = DateTime.now();
    try {
      final result = await _posFunctions
          .httpsCallable(name)
          .call<Map<String, dynamic>>(payload)
          .timeout(_firestoreWriteTimeout);
      final data = _callableMap(result.data);
      debugPrint(
          '⏱️ POS callable $name completed in ${DateTime.now().difference(startedAt).inMilliseconds}ms '
          'order=${payload['orderId'] ?? ''} branch=${payload['branchId'] ?? ''}');
      return data;
    } on FirebaseFunctionsException catch (e) {
      _logError(
        'POS callable $name failed keys=${payload.keys.join(',')} '
        'order=${payload['orderId'] ?? ''} branch=${payload['branchId'] ?? ''}',
        e,
      );
      throw Exception(formatter(e));
    } catch (e) {
      _logError(
        'POS callable $name failed keys=${payload.keys.join(',')} '
        'order=${payload['orderId'] ?? ''} branch=${payload['branchId'] ?? ''}',
        e,
      );
      throw Exception(formatter(e));
    }
  }

  String _nextSubmitOperationId(String branchId) {
    return _pendingSubmitOperationId ??=
        'pos_${branchId}_${DateTime.now().microsecondsSinceEpoch}';
  }

  String _nextPaymentOperationId(String branchId, PosPayment payment) {
    final mode = payment.paymentMode.replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
    return 'pospay_${branchId}_${mode}_${DateTime.now().microsecondsSinceEpoch}';
  }

  String _nextForceClearOperationId(String branchId, String tableId) {
    final cleanBranch = branchId.replaceAll(RegExp(r'[^a-zA-Z0-9_]+'), '_');
    final cleanTable = tableId.replaceAll(RegExp(r'[^a-zA-Z0-9_]+'), '_');
    return 'force_clear_${cleanBranch}_${cleanTable}_${DateTime.now().microsecondsSinceEpoch}';
  }

  List<String> _cleanExistingOrderIds(Iterable<dynamic> values) {
    return values
        .map((value) => value?.toString().trim() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> _submitCartOnServer({
    required UserScopeService userScope,
    required List<String> branchIds,
    required String initialStatus,
    List<String> existingOrderIds = const [],
  }) async {
    if (branchIds.isEmpty) {
      throw Exception('No branch selected');
    }
    if (_cartItems.isEmpty) {
      throw Exception('Cart is empty');
    }

    final primaryBranchId = branchIds.first;
    final operationId = _nextSubmitOperationId(primaryBranchId);
    final payload = <String, dynamic>{
      'branchId': primaryBranchId,
      'branchIds': [primaryBranchId],
      'orderType': _orderType.firestoreValue,
      'items': _cartItems.map((item) => item.toOrderItemMap()).toList(),
      'customerName': _customerName,
      if (_customerPhone != null && _customerPhone!.trim().isNotEmpty)
        'customerPhone': _customerPhone!.trim(),
      if (_selectedTableId != null && _selectedTableId!.trim().isNotEmpty)
        'tableId': _selectedTableId!.trim(),
      if (_selectedTableName != null && _selectedTableName!.trim().isNotEmpty)
        'tableName': _selectedTableName!.trim(),
      if (_guestCount != null && _guestCount! > 0) 'guestCount': _guestCount,
      if (_seatingHoldId != null && _seatingHoldId!.trim().isNotEmpty)
        'seatingHoldId': _seatingHoldId!.trim(),
      if (_orderDiscount > 0) 'discountPercent': _orderDiscount,
      if (_orderNotes.trim().isNotEmpty) 'notes': _orderNotes.trim(),
      if (_registerSessionId != null && _registerSessionId!.trim().isNotEmpty)
        'registerSessionId': _registerSessionId!.trim(),
      'initialStatus': initialStatus,
      'operationId': operationId,
      if (existingOrderIds.isNotEmpty) 'existingOrderIds': existingOrderIds,
      'clientActor': userScope.userIdentifier,
    };

    try {
      final startedAt = DateTime.now();
      final response = await _posFunctions
          .httpsCallable('posSubmitOrder')
          .call<Map<String, dynamic>>(payload)
          .timeout(_firestoreWriteTimeout);
      final result = _callableMap(response.data);
      debugPrint(
          '⏱️ POS submit completed in ${DateTime.now().difference(startedAt).inMilliseconds}ms '
          'branch=$primaryBranchId operation=$operationId '
          'serverPhases=${result['debugPhaseMs'] ?? {}}');
      _pendingSubmitOperationId = null;
      final orderId = result['orderId']?.toString().trim();
      if (orderId != null && orderId.isNotEmpty) {
        _existingOrderId = orderId;
      }
      _seatingHoldId = null;
      _seatingHoldExpiresAt = null;
      return result;
    } on TimeoutException {
      // Keep operation id for a manual retry so the server can return the
      // existing order instead of creating a duplicate after a slow commit.
      rethrow;
    } on FirebaseFunctionsException catch (e) {
      _pendingSubmitOperationId = null;
      _logError(
        'POS callable posSubmitOrder failed branch=$primaryBranchId '
        'operation=$operationId keys=${payload.keys.join(',')}',
        e,
      );
      throw Exception(displayError(e));
    } catch (e) {
      _pendingSubmitOperationId = null;
      _logError(
        'POS callable posSubmitOrder failed branch=$primaryBranchId '
        'operation=$operationId keys=${payload.keys.join(',')}',
        e,
      );
      rethrow;
    }
  }

  Future<String> transitionKdsOrder({
    required String orderId,
    required String action,
    String? reason,
    bool isAutoAccepted = false,
  }) async {
    final result = await _callPosAction(
        'posKdsTransitionOrder',
        {
          'orderId': orderId,
          'action': action,
          if (isAutoAccepted) 'isAutoAccepted': true,
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        },
        formatError: displayKdsError);
    notifyListeners();
    return result['message']?.toString() ?? 'Order updated';
  }

  Future<void> updateKdsItemStatus({
    required String orderId,
    required int itemIndex,
    String? lineId,
    required bool completed,
  }) async {
    await _callPosAction(
        'posUpdateKdsItemStatus',
        {
          'orderId': orderId,
          'itemIndex': itemIndex,
          if (lineId != null && lineId.trim().isNotEmpty)
            'lineId': lineId.trim(),
          'completed': completed,
        },
        formatError: displayDishStatusError);
    notifyListeners();
  }

  Future<TableForceClearResult> _forceClearTableOnServer({
    required String branchId,
    required String tableId,
    String? tableName,
    required String reason,
    required String managerPin,
    required String operationId,
    required String recordedBy,
  }) async {
    final result = await _callPosAction(
        'posForceClearTable',
        {
          'branchId': branchId,
          'tableId': tableId,
          if (tableName != null && tableName.trim().isNotEmpty)
            'tableName': tableName.trim(),
          'reason': reason,
          'managerPin': managerPin.trim(),
          'operationId': operationId,
        },
        formatError: displayTableActionError);
    return TableForceClearResult(
      ordersClosed: (result['ordersClosed'] as num?)?.toInt() ?? 0,
      paidOrdersCompleted:
          (result['paidOrdersCompleted'] as num?)?.toInt() ?? 0,
      unpaidOrdersCancelled:
          (result['unpaidOrdersCancelled'] as num?)?.toInt() ?? 0,
      qrSessionsClosed: (result['qrSessionsClosed'] as num?)?.toInt() ?? 0,
      serviceRequestsResolved:
          (result['serviceRequestsResolved'] as num?)?.toInt() ?? 0,
    );
  }

  static bool _messageContains(
    dynamic error,
    Iterable<String> fragments,
  ) {
    final message = _errorSummary(_extractBoxedError(error)).toLowerCase();
    for (final fragment in fragments) {
      if (message.contains(fragment.toLowerCase())) {
        return true;
      }
    }
    return false;
  }

  static bool _isRecoverableAppendTargetError(dynamic error) {
    return _messageContains(error, const <String>[
      'already prepaid',
      'target order does not exist',
      'may have been completed',
    ]);
  }

  static bool _isActiveTableConflict(dynamic error) {
    return _messageContains(error, const <String>[
      'table already has an active order',
      'table was just taken by another device',
    ]);
  }

  static dynamic _extractBoxedError(dynamic error) {
    dynamic current = error;
    for (int i = 0; i < 3; i++) {
      try {
        final nested = (current as dynamic).error;
        if (nested == null || identical(nested, current)) break;
        current = nested;
      } catch (_) {
        break;
      }
    }
    return current;
  }

  static String? _extractBoxedStack(dynamic error) {
    try {
      final boxedStack = (error as dynamic).stack;
      if (boxedStack == null) return null;
      return boxedStack.toString();
    } catch (_) {
      return null;
    }
  }

  static String _functionErrorReason(dynamic error) {
    if (error is! FirebaseFunctionsException) return '';
    final details = error.details;
    if (details is Map && details['reason'] != null) {
      return details['reason'].toString().trim().toLowerCase();
    }
    return '';
  }

  static String _errorSummary(dynamic error) {
    if (error == null) return 'Unknown error';
    if (error is FirebaseException) {
      final code = error.code.trim();
      final message = (error.message ?? '').trim();
      if (code.isNotEmpty && message.isNotEmpty) {
        return 'Firebase $code: $message';
      }
      if (message.isNotEmpty) return message;
    }

    final raw = error.toString().trim();
    const prefix = 'Exception: ';
    if (raw.startsWith(prefix)) {
      return raw.substring(prefix.length).trim();
    }
    return raw;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchActiveDineInOrdersForTable({
    required String tableId,
    required List<String> branchIds,
  }) async {
    if (branchIds.isEmpty) return const [];
    final snapshot = await FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchIds.first)
        .where('tableId', isEqualTo: tableId)
        .where('Order_type', isEqualTo: PosOrderType.dineIn.firestoreValue)
        .limit(100)
        .get();
    final docs = snapshot.docs
        .where((doc) => isActiveTableOccupyingOrderData(
              doc.data(),
              tableId: tableId,
            ))
        .toList(growable: false);
    docs.sort(_compareOrderDocsByTimestamp);
    return docs;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      fetchActiveDineInOrdersForTable({
    required String tableId,
    required List<String> branchIds,
  }) {
    return _fetchActiveDineInOrdersForTable(
      tableId: tableId,
      branchIds: branchIds,
    );
  }

  static int _compareOrderDocsByTimestamp(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    final byTime = _orderTimestampMs(a.data()).compareTo(
      _orderTimestampMs(b.data()),
    );
    if (byTime != 0) return byTime;
    return a.id.compareTo(b.id);
  }

  static int _orderTimestampMs(Map<String, dynamic> data) {
    final raw = data['timestamp'] ?? data['createdAt'] ?? data['createdAtMs'];
    if (raw is Timestamp) return raw.millisecondsSinceEpoch;
    if (raw is DateTime) return raw.millisecondsSinceEpoch;
    if (raw is num) return raw.toInt();
    return 0;
  }

  Future<bool> _syncSelectedTableOrders(
    List<String> branchIds, {
    bool notify = true,
  }) async {
    final tableId = _selectedTableId;
    if (_orderType != PosOrderType.dineIn ||
        tableId == null ||
        branchIds.isEmpty) {
      return false;
    }

    final docs = await _fetchActiveDineInOrdersForTable(
      tableId: tableId,
      branchIds: branchIds,
    );
    final nextOrders = List<DocumentSnapshot>.from(docs);
    QueryDocumentSnapshot<Map<String, dynamic>>? unpaidDoc;
    for (final doc in docs) {
      if (!PosOrderLifecycle.isPaymentCaptured(doc.data())) {
        unpaidDoc = doc;
        break;
      }
    }
    final nextExistingOrderId = unpaidDoc?.id;
    final previousIds =
        _ongoingOrders.map((doc) => doc.id).toList(growable: false);
    final nextIds = docs.map((doc) => doc.id).toList(growable: false);
    final previousOccupiedAt = _tableOccupiedAt;

    if (docs.isEmpty) {
      _tableOccupiedAt = null;
    }

    final changed = _existingOrderId != nextExistingOrderId ||
        previousIds.join('|') != nextIds.join('|') ||
        previousOccupiedAt != _tableOccupiedAt;

    _ongoingOrders = nextOrders;
    _existingOrderId = nextExistingOrderId;
    _activeBranchId = branchIds.first;

    if (notify && changed) {
      notifyListeners();
    }

    return docs.isNotEmpty;
  }

  Future<void> _refreshSelectedTableAfterTerminal({
    required String tableId,
    required List<String> branchIds,
  }) async {
    if (_selectedTableId != tableId) return;
    if (branchIds.isEmpty) {
      _clearSelectedTableOccupancyIfCurrent(tableId);
      return;
    }

    try {
      final hasActiveOrders =
          await _syncSelectedTableOrders(branchIds, notify: false);
      if (!hasActiveOrders) {
        _clearSelectedTableOccupancyIfCurrent(tableId);
      }
    } catch (e) {
      debugPrint('⚠️ POS: Could not refresh table timer after close: $e');
      _clearSelectedTableOccupancyIfCurrent(tableId);
    }
  }

  void _clearSelectedTableOccupancyIfCurrent(String tableId) {
    if (_selectedTableId != tableId) return;
    _ongoingOrders = [];
    _existingOrderId = null;
    _tableOccupiedAt = null;
  }

  static bool _isActiveOccupyingOrder(
    DocumentSnapshot<Map<String, dynamic>> orderSnap,
    String? tableId,
  ) {
    if (!orderSnap.exists) return false;
    final data = orderSnap.data();
    if (data == null) return false;
    if (tableId != null && data['tableId']?.toString() != tableId) {
      return false;
    }
    if (data['Order_type']?.toString() != PosOrderType.dineIn.firestoreValue) {
      return false;
    }
    return isActiveTableOccupyingOrderData(data, tableId: tableId);
  }

  Future<Map<String, dynamic>> _preparePaymentOrderOnServer({
    required UserScopeService userScope,
    required List<String> branchIds,
    required List<DocumentSnapshot> existingOrders,
  }) async {
    final existingOrderIds = _cleanExistingOrderIds(
      existingOrders.map((doc) => doc.id),
    );
    final unpaidExistingOrderIds = <String>{};
    final keepOpenOrderIds = <String>{};

    for (final doc in existingOrders) {
      final raw = doc.data();
      final data =
          raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
      if (data.isEmpty) continue;
      if (!PosOrderLifecycle.isPaymentCaptured(data)) {
        unpaidExistingOrderIds.add(doc.id);
      }
      // keepOpenOrderIds tells the Cloud Function to collect payment on these
      // orders WITHOUT advancing them to a terminal status (e.g. a pending
      // order where kitchen hasn't served it yet). Orders that are ready to
      // finalize (i.e. shouldFinalizeOnPayment == true, e.g. served dine-in)
      // must NOT be in keepOpen, otherwise the CF only writes isPaid=true but
      // leaves status as 'served' forever.
      final shouldFinalize = PosOrderLifecycle.shouldFinalizeOnPayment(data);
      final isOccupant = PosOrderLifecycle.isActiveDineInTableOccupant(
        data,
        tableId: data['tableId']?.toString(),
        tableName:
            data['tableName']?.toString() ?? data['tableNumber']?.toString(),
      );
      if (isOccupant && !shouldFinalize) {
        keepOpenOrderIds.add(doc.id);
      }
    }

    if (_cartItems.isEmpty) {
      return {
        'orderId': unpaidExistingOrderIds.isNotEmpty
            ? unpaidExistingOrderIds.first
            : (existingOrderIds.isNotEmpty ? existingOrderIds.first : null),
        'orderIds': unpaidExistingOrderIds.toList(growable: false),
        'keepOpenOrderIds': keepOpenOrderIds.toList(growable: false),
        'tableIds': const <String>[],
      };
    }

    final result = await _submitCartOnServer(
      userScope: userScope,
      branchIds: branchIds,
      initialStatus: AppConstants.statusPending,
      existingOrderIds: existingOrderIds,
    );
    final submittedOrderId = result['orderId']?.toString().trim();
    if (submittedOrderId != null && submittedOrderId.isNotEmpty) {
      unpaidExistingOrderIds.add(submittedOrderId);
    }
    final serverKeepOpen = result['keepOpenOrderIds'];
    if (serverKeepOpen is Iterable) {
      for (final value in serverKeepOpen) {
        final id = value?.toString().trim() ?? '';
        if (id.isNotEmpty) keepOpenOrderIds.add(id);
      }
    }

    return {
      'orderId': submittedOrderId ??
          (unpaidExistingOrderIds.isNotEmpty
              ? unpaidExistingOrderIds.first
              : null),
      'orderIds': unpaidExistingOrderIds.toList(growable: false),
      'keepOpenOrderIds': keepOpenOrderIds.toList(growable: false),
      'tableIds': const <String>[],
    };
  }

  /// Submits the order and immediately marks it as paid.
  Future<String> submitOrderWithPayment({
    required UserScopeService userScope,
    required List<String> branchIds,
    required PosPayment payment,
    List<DocumentSnapshot> existingOrders = const [],
  }) async {
    // Debounce: prevent double-tap submission
    if (_isSubmitting) {
      throw Exception('Payment is already being processed');
    }
    await ConnectionUtils.requireOnline(action: 'process POS payments');

    // Logic change: Allow empty cart if we have ongoing orders to pay
    if (_cartItems.isEmpty && existingOrders.isEmpty) {
      throw Exception('Cart is empty and no ongoing orders found');
    }

    // If we HAVE items in cart, they MUST be valid
    if (_cartItems.isNotEmpty) {
      final validationError = validateCart();
      if (validationError != null) {
        throw Exception(validationError);
      }
    }

    if (branchIds.isEmpty) {
      throw Exception('No branch selected');
    }
    // POS orders should only be associated with a single branch.
    final primaryBranchId = branchIds.first;
    final singleBranchList = [primaryBranchId];

    _isSubmitting = true;
    notifyListeners();

    Map<String, dynamic>? committedPaymentPrep;
    bool paymentFinalized = false;
    try {
      final paymentPrep = await _preparePaymentOrderOnServer(
        userScope: userScope,
        branchIds: singleBranchList,
        existingOrders: existingOrders,
      );
      committedPaymentPrep = paymentPrep;

      final orderIdToReturn = paymentPrep['orderId']?.toString();
      final orderIdsToFinalize = List<String>.from(
        ((paymentPrep['orderIds'] as List?) ?? const <dynamic>[])
            .map((value) => value.toString())
            .where((value) => value.trim().isNotEmpty),
      );
      final keepOpenOrderIds = List<String>.from(
        ((paymentPrep['keepOpenOrderIds'] as List?) ?? const <dynamic>[])
            .map((value) => value.toString())
            .where((value) => value.trim().isNotEmpty),
      );
      if (orderIdsToFinalize.isEmpty) {
        throw Exception('Nothing left to pay for this bill');
      }

      await PaymentService.finalizePosPayment(
        orderIds: orderIdsToFinalize,
        keepOpenOrderIds: keepOpenOrderIds,
        payment: payment,
        paymentMode: payment.paymentMode,
        operationId: _nextPaymentOperationId(primaryBranchId, payment),
      );
      paymentFinalized = true;

      clearCart();
      return orderIdToReturn ?? 'paid';
    } catch (e, stackTrace) {
      _logError('POS: Payment submission failed', e, stackTrace: stackTrace);
      if (committedPaymentPrep != null && !paymentFinalized) {
        await _recoverCommittedPaymentPrepFailure(
          committedPaymentPrep,
          singleBranchList,
        );
        final message = displayError(e);
        throw Exception(
          'Order was saved, but payment was not finalized. '
          'Retry payment from the active table or order. $message',
        );
      }
      if (paymentFinalized) {
        _logError(
            'POS: Post-payment cleanup failed after successful payment', e);
        clearCart();
        return committedPaymentPrep?['orderId']?.toString() ?? 'paid';
      }
      if (e is TimeoutException) {
        throw Exception(
            'Network timeout during payment. Verify status in Orders list before retrying.');
      }
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<void> _recoverCommittedPaymentPrepFailure(
    Map<String, dynamic> paymentPrep,
    List<String> branchIds,
  ) async {
    try {
      _cartItems.clear();
      _orderDiscount = 0;
      _orderNotes = '';

      if (_orderType == PosOrderType.dineIn &&
          _selectedTableId != null &&
          branchIds.isNotEmpty) {
        await _syncSelectedTableOrders(branchIds, notify: false);
        return;
      }

      final orderId = paymentPrep['orderId']?.toString().trim();
      if (orderId != null && orderId.isNotEmpty) {
        _existingOrderId = orderId;
      }
    } catch (recoveryError) {
      _logError('POS: Failed to recover unpaid order after payment error',
          recoveryError);
    }
  }

  Map<String, dynamic> _buildOrderData(
    List<String> branchIds,
    UserScopeService userScope,
    String status, {
    bool offlineCreated = false,
    String? offlineLocalOrderNumber,
  }) {
    final DateTime now = TimeUtils.nowQatar();
    final DateTime autoAcceptDeadline = now.add(_kitchenResponseTimeout);
    final bool isPendingKitchenDecision = status == AppConstants.statusPending;
    final createdTimestamp =
        offlineCreated ? Timestamp.fromDate(now) : FieldValue.serverTimestamp();
    return {
      'branchIds': branchIds,
      'source': 'pos',
      'orderOperationId':
          'pos_${branchIds.isNotEmpty ? branchIds.first : 'unknown'}_${now.millisecondsSinceEpoch}',
      // ── SYNC FIX: Write BOTH field names so all screens can find this order ──
      'Order_type': _orderType.firestoreValue, // Queried by OrderService
      'orderType': _orderType.firestoreValue, // Used by KDS fallback
      'status': status,
      'items': _cartItems.map((item) => item.toOrderItemMap()).toList(),
      'customerName': _customerName,
      if (_customerPhone != null) 'customerPhone': _customerPhone,
      if (_selectedTableId != null) 'tableId': _selectedTableId,
      if (_selectedTableName != null) 'tableName': _selectedTableName,
      // ── SYNC FIX: Add tableNumber (read by OrdersScreenLarge) ──
      if (_selectedTableName != null) 'tableNumber': _selectedTableName,
      if (_guestCount != null && _guestCount! > 0) 'guestCount': _guestCount,
      if (_guestCount != null && _guestCount! > 0)
        'numberOfGuests': _guestCount,
      'subtotal': subtotal,
      'discount': discountAmount,
      'discountPercent': _orderDiscount,
      'totalAmount': total,
      'itemCount': itemCount,
      if (_orderNotes.isNotEmpty) 'notes': _orderNotes,
      if (_orderNotes.isNotEmpty) 'specialInstructions': _orderNotes,
      'timestamp': createdTimestamp,
      'createdAt': createdTimestamp,
      'createdBy': userScope.userIdentifier,
      'kotPrinted': true,
      'posOrder': true,
      // The shared order number is assigned by the backend so every source
      // (POS, dine-in, takeaway, delivery) uses the same sequence.
      // ── New Dual Status fields ──
      'orderStatus': getOrderStatus({'status': status}),
      'paymentStatus': getPaymentStatus(
          {'status': status, 'isPaid': status == AppConstants.statusPaid}),
      'timestamps.$status': createdTimestamp,
      if (isPendingKitchenDecision) 'pendingAt': createdTimestamp,
      // ── New fields for improved POS order logic ──
      'autoAcceptDeadline': Timestamp.fromDate(autoAcceptDeadline),
      'isAutoAccepted': false,
      'kitchenDecisionStatus': isPendingKitchenDecision
          ? PosOrderLifecycle.kitchenDecisionPending
          : PosOrderLifecycle.kitchenDecisionAccepted,
      // POS orders should NEVER show popup alerts for admin accept/reject
      'showPopupAlert': false,
      // C2 FIX: Explicitly track inventory deduction state for non-payment orders
      'inventoryDeducted': false,
      'inventoryRestored': false,
      // Register session attribution for analytics
      if (_registerSessionId != null) 'registerSessionId': _registerSessionId,
      if (offlineCreated) ...{
        'offlineCreated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineCreatedAt': Timestamp.fromDate(now),
        'offlineDeviceOrderNumber': offlineLocalOrderNumber,
        'dailyOrderNumber': offlineLocalOrderNumber,
        'requiresOrderNumberReconciliation': true,
      },
    };
  }

  Future<String> _submitOrderOffline({
    required UserScopeService userScope,
    required List<String> branchIds,
    required String initialStatus,
  }) async {
    throw const OfflineOperationException(posOnlineRequiredMessage);
  }

  /// Complete payment for an existing order.
  /// Only frees the table if no other active orders remain on it.
  /// INDUSTRY GRADE: Transactional logic with atomic inventory deduction.
  Future<void> completePayment({
    required String orderId,
    required PosPayment payment,
    required UserScopeService userScope,
    String? tableId,
    List<String>? branchIds,
  }) async {
    await ConnectionUtils.requireOnline(action: 'complete POS payments');
    final effectiveBranchIds = branchIds ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);
    String? resolvedTableId = tableId;
    List<String> resolvedBranchIds = effectiveBranchIds;

    try {
      final orderSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get()
          .timeout(_firestoreWriteTimeout);
      if (!orderSnap.exists) throw Exception("Order not found");
      final orderData = orderSnap.data() ?? <String, dynamic>{};
      if (PosOrderLifecycle.isCancelled(orderData) ||
          PosOrderLifecycle.isCompleted(orderData)) {
        throw Exception("Order is already closed");
      }
      if (PosOrderLifecycle.isPaymentCaptured(orderData)) {
        throw Exception("Order is already paid");
      }
      final orderBranchIds = orderData['branchIds'] is List
          ? List<String>.from(orderData['branchIds'] as List)
          : <String>[];
      if (resolvedBranchIds.isEmpty) {
        resolvedBranchIds = orderBranchIds;
      }
      resolvedTableId ??= orderData['tableId']?.toString();

      await PaymentService.finalizePosPayment(
        orderIds: [orderId],
        payment: payment,
        paymentMode: payment.paymentMode,
        operationId: _nextPaymentOperationId(
          resolvedBranchIds.isNotEmpty ? resolvedBranchIds.first : 'unknown',
          payment,
        ),
      );

      if (resolvedTableId != null && resolvedBranchIds.isNotEmpty) {
        await _refreshSelectedTableAfterTerminal(
          tableId: resolvedTableId,
          branchIds: resolvedBranchIds,
        );
      }
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to complete payment', e);
      rethrow;
    }
  }

  // ── Order Management (Instance Methods for Provider Compatibility) ──

  Future<void> recallOrder(String orderId, String reason) async {
    await ConnectionUtils.requireOnline(action: 'recall POS orders');
    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: AppConstants.statusPreparing,
        reason: reason,
      );
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to recall order', e);
      rethrow;
    }
  }

  Future<void> acceptKitchenPendingOrder({
    required String orderId,
    required UserScopeService userScope,
    bool isAutoAccepted = false,
    String? acceptedBy,
  }) async {
    await ConnectionUtils.requireOnline(action: 'accept kitchen orders');
    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: AppConstants.statusPreparing,
        isAutoAccepted: isAutoAccepted,
      );
      notifyListeners();
    } catch (e, stackTrace) {
      _logError('POS: Failed to accept pending kitchen order', e,
          stackTrace: stackTrace);
      rethrow;
    }
  }

  Future<void> rejectKitchenPendingOrder({
    required String orderId,
    required String reason,
    required UserScopeService userScope,
    String? tableId,
    List<String>? branchIds,
  }) async {
    final sanitizedReason = reason.trim();
    if (sanitizedReason.isEmpty) {
      throw Exception('Cancellation reason is required.');
    }
    await ConnectionUtils.requireOnline(action: 'reject kitchen orders');

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_reject_pending__',
        reason: sanitizedReason,
      );
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to reject pending kitchen order', e);
      rethrow;
    }
  }

  Future<OrderCancellationResult> requestOrCancelOrder({
    required String orderId,
    required UserScopeService userScope,
    required String reason,
    String? tableId,
    List<String>? branchIds,
    String source = 'pos',
    bool cancelledFromKitchen = false,
    String? kitchenDecisionStatus,
  }) async {
    if (canApproveCancellation(userScope)) {
      await cancelOrder(
        orderId: orderId,
        userScope: userScope,
        tableId: tableId,
        branchIds: branchIds,
        reason: reason,
        approvedCancellationRequest: hasPendingCancellationRequest(
          await _fetchOrderData(orderId),
        ),
        source: source,
        cancelledFromKitchen: cancelledFromKitchen,
        kitchenDecisionStatus: kitchenDecisionStatus,
      );
      return const OrderCancellationResult(
        outcome: OrderCancellationOutcome.cancelled,
        message: 'Order cancelled successfully.',
      );
    }

    await requestOrderCancellation(
      orderId: orderId,
      userScope: userScope,
      reason: reason,
      source: source,
      cancelledFromKitchen: cancelledFromKitchen,
      kitchenDecisionStatus: kitchenDecisionStatus,
    );
    return const OrderCancellationResult(
      outcome: OrderCancellationOutcome.requested,
      message: 'Cancellation request sent for manager approval.',
    );
  }

  Future<void> requestOrderCancellation({
    required String orderId,
    required UserScopeService userScope,
    required String reason,
    String source = 'pos',
    bool cancelledFromKitchen = false,
    String? kitchenDecisionStatus,
  }) async {
    await ConnectionUtils.requireOnline(action: 'request order cancellation');
    final sanitizedReason = _sanitizeCancellationReason(reason);

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_cancel_order__',
        reason: sanitizedReason,
      );
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to request order cancellation', e);
      rethrow;
    }
  }

  Future<void> approveCancellationRequest({
    required String orderId,
    required UserScopeService userScope,
    String? tableId,
    List<String>? branchIds,
    String? approvalNote,
  }) async {
    if (!canApproveCancellation(userScope)) {
      throw Exception('Only managers and admins can approve cancellations.');
    }
    final data = await _fetchOrderData(orderId);
    if (!hasPendingCancellationRequest(data)) {
      throw Exception('No pending cancellation request found for this order.');
    }
    final reason = approvalNote?.trim().isNotEmpty == true
        ? approvalNote!.trim()
        : cancellationRequestReason(data);

    await ConnectionUtils.requireOnline(
        action: 'approve cancellation requests');
    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_approve_cancellation__',
        reason: reason,
      );
      final resolvedTableId = tableId ?? data['tableId']?.toString();
      final resolvedBranchIds = branchIds ?? _branchIdsFromData(data);
      if (resolvedTableId != null && resolvedBranchIds.isNotEmpty) {
        await _refreshSelectedTableAfterTerminal(
          tableId: resolvedTableId,
          branchIds: resolvedBranchIds,
        );
      }
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to approve cancellation request', e);
      rethrow;
    }
  }

  Future<void> rejectCancellationRequest({
    required String orderId,
    required UserScopeService userScope,
    required String reason,
  }) async {
    if (!canApproveCancellation(userScope)) {
      throw Exception('Only managers and admins can reject cancellations.');
    }
    await ConnectionUtils.requireOnline(action: 'reject cancellation requests');
    final sanitizedReason = _sanitizeCancellationReason(reason);

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_reject_cancellation__',
        reason: sanitizedReason,
      );
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to reject cancellation request', e);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _fetchOrderData(String orderId) async {
    final snap = await FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .doc(orderId)
        .get()
        .timeout(_firestoreWriteTimeout);
    if (!snap.exists) throw Exception('Order not found');
    return snap.data() ?? <String, dynamic>{};
  }

  Future<void> cancelOrder({
    required String orderId,
    required UserScopeService userScope,
    String? tableId,
    List<String>? branchIds,
    String? reason,
    bool approvedCancellationRequest = false,
    String source = 'pos',
    bool cancelledFromKitchen = false,
    String? kitchenDecisionStatus,
  }) async {
    await ConnectionUtils.requireOnline(action: 'cancel POS orders');
    final sanitizedReason = _sanitizeCancellationReason(reason);

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: approvedCancellationRequest
            ? '__kds_approve_cancellation__'
            : '__kds_cancel_order__',
        reason: sanitizedReason,
      );
      final resolvedBranchIds = branchIds ??
          (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);
      if (tableId != null && resolvedBranchIds.isNotEmpty) {
        await _refreshSelectedTableAfterTerminal(
          tableId: tableId,
          branchIds: resolvedBranchIds,
        );
      }
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to cancel order', e);
      rethrow;
    }
  }

  Future<void> removeItemFromOrder({
    required String orderId,
    required int itemIndex,
    required UserScopeService userScope,
    List<String>? branchIds,
  }) async {
    final operationId = 'remove_item_${orderId.trim()}_$itemIndex';
    if (_activeOperationIds.contains(operationId)) {
      throw Exception('This item is already being removed. Please wait.');
    }
    _activeOperationIds.add(operationId);
    notifyListeners();

    try {
      await ConnectionUtils.requireOnline(action: 'edit live POS orders');
      final result = await _callPosAction(
        'posRemoveOrderItem',
        {
          'orderId': orderId,
          'itemIndex': itemIndex,
          'operationId': operationId,
        },
        formatError: displayError,
      );
      final currentTableOrderId = result['currentTableOrderId']?.toString();
      final activeIds = result['activeOrderIds'];
      if (_selectedTableId != null &&
          _selectedTableId!.isNotEmpty &&
          (branchIds?.isNotEmpty == true || userScope.branchIds.isNotEmpty)) {
        await _refreshSelectedTableAfterTerminal(
          tableId: _selectedTableId!,
          branchIds:
              branchIds?.isNotEmpty == true ? branchIds! : userScope.branchIds,
        );
        if (currentTableOrderId != null && currentTableOrderId.isNotEmpty) {
          _existingOrderId = currentTableOrderId;
        } else if (activeIds is Iterable && activeIds.isNotEmpty) {
          _existingOrderId = activeIds.first.toString();
        }
      }
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to remove item from order', e);
      rethrow;
    } finally {
      _activeOperationIds.remove(operationId);
      notifyListeners();
    }
  }

  Future<void> updateOrderStatus(
    String orderId,
    String newStatus, {
    Map<String, dynamic>? currentData,
  }) async {
    if (orderId.trim().isEmpty) {
      throw Exception('Order ID is required');
    }
    if (newStatus.trim().isEmpty) {
      throw Exception('Order status is required');
    }
    await ConnectionUtils.requireOnline(action: 'update order status');
    try {
      await transitionKdsOrder(orderId: orderId, action: newStatus);
    } catch (e) {
      _logError('POS: Failed to update order status', e);
      rethrow;
    }
  }

  Future<void> updatePaymentStatus(String orderId, String newStatus,
      {PosPayment? payment}) async {
    await ConnectionUtils.requireOnline(action: 'update payment status');
    try {
      if (newStatus == PosOrderLifecycle.paymentPaid || newStatus == 'paid') {
        if (payment == null) {
          throw Exception(
              'Payment details are required to mark an order paid.');
        }
        await PaymentService.finalizePosPayment(
          orderIds: [orderId],
          payment: payment,
          paymentMode: payment.paymentMode,
          operationId: _nextPaymentOperationId('status', payment),
        );
        notifyListeners();
        return;
      }
      throw Exception(
        'Payment status changes must use the payment, refund, or cancellation review flow.',
      );
    } catch (e) {
      _logError('POS: Failed to update payment status', e);
      rethrow;
    }
  }

  Future<bool> completeOrderWithDualCheck({
    String? orderId,
    String? tableId,
    List<String>? branchIds,
  }) async {
    await ConnectionUtils.requireOnline(action: 'complete POS orders');
    try {
      if (orderId != null) {
        await transitionKdsOrder(
          orderId: orderId,
          action: AppConstants.statusPaid,
        );
      } else if (tableId != null && branchIds != null && branchIds.isNotEmpty) {
        final snapshot = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: branchIds.first)
            .where('tableId', isEqualTo: tableId)
            .where('Order_type', isEqualTo: 'dine_in')
            .limit(100)
            .get();
        final activeDocs = snapshot.docs
            .where((doc) => isActiveTableOccupyingOrderData(
                  doc.data(),
                  tableId: tableId,
                ))
            .toList(growable: false);
        if (activeDocs.isEmpty) {
          await cleanupTableIfEmpty(branchIds: branchIds, tableId: tableId);
          await _refreshSelectedTableAfterTerminal(
            tableId: tableId,
            branchIds: branchIds,
          );
          notifyListeners();
          return true;
        }
        // Verify ALL orders are served+paid before completing any.
        for (final doc in activeDocs) {
          if (getOrderStatus(doc.data()) != 'served' ||
              getPaymentStatus(doc.data()) != 'paid') {
            return false;
          }
        }
        for (final doc in activeDocs) {
          await transitionKdsOrder(
            orderId: doc.id,
            action: AppConstants.statusPaid,
          );
        }
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('POS: Failed to complete order: $e');
      return false;
    }
  }

  /// Helper to check if a table has any remaining active orders and free it if not.
  /// Moved OUTSIDE of transactions to avoid timeouts and blocking.
  static Future<void> cleanupTableIfEmpty({
    required List<String> branchIds,
    required String tableId,
  }) async {
    try {
      if (branchIds.isEmpty) return;
      final primaryBranchId = branchIds.first;
      await _posFunctions.httpsCallable('posReconcileTableState').call({
        'branchId': primaryBranchId,
        'tableId': tableId,
        'reason': 'client_table_cleanup_request',
      }).timeout(_firestoreWriteTimeout);
    } catch (e) {
      debugPrint('⚠️ POS: Table cleanup failed: $e');
    }
  }

  /// Atomically transfers all active orders, QR sessions, and service
  /// requests from [sourceTableId] to [targetTableId] via Cloud Function.
  static Future<Map<String, dynamic>> transferTable({
    required String branchId,
    required String sourceTableId,
    required String sourceTableName,
    required String targetTableId,
    required String targetTableName,
  }) async {
    await ConnectionUtils.requireOnline(action: 'transfer POS tables');
    final operationId =
        'transfer_${branchId}_${sourceTableId}_${targetTableId}_${DateTime.now().microsecondsSinceEpoch}';
    try {
      final result = await _posFunctions
          .httpsCallable('posTransferTable')
          .call<Map<String, dynamic>>({
        'branchId': branchId,
        'sourceTableId': sourceTableId,
        'sourceTableName': sourceTableName,
        'targetTableId': targetTableId,
        'targetTableName': targetTableName,
        'operationId': operationId,
      }).timeout(_firestoreWriteTimeout);
      return _callableMap(result.data);
    } on FirebaseFunctionsException catch (e) {
      throw Exception(displayTableActionError(e));
    } catch (e) {
      throw Exception(displayTableActionError(e));
    }
  }

  Future<Map<String, dynamic>> seatTableOnServer({
    required String branchId,
    required String tableId,
    required String tableName,
    required int guestCount,
    bool allowReservedOverride = true,
  }) async {
    await ConnectionUtils.requireOnline(action: 'select POS tables');
    final cleanBranchId = branchId.trim();
    final cleanTableId = tableId.trim();
    final cleanTableName = tableName.trim();
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) {
      throw Exception('Select a branch and table before seating guests.');
    }
    final operationId =
        'seat_${cleanBranchId}_${cleanTableId}_${DateTime.now().microsecondsSinceEpoch}';
    final normalizedGuestCount = guestCount.clamp(1, 999).toInt();
    final result = await _callPosAction(
      'posSeatTable',
      {
        'branchId': cleanBranchId,
        'tableId': cleanTableId,
        'tableName': cleanTableName,
        'guestCount': normalizedGuestCount,
        'operationId': operationId,
        'allowReservedOverride': allowReservedOverride,
      },
      formatError: displayTableActionError,
    );
    final holdId = result['seatingHoldId']?.toString().trim();
    final expiresRaw = result['seatingHoldExpiresAt'];
    final expiresMs =
        expiresRaw is num ? expiresRaw.toInt() : int.tryParse('$expiresRaw');
    _selectedTableId = cleanTableId;
    _selectedTableName = cleanTableName.isNotEmpty
        ? cleanTableName
        : (result['tableName']?.toString() ?? cleanTableId);
    _guestCount = normalizedGuestCount;
    _seatingHoldId = holdId != null && holdId.isNotEmpty ? holdId : null;
    _seatingHoldExpiresAt = expiresMs != null && expiresMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(expiresMs)
        : null;
    notifyListeners();
    return result;
  }

  static Future<List<DocumentSnapshot<Map<String, dynamic>>>>
      _fetchForceClearOrderCandidates({
    required String branchId,
    required String tableId,
    String? tableName,
    String? currentOrderId,
  }) async {
    final found = <String, DocumentSnapshot<Map<String, dynamic>>>{};
    final orders = FirebaseFirestore.instance.collection(
      AppConstants.collectionOrders,
    );
    var needsBranchFallback = false;

    Future<void> collectByField(String field, String? value) async {
      final clean = value?.trim();
      if (clean == null || clean.isEmpty) return;
      try {
        final snapshot = await orders
            .where('branchIds', arrayContains: branchId)
            .where(field, isEqualTo: clean)
            .get()
            .timeout(_firestoreWriteTimeout);
        for (final doc in snapshot.docs) {
          found[doc.id] = doc;
        }
      } catch (e) {
        needsBranchFallback = true;
        debugPrint(
          '⚠️ POS: Force-clear lookup by $field failed; will use branch fallback: $e',
        );
      }
    }

    await collectByField('tableId', tableId);
    await collectByField('tableId', tableName);
    await collectByField('tableName', tableName);
    await collectByField('tableName', tableId);
    await collectByField('tableNumber', tableName);
    await collectByField('tableNumber', tableId);

    final cleanOrderId = currentOrderId?.trim();
    if (cleanOrderId != null && cleanOrderId.isNotEmpty) {
      final snap = await orders.doc(cleanOrderId).get().timeout(
            _firestoreWriteTimeout,
          );
      if (snap.exists) {
        final data = snap.data();
        if (data != null) {
          final branchIds = _branchIdsFromData(data)
              .map((id) => id.trim().toLowerCase())
              .toSet();
          if (branchIds.contains(branchId.trim().toLowerCase())) {
            found[snap.id] = snap;
          }
        }
      }
    }

    if (needsBranchFallback && found.isEmpty) {
      final snapshot = await orders
          .where('branchIds', arrayContains: branchId)
          .get()
          .timeout(_firestoreWriteTimeout);
      for (final doc in snapshot.docs) {
        final data = doc.data();
        if (_matchesTableReference(
          data,
          tableId: tableId,
          tableName: tableName,
        )) {
          found[doc.id] = doc;
        }
      }
    }

    return found.values.toList(growable: false);
  }

  Future<TableForceClearResult> forceClearTable({
    required String branchId,
    required String tableId,
    required UserScopeService userScope,
    required String managerPin,
    String? tableName,
    String reason = 'Table forcefully cleared',
  }) async {
    await ConnectionUtils.requireOnline(action: 'force clear POS tables');
    final cleanBranchId = branchId.trim();
    final cleanTableId = tableId.trim();
    final cleanTableName = tableName?.trim();
    final cleanPin = managerPin.trim();
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) {
      throw Exception('Branch and table are required.');
    }
    if (cleanPin.isEmpty) {
      throw Exception('Enter the 4-8 digit Force Clear PIN.');
    }

    final result = await _forceClearTableOnServer(
      branchId: cleanBranchId,
      tableId: cleanTableId,
      tableName: cleanTableName,
      reason: reason,
      managerPin: cleanPin,
      operationId: _nextForceClearOperationId(cleanBranchId, cleanTableId),
      recordedBy: _getRecorder(userScope),
    );

    if (_selectedTableId == cleanTableId) {
      _clearSelectedTableOccupancyIfCurrent(cleanTableId);
      notifyListeners();
    }
    return result;
  }

  Future<void> setForceClearPin({
    required String branchId,
    required String pin,
    required UserScopeService userScope,
  }) async {
    await ConnectionUtils.requireOnline(action: 'set Force Clear PIN');
    final cleanBranchId = branchId.trim();
    final cleanPin = pin.trim();
    if (cleanBranchId.isEmpty) {
      throw Exception('Branch is required.');
    }
    if (!RegExp(r'^\d{4,8}$').hasMatch(cleanPin)) {
      throw Exception('Force Clear PIN must be 4-8 digits.');
    }
    if (!canManageForceClearPin(userScope)) {
      throw Exception('Only managers and admins can set the Force Clear PIN.');
    }

    await _callPosAction(
      'posSetForceClearPin',
      {
        'branchId': cleanBranchId,
        'pin': cleanPin,
        'clientActor': _getRecorder(userScope),
      },
      formatError: displayTableActionError,
    );
  }

  /// Marks a table as needing cleaning (dirty). Used by Pay All flow.
  /// Staff must confirm clearance from the floor plan before it becomes available.
  Future<void> freeTable({
    required List<String> branchIds,
    required String tableId,
  }) async {
    await ConnectionUtils.requireOnline(action: 'free POS tables');
    await cleanupTableIfEmpty(branchIds: branchIds, tableId: tableId);
    debugPrint(
        '🧹 POS: Table $tableId marked dirty via freeTable (needs cleaning)');
  }

  /// Staff confirms the table has been cleaned and reset. Makes it available.
  Future<void> markTableClean({
    required List<String> branchIds,
    required String tableId,
  }) async {
    await ConnectionUtils.requireOnline(action: 'mark POS tables clean');
    if (branchIds.isEmpty) {
      throw Exception('Select a branch before marking a table clean.');
    }
    final wasSelectedTable = _selectedTableId == tableId;
    final previousOrders =
        List<DocumentSnapshot<Map<String, dynamic>>>.from(_ongoingOrders);
    final previousExistingOrderId = _existingOrderId;
    final previousOccupiedAt = _tableOccupiedAt;
    if (wasSelectedTable) {
      _clearSelectedTableOccupancyIfCurrent(tableId);
      notifyListeners();
    }

    // ── Optimistic UI: immediately mark the table as available in the Branch
    // document so the floor plan tile updates instantly (via its snapshot
    // listener) without waiting for the cloud function to respond.
    final branchRef =
        FirebaseFirestore.instance.collection('Branch').doc(branchIds.first);
    String? previousTableStatus;
    try {
      final branchSnap = await branchRef.get();
      final tables = branchSnap.data()?['Tables'] as Map?;
      previousTableStatus = tables?[tableId]?['status']?.toString();
      // Apply optimistic write — Firestore SDK caches this locally at once.
      unawaited(branchRef.update({'Tables.$tableId.status': 'available'}));
    } catch (_) {
      // Non-critical — cloud function is still called regardless.
    }

    try {
      await _callPosAction(
        'posMarkTableClean',
        {
          'branchId': branchIds.first,
          'tableId': tableId,
        },
        formatError: displayTableActionError,
      );
      debugPrint('✅ POS: Table $tableId cleared by staff — now available');
    } catch (e) {
      // Revert the optimistic Firestore write.
      if (previousTableStatus != null) {
        try {
          unawaited(branchRef
              .update({'Tables.$tableId.status': previousTableStatus}));
        } catch (_) {}
      }
      if (wasSelectedTable) {
        _ongoingOrders = previousOrders;
        _existingOrderId = previousExistingOrderId;
        _tableOccupiedAt = previousOccupiedAt;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Pre-select a table for the "Add Items" flow.
  /// Sets order type to dine-in, selects the table, and finds the
  /// active order to append items to.
  Future<void> loadTableContext(String tableId, String tableName,
      {int? guestCount, List<String>? branchIds}) async {
    final previousTableId = _selectedTableId;
    final previousGuestCount = _guestCount;
    final normalizedGuestCount =
        guestCount != null && guestCount > 0 ? guestCount : null;

    _orderType = PosOrderType.dineIn;
    _selectedTableId = tableId;
    _selectedTableName = tableName;
    _guestCount = normalizedGuestCount ??
        (previousTableId == tableId ? previousGuestCount : null);
    _existingOrderId = null;
    _disposeSubscription();

    if (branchIds != null && branchIds.isNotEmpty) {
      final hasActiveOrders =
          await _syncSelectedTableOrders(branchIds, notify: false);
      _guestCount ??= _guestCountFromOrders(_ongoingOrders);
      _startOrdersListener(tableId, branchIds);

      try {
        final branchSnap = await FirebaseFirestore.instance
            .collection('Branch')
            .doc(branchIds.first)
            .get();
        final rawData = branchSnap.data();
        if (rawData != null) {
          final tables = rawData['Tables'] ?? rawData['tables'];
          final tableDataRaw = tables is Map ? tables[tableId] : null;
          final tableData = tableDataRaw is Map ? tableDataRaw : null;
          if (tableData != null) {
            final timestamp = tableData['occupiedAt'];
            final tableStatus = tableData['status']?.toString();
            final currentOrderId = tableData['currentOrderId']?.toString();
            final occupiedSource = tableData['occupiedSource']?.toString();
            final holdId = tableData['seatingHoldId']?.toString();
            final holdExpiresAt = tableData['seatingHoldExpiresAt'];
            DateTime? holdExpires;
            if (holdExpiresAt is Timestamp) {
              holdExpires = holdExpiresAt.toDate();
            } else if (holdExpiresAt is num) {
              holdExpires = DateTime.fromMillisecondsSinceEpoch(
                holdExpiresAt.toInt(),
              );
            }
            final isOwnActiveSeatingHold = occupiedSource == 'seating_hold' &&
                _seatingHoldId != null &&
                holdId == _seatingHoldId &&
                (holdExpires == null || holdExpires.isAfter(DateTime.now()));
            if (hasActiveOrders && timestamp is Timestamp) {
              _tableOccupiedAt = timestamp.toDate();
            } else {
              _tableOccupiedAt = null;
            }
            if (!hasActiveOrders &&
                occupiedSource != 'reservation' &&
                !isOwnActiveSeatingHold &&
                (tableStatus == 'occupied' ||
                    timestamp is Timestamp ||
                    (currentOrderId != null && currentOrderId.isNotEmpty))) {
              await cleanupTableIfEmpty(
                branchIds: branchIds,
                tableId: tableId,
              );
            }
          } else {
            _tableOccupiedAt = null;
          }
        }
      } catch (e) {
        _tableOccupiedAt = null;
      }
    } else {
      _ongoingOrders = [];
      notifyListeners();
      return;
    }

    notifyListeners();
  }

  /// H3 FIX: Atomically clear cart and switch to a new table context without
  /// emitting an intermediate "empty" state. This prevents the POS screen from
  /// briefly flashing an empty cart when the floor plan switches tables.
  Future<void> switchToTable(
    String tableId,
    String tableName, {
    int? guestCount,
    List<String>? branchIds,
  }) async {
    final preserveCurrentHold = _selectedTableId == tableId &&
        _seatingHoldId != null &&
        (_seatingHoldExpiresAt == null ||
            _seatingHoldExpiresAt!.isAfter(DateTime.now()));
    // Reset cart state WITHOUT notifying listeners
    _cartItems.clear();
    _existingOrderId = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _orderDiscount = 0;
    _orderNotes = '';
    _ongoingOrders = [];
    _tableOccupiedAt = null;
    if (!preserveCurrentHold) {
      _seatingHoldId = null;
      _seatingHoldExpiresAt = null;
    }
    _disposeSubscription();
    // loadTableContext will set the new table and notifyListeners once
    await loadTableContext(tableId, tableName,
        guestCount: guestCount, branchIds: branchIds);
  }

  int? _guestCountFromOrders(Iterable<DocumentSnapshot> orders) {
    for (final doc in orders) {
      final raw = doc.data();
      if (raw is Map<String, dynamic>) {
        final count = _guestCountFromData(raw);
        if (count != null) return count;
      } else if (raw is Map) {
        final count = _guestCountFromData(raw.cast<String, dynamic>());
        if (count != null) return count;
      }
    }
    return null;
  }

  int? _guestCountFromData(Map<String, dynamic> data) {
    final raw = data['guestCount'] ??
        data['numberOfGuests'] ??
        data['guests'] ??
        data['guest_count'];
    if (raw is int && raw > 0) return raw;
    if (raw is num && raw > 0) return raw.round();
    if (raw is String) {
      final parsed = int.tryParse(raw);
      if (parsed != null && parsed > 0) return parsed;
    }
    return null;
  }

  void _disposeSubscription() {
    _ordersSubscription?.cancel();
    _ordersSubscription = null;
  }

  void _startOrdersListener(String tableId, List<String> branchIds) {
    if (branchIds.isEmpty) return;
    final primaryBranchId = branchIds.first;
    _disposeSubscription();
    _ordersSubscription = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: primaryBranchId)
        .where('tableId', isEqualTo: tableId)
        .where('Order_type', isEqualTo: 'dine_in')
        .limit(100)
        .snapshots()
        .listen((snapshot) {
      final occupyingDocs = snapshot.docs
          .where((doc) => isActiveTableOccupyingOrderData(
                doc.data(),
                tableId: tableId,
              ))
          .toList(growable: false)
        ..sort(_compareOrderDocsByTimestamp);
      _ongoingOrders = occupyingDocs;
      if (occupyingDocs.isEmpty) {
        _existingOrderId = null;
        _tableOccupiedAt = null;
        notifyListeners();
        return;
      }
      if (_guestCount == null || _guestCount! <= 0) {
        _guestCount = _guestCountFromOrders(occupyingDocs);
      }
      QueryDocumentSnapshot<Map<String, dynamic>>? unpaidOrder;
      for (final doc in occupyingDocs) {
        if (!PosOrderLifecycle.isPaymentCaptured(doc.data())) {
          unpaidOrder = doc;
          break;
        }
      }
      _existingOrderId = unpaidOrder?.id;
      notifyListeners();
    }, onError: (e) {
      debugPrint('⚠️ POS: Subscription error: $e');
    });
  }

  void _startSingleOrderListener(String orderId) {
    _disposeSubscription();
    _ordersSubscription = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .doc(orderId)
        .snapshots()
        .listen((doc) {
      if (doc.exists) {
        final data = doc.data();
        final normalizedStatus =
            AppConstants.normalizeStatus(data?['status']?.toString());
        final isClosed = data == null ||
            PosOrderLifecycle.isCancelled(data) ||
            PosOrderLifecycle.isCompleted(data) ||
            PosOrderLifecycle.isPaymentCaptured(data) ||
            AppConstants.isTerminalStatus(normalizedStatus);
        if (isClosed) {
          _ongoingOrders = [];
          _existingOrderId = null;
          _tableOccupiedAt = null;
        } else {
          _ongoingOrders = [doc];
          _existingOrderId = doc.id;
          if (_guestCount == null || _guestCount! <= 0) {
            _guestCount = _guestCountFromOrders([doc]);
          }
        }
      } else {
        _ongoingOrders = [];
        _existingOrderId = null;
        _tableOccupiedAt = null;
      }
      notifyListeners();
    }, onError: (e) {
      debugPrint('⚠️ POS: Single order subscription error: $e');
    });
  }

  /// Merges cart items into an existing active order on the table.
  /// Wrapped in a transaction to prevent race conditions in busy environments.
  Future<String> _appendToExistingOrder({
    required UserScopeService userScope,
    required List<String> branchIds,
    required String initialStatus,
  }) async {
    await ConnectionUtils.requireOnline(action: 'append POS orders');
    final orderId = _existingOrderId!;
    // POS orders should only ever be associated with ONE branch.
    final primaryBranchId = branchIds.first;
    final singleBranchList = [primaryBranchId];

    _isSubmitting = true;
    notifyListeners();

    try {
      final result = await _submitCartOnServer(
        userScope: userScope,
        branchIds: singleBranchList,
        initialStatus: initialStatus,
        existingOrderIds: [orderId],
      );
      final submittedOrderId =
          result['orderId']?.toString().trim().isNotEmpty == true
              ? result['orderId'].toString().trim()
              : orderId;

      clearCart();
      return submittedOrderId;
    } catch (e, stackTrace) {
      _logError('POS: Failed to append to order', e, stackTrace: stackTrace);
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<String> _appendToExistingOrderOffline({
    required UserScopeService userScope,
    required List<String> branchIds,
  }) async {
    throw const OfflineOperationException(posOnlineRequiredMessage);
  }

  // ── Utility Helpers (Static) ──────────────────────────────────
  static String mapLegacyStatusToOrder(String status) {
    return PosOrderLifecycle.normalizeOrderStage(status);
  }

  static String mapLegacyStatusToPayment(String status) {
    switch (status.toLowerCase()) {
      case 'paid':
      case 'collected':
        return 'paid';
      case 'refunded':
        return 'refunded';
      default:
        return 'unpaid';
    }
  }

  static String getOrderStatus(Map<String, dynamic> data) {
    return PosOrderLifecycle.stageFromData(data);
  }

  static String getPaymentStatus(Map<String, dynamic> data) {
    return PosOrderLifecycle.paymentStatusFromData(data);
  }

  static String getCustomerDisplayStatus(Map<String, dynamic> data) {
    final paymentStatus = getPaymentStatus(data);
    if (paymentStatus == PosOrderLifecycle.paymentPaid) {
      return AppConstants.statusPaid;
    }
    if (paymentStatus == PosOrderLifecycle.paymentRefunded) {
      return AppConstants.statusRefunded;
    }
    return getOrderStatus(data);
  }

  static String getNormalizedOrderType(Map<String, dynamic> data) {
    return PosOrderLifecycle.orderTypeFromData(data);
  }

  static bool isPaymentCaptured(Map<String, dynamic> data) {
    return PosOrderLifecycle.isPaymentCaptured(data);
  }

  static bool requiresKitchenDecision(Map<String, dynamic> data) {
    return PosOrderLifecycle.requiresChefDecision(data);
  }

  static int? getKitchenDecisionSecondsRemaining(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    return PosOrderLifecycle.kitchenResponseSecondsRemaining(data, now: now);
  }

  static bool shouldAutoAcceptPending(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    return PosOrderLifecycle.shouldAutoAcceptPending(data, now: now);
  }

  static bool isKitchenRejected(Map<String, dynamic> data) {
    return PosOrderLifecycle.isKitchenRejected(data);
  }

  static double getOutstandingAmount(Map<String, dynamic> data) {
    return PosOrderLifecycle.outstandingAmount(data);
  }

  static Map<String, String>? getKdsPrimaryAction(
    Map<String, dynamic> data, {
    bool isRecall = false,
  }) {
    return PosOrderLifecycle.kdsPrimaryAction(data, isRecall: isRecall);
  }
}
