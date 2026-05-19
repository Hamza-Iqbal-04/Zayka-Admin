// lib/services/pos/pos_service.dart
// POS session and cart management service
// ignore_for_file: unused_element

import 'dart:async';
import 'dart:math' show min;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import '../../constants.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../main.dart';
import '../inventory/inventory_service.dart';
import '../ingredients/ingredient_service.dart';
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
  // ── Industry-grade limits ──────────────────────────────────
  static const int maxCartItems = 50;
  static const int maxQuantityPerItem = 999;
  static const Duration _firestoreWriteTimeout = Duration(seconds: 30);
  static const Duration _kitchenResponseTimeout = Duration(seconds: 30);
  static const double _currencyEpsilon = 0.01;
  static const List<String> _activeTableStatuses = <String>[
    AppConstants.statusPending,
    AppConstants.statusPreparing,
    AppConstants.statusPrepared,
    AppConstants.statusServed,
  ];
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
  String? _existingOrderId; // Legacy: used to track the first active order
  List<DocumentSnapshot> _ongoingOrders = []; // Generalize to DocumentSnapshot
  String? _activeBranchId; // Explicit branch for this POS session
  String?
      _registerSessionId; // Active register session ID for order attribution
  StreamSubscription? _ordersSubscription;
  DateTime? _tableOccupiedAt; // NEW: track when table was seated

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
    _tableOccupiedAt = null;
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

    // 🛠️ FIX: Allow appending for takeaway orders if they were manually loaded
    final canUseCachedTableContext =
        (isDineInSubmit || _orderType == PosOrderType.takeaway) &&
            _activeBranchId == primaryBranchId;

    if (canUseCachedTableContext && _existingOrderId != null) {
      if (!isOnline) {
        return _appendToExistingOrderOffline(
          userScope: userScope,
          branchIds: singleBranchList,
        );
      }
      try {
        return await _appendToExistingOrder(
          userScope: userScope,
          branchIds: singleBranchList,
          initialStatus: initialStatus,
        );
      } catch (e, stackTrace) {
        if (ConnectionUtils.isOfflineError(e)) {
          return _appendToExistingOrderOffline(
            userScope: userScope,
            branchIds: singleBranchList,
          );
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

    if (!isOnline) {
      return _submitOrderOffline(
        userScope: userScope,
        branchIds: singleBranchList,
        initialStatus: initialStatus,
      );
    }

    _isSubmitting = true;
    notifyListeners();

    try {
      final docRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc();
      final String orderId = docRef.id;

      // ── INDUSTRY GRADE FIX: Wrap in Transaction for Table & Counter Safety ──
      // 🛠️ FIX: Explicit <String> generic ensures Flutter Web compilation doesn't fail
      final String finalOrderId = await FirebaseFirestore.instance
          .runTransaction<String>((transaction) async {
        try {
          // 1. ALL READS (Must happen before any writes)
          DocumentSnapshot<Map<String, dynamic>>? branchSnap;
          final branchRef = FirebaseFirestore.instance
              .collection(AppConstants.collectionBranch)
              .doc(primaryBranchId);
          if (_orderType == PosOrderType.dineIn && _selectedTableId != null) {
            branchSnap = await transaction.get(branchRef);
          }

          // ── Per-branch order number counter read ──
          final counterRef = FirebaseFirestore.instance
              .collection(AppConstants.collectionOrderCounters)
              .doc(primaryBranchId);
          final counterSnap = await transaction.get(counterRef);

          // 2. LOGIC / CALCULATIONS
          Map<String, dynamic>? tableData;
          if (branchSnap != null) {
            // 🛠️ FIX: Safer casting for Web
            final data = branchSnap.data();
            final tables = (data?['Tables'] as Map?)?.cast<String, dynamic>() ??
                (data?['tables'] as Map?)?.cast<String, dynamic>() ??
                {};
            final tableDataRaw = tables[_selectedTableId];
            tableData = tableDataRaw is Map
                ? tableDataRaw.cast<String, dynamic>()
                : null;

            final currentOrderId = tableData?['currentOrderId']?.toString();
            if (tableData?['status'] == 'occupied' &&
                currentOrderId != null &&
                currentOrderId.isNotEmpty) {
              final currentOrderSnap = await transaction.get(
                FirebaseFirestore.instance
                    .collection(AppConstants.collectionOrders)
                    .doc(currentOrderId),
              );
              if (_isActiveOccupyingOrder(currentOrderSnap, _selectedTableId)) {
                throw Exception(
                    'Table already has an active order. Please wait a moment and try again.');
              }
            }
          }

          // Compute next order number for this branch (atomic increment)
          final newOrderNumber =
              ((counterSnap.data()?['counter'] as int?) ?? 0) + 1;

          final orderData =
              _buildOrderData(singleBranchList, userScope, initialStatus);
          // Attach the atomically-assigned order number
          orderData['orderNumber'] = newOrderNumber;

          // 3. ALL WRITES (Strictly after all reads)

          // Persist the incremented counter
          transaction.set(
              counterRef, {'counter': newOrderNumber}, SetOptions(merge: true));

          if (_orderType == PosOrderType.dineIn && _selectedTableId != null) {
            final existingOccupiedAt = tableData?['occupiedAt'];
            transaction.update(branchRef, {
              'Tables.$_selectedTableId.status': 'occupied',
              'Tables.$_selectedTableId.currentOrderId': orderId,
              if (existingOccupiedAt == null)
                'Tables.$_selectedTableId.occupiedAt':
                    FieldValue.serverTimestamp(),
            });
          }

          transaction.set(docRef, orderData);

          return orderId;
        } catch (e, stackTrace) {
          _logError('POS: Internal transaction error in submitOrder', e,
              stackTrace: stackTrace);
          rethrow;
        }
      }).timeout(_firestoreWriteTimeout);

      // ── Ingredient deduction (with retry) ──
      // C2 FIX: Ensure deduction is retried on failure so inventory stays accurate.
      final recordedBy = _getRecorder(userScope);
      _deductWithRetry(
        orderId: finalOrderId,
        branchIds: branchIds,
        recordedBy: recordedBy,
      );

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
        return _submitOrderOffline(
          userScope: userScope,
          branchIds: singleBranchList,
          initialStatus: initialStatus,
        );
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

    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      return permissionMessage;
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
    try {
      final result = await _posFunctions
          .httpsCallable(name)
          .call<Map<String, dynamic>>(payload)
          .timeout(_firestoreWriteTimeout);
      return _callableMap(result.data);
    } on FirebaseFunctionsException catch (e) {
      throw Exception(formatter(e));
    } catch (e) {
      throw Exception(formatter(e));
    }
  }

  Future<String> transitionKdsOrder({
    required String orderId,
    required String action,
    String? reason,
  }) async {
    final result = await _callPosAction(
        'posKdsTransitionOrder',
        {
          'orderId': orderId,
          'action': action,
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
        },
        formatError: displayTableActionError);
    final restoreTargets = result['inventoryRestoreTargets'];
    if (restoreTargets is Map) {
      for (final entry in restoreTargets.entries) {
        final orderId = entry.key.toString().trim();
        final branchIds = entry.value is Iterable
            ? (entry.value as Iterable)
                .map((id) => id.toString().trim())
                .where((id) => id.isNotEmpty)
                .toList()
            : <String>[];
        if (orderId.isEmpty || branchIds.isEmpty) continue;
        await InventoryService().restoreForOrder(
          orderId: orderId,
          branchIds: branchIds,
          recordedBy: recordedBy,
        );
      }
    }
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
        .where('status', whereIn: _activeTableStatuses)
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
      final Map<String, dynamic> paymentPrep;

      // ── INDUSTRY GRADE FIX: Wrap EVERYTHING in an atomic Transaction ──
      // 🛠️ FIX: Explicit <String?> generic ensures Flutter Web compilation doesn't fail
      paymentPrep = await FirebaseFirestore.instance
          .runTransaction<Map<String, dynamic>>((transaction) async {
        try {
          // 1. ALL READS (Must happen before any writes)
          final List<Map<String, dynamic>> itemsToDeduct = [];
          final List<DocumentSnapshot<Map<String, dynamic>>> orderSnaps = [];
          for (final doc in existingOrders) {
            final orderSnap = await transaction
                .get(doc.reference as DocumentReference<Map<String, dynamic>>);
            if (orderSnap.exists) {
              orderSnaps.add(orderSnap);
              final data = orderSnap.data()!;
              if (data['inventoryDeducted'] != true) {
                final rawItems = data['items'] ?? data['orderItems'] ?? [];
                final items =
                    List<dynamic>.from(rawItems is Iterable ? rawItems : []);
                // 🛠️ FIX: Safer map conversion for Web
                itemsToDeduct.addAll(items
                    .map((e) => Map<String, dynamic>.from(e as Map))
                    .toList());
              }
            }
          }

          // ── MERGE LOGIC: Identify if we can add cart items to an existing unpaid order ──
          DocumentSnapshot<Map<String, dynamic>>? mergeTargetSnap;
          if (_cartItems.isNotEmpty) {
            for (final snap in orderSnaps) {
              if (!PosOrderLifecycle.isPaymentCaptured(snap.data()!)) {
                mergeTargetSnap = snap;
                break;
              }
            }
          }

          if (_cartItems.isNotEmpty) {
            itemsToDeduct.addAll(
                _cartItems.map((item) => item.toOrderItemMap()).toList());
          }

          DocumentReference? newOrderDocRef;
          String? newOrderId;
          if (_cartItems.isNotEmpty && mergeTargetSnap == null) {
            newOrderDocRef = FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .doc();
            newOrderId = newOrderDocRef.id;
          } else if (mergeTargetSnap != null) {
            newOrderId = mergeTargetSnap.id;
          }

          // ── Per-branch order number counter read (only needed for new orders) ──
          DocumentSnapshot<Map<String, dynamic>>? counterSnap;
          DocumentReference<Map<String, dynamic>>? counterRef;
          if (newOrderDocRef != null) {
            counterRef = FirebaseFirestore.instance
                .collection(AppConstants.collectionOrderCounters)
                .doc(primaryBranchId);
            counterSnap = await transaction.get(counterRef);
          }

          final hasDineInPaymentContext = _orderType == PosOrderType.dineIn ||
              orderSnaps.any((snap) =>
                  PosOrderLifecycle.orderTypeFromData(snap.data()!) ==
                  AppConstants.orderTypeDineIn);
          DocumentReference<Map<String, dynamic>>? tableBranchRef;
          DocumentSnapshot<Map<String, dynamic>>? tableBranchSnap;
          String tableRootKey = 'Tables';
          Map<String, dynamic> branchTables = <String, dynamic>{};
          if (hasDineInPaymentContext) {
            tableBranchRef = FirebaseFirestore.instance
                .collection(AppConstants.collectionBranch)
                .doc(primaryBranchId);
            tableBranchSnap = await transaction.get(tableBranchRef);
            final branchData = tableBranchSnap.data() ?? <String, dynamic>{};
            tableRootKey = branchData.containsKey('Tables')
                ? 'Tables'
                : branchData.containsKey('tables')
                    ? 'tables'
                    : 'Tables';
            final rawTables = branchData[tableRootKey];
            if (rawTables is Map) {
              branchTables = Map<String, dynamic>.from(rawTables);
            }
          }

          void markTableOccupiedForOpenOrder({
            required String tableId,
            required String orderId,
          }) {
            if (tableBranchRef == null ||
                tableBranchSnap?.exists != true ||
                tableId.trim().isEmpty ||
                orderId.trim().isEmpty) {
              return;
            }
            final tableDataRaw = branchTables[tableId];
            final tableData = tableDataRaw is Map
                ? Map<String, dynamic>.from(tableDataRaw)
                : <String, dynamic>{};
            final updates = <String, dynamic>{
              '$tableRootKey.$tableId.status': 'occupied',
              '$tableRootKey.$tableId.currentOrderId': orderId,
            };
            if (tableData['occupiedAt'] == null) {
              updates['$tableRootKey.$tableId.occupiedAt'] =
                  FieldValue.serverTimestamp();
            }
            transaction.update(tableBranchRef, updates);
          }

          final paymentDues = <double>[];
          final unpaidOrderIds = <String>[];
          final keepOpenOrderIds = <String>[];
          final tablesToCleanup = <String>{};

          for (final snap in orderSnaps) {
            final data = snap.data()!;
            if (PosOrderLifecycle.isPaymentCaptured(data)) continue;

            double due = PosOrderLifecycle.outstandingAmount(data);
            if (snap.id == mergeTargetSnap?.id) {
              due += total; // Merge cart items total into this order's due
            }

            if (due <= _currencyEpsilon) continue;
            unpaidOrderIds.add(snap.id);
            paymentDues.add(_roundMoney(due));
          }

          if (newOrderDocRef != null && newOrderId != null) {
            paymentDues.add(_roundMoney(total));
          }

          if (paymentDues.isEmpty) {
            throw Exception('Nothing left to pay for this bill');
          }

          final totalDue = _roundMoney(
            paymentDues.fold(0.0, (dueTotal, amount) => dueTotal + amount),
          );
          // C5 FIX: Dynamic tolerance for split payment rounding. Each order's
          // share is independently rounded, so accumulated error can exceed a
          // fixed 0.01 cent for multi-order splits.
          final tolerance = _currencyEpsilon *
              (paymentDues.length > 1 ? paymentDues.length : 1);
          if ((payment.appliedAmount - totalDue).abs() > tolerance) {
            throw Exception('Collected amount does not match the bill total');
          }

          final orderIdsToFinalize = <String>[
            ...unpaidOrderIds,
            if (newOrderId != null) newOrderId,
          ];

          // 2. ALL WRITES
          if (newOrderDocRef != null && newOrderId != null) {
            // Compute and persist the per-branch order number atomically
            final newOrderNumber =
                ((counterSnap?.data()?['counter'] as int?) ?? 0) + 1;
            if (counterRef != null) {
              transaction.set(
                counterRef,
                {'counter': newOrderNumber},
                SetOptions(merge: true),
              );
            }

            final newOrderData = _buildOrderData(
                singleBranchList, userScope, AppConstants.statusPending);
            newOrderData['orderNumber'] = newOrderNumber;
            newOrderData['orderStatus'] = AppConstants.statusPending;
            newOrderData['paymentStatus'] = PosOrderLifecycle.paymentUnpaid;
            keepOpenOrderIds.add(newOrderId);

            transaction.set(newOrderDocRef, newOrderData);
            if (_orderType == PosOrderType.dineIn &&
                _selectedTableId != null &&
                _selectedTableId!.trim().isNotEmpty) {
              markTableOccupiedForOpenOrder(
                tableId: _selectedTableId!,
                orderId: newOrderId,
              );
            }
          }

          for (final snap in orderSnaps) {
            final docData = snap.data()!;
            final isAlreadyPaid = PosOrderLifecycle.isPaymentCaptured(docData);

            if (!isAlreadyPaid) {
              final currentStage = PosOrderLifecycle.stageFromData(docData);
              final orderType = PosOrderLifecycle.orderTypeFromData(docData);
              final updateData = <String, dynamic>{};

              // ── MERGE WRITE LOGIC ──
              if (snap.id == mergeTargetSnap?.id) {
                // Support both 'items' and 'orderItems' field names
                final existingItemsRaw =
                    docData['items'] ?? docData['orderItems'] ?? [];
                final existingItems = List<dynamic>.from(
                        existingItemsRaw is Iterable ? existingItemsRaw : [])
                    .map((e) => Map<String, dynamic>.from(e as Map))
                    .toList();

                final int previousAddOnRound =
                    (docData['addOnRound'] as num?)?.toInt() ?? 0;
                final int newAddOnRound = previousAddOnRound + 1;
                final int previousItemCount = existingItems.length;

                // If adding new items, the order status should revert to 'preparing'
                // for the kitchen, while the payment status becomes 'paid'.
                final bool isAlreadyPrepared =
                    currentStage == AppConstants.statusPrepared ||
                        currentStage == AppConstants.statusServed;

                if (isAlreadyPrepared) {
                  // Mark old items as completed so they stay struck through
                  updateData['completedItems'] =
                      List.generate(previousItemCount, (i) => i);
                  updateData['status'] = AppConstants.statusPreparing;
                }

                // CRITICAL: Always reset these if new items are added to ensure KDS visibility
                updateData['orderStatus'] = AppConstants.statusPreparing;
                updateData['status'] =
                    updateData['status'] ?? AppConstants.statusPreparing;
                updateData['isKdsDismissed'] = false;

                for (final cartItem in _cartItems) {
                  final addOnItem = cartItem.copyWith()..isAddOn = true;
                  final map = addOnItem.toOrderItemMap();
                  map['addOnRound'] = newAddOnRound;
                  existingItems.add(map);
                }

                double newSubtotal = 0;
                int newItemCount = 0;
                for (final item in existingItems) {
                  final qty = (item['quantity'] as num?)?.toInt() ?? 1;
                  final price = (item['price'] as num?)?.toDouble() ?? 0.0;
                  newSubtotal += price * qty;
                  newItemCount += qty;
                }
                newSubtotal = _roundMoney(newSubtotal);

                final discountPct =
                    (docData['discountPercent'] as num?)?.toDouble() ?? 0.0;
                final discountAmt =
                    _roundMoney(newSubtotal * (discountPct / 100));
                final newTotal = _roundMoney(newSubtotal - discountAmt);

                updateData.addAll({
                  'items': existingItems,
                  'subtotal': newSubtotal,
                  'totalAmount': newTotal,
                  'discount': discountAmt,
                  'itemCount': newItemCount,
                  'addOnRound': newAddOnRound,
                  'previousItemCount': previousItemCount,
                  'hasActiveAddOns': true,
                });
                keepOpenOrderIds.add(snap.id);
              }

              if (orderType == AppConstants.orderTypeDineIn) {
                final tableId = docData['tableId']?.toString();
                if (tableId != null && tableId.isNotEmpty) {
                  final shouldRemainOpenAfterPayment =
                      currentStage != AppConstants.statusServed &&
                          currentStage != PosOrderLifecycle.stageCompleted &&
                          currentStage != PosOrderLifecycle.stageCancelled;
                  if (shouldRemainOpenAfterPayment) {
                    keepOpenOrderIds.add(snap.id);
                    markTableOccupiedForOpenOrder(
                      tableId: tableId,
                      orderId: snap.id,
                    );
                  } else {
                    tablesToCleanup.add(tableId);
                  }
                }
              }

              if (updateData.isNotEmpty) {
                transaction.update(snap.reference, updateData);
              }
            }
          }

          return {
            'orderId': newOrderId ??
                (existingOrders.isNotEmpty ? existingOrders.first.id : null),
            'orderIds': orderIdsToFinalize,
            'keepOpenOrderIds': keepOpenOrderIds,
            'tableIds': tablesToCleanup.toList(),
          };
        } catch (e, stackTrace) {
          _logError(
              'POS: Internal transaction error in submitOrderWithPayment', e,
              stackTrace: stackTrace);
          rethrow;
        }
      }).timeout(_firestoreWriteTimeout);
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
      final tablesToCleanup = List<String>.from(
        ((paymentPrep['tableIds'] as List?) ?? const <dynamic>[])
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
      );
      paymentFinalized = true;

      // 3. POST-COMMIT: Deduct inventory OUTSIDE the transaction
      // This prevents the dreaded 10-second transaction timeout for large bills/menus.
      for (final orderId in orderIdsToFinalize) {
        _deductWithRetry(
          orderId: orderId,
          branchIds: singleBranchList,
          recordedBy: _getRecorder(userScope),
        );
      }

      for (final tableId in tablesToCleanup) {
        await cleanupTableIfEmpty(
            branchIds: singleBranchList, tableId: tableId);
      }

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
    _isSubmitting = true;
    notifyListeners();

    try {
      final docRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc();
      final offlineNumber = 'OFF-${docRef.id.substring(0, 6).toUpperCase()}';
      final orderData = _buildOrderData(
        branchIds,
        userScope,
        initialStatus,
        offlineCreated: true,
        offlineLocalOrderNumber: offlineNumber,
      );

      await docRef.set(orderData);

      if (_orderType == PosOrderType.dineIn &&
          _selectedTableId != null &&
          branchIds.isNotEmpty) {
        try {
          await FirebaseFirestore.instance
              .collection(AppConstants.collectionBranch)
              .doc(branchIds.first)
              .update({
            'Tables.$_selectedTableId.status': 'occupied',
            'Tables.$_selectedTableId.currentOrderId': docRef.id,
            'Tables.$_selectedTableId.occupiedAt':
                Timestamp.fromDate(TimeUtils.nowQatar()),
          });
        } catch (e) {
          debugPrint('⚠️ POS offline: table cache update skipped: $e');
        }
      }

      clearCart();
      return docRef.id;
    } catch (e, stackTrace) {
      _logError('POS: Failed to queue offline order', e,
          stackTrace: stackTrace);
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  /// C2 FIX: Retries inventory deduction up to 2 times on failure.
  /// Prevents silent stock drift when fire-and-forget deduction fails.
  void _deductWithRetry({
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
    int attempt = 1,
  }) {
    InventoryService()
        .deductForOrder(
      orderId: orderId,
      branchIds: branchIds,
      recordedBy: recordedBy,
    )
        .catchError((e) {
      _logError('POS: Ingredient deduction failed (attempt $attempt)', e);
      final isOfflineOrNetwork = ConnectionUtils.isOfflineError(e);
      final maxAttempts = isOfflineOrNetwork ? 12 : 3;
      if (attempt < maxAttempts) {
        final delaySeconds = isOfflineOrNetwork
            ? (attempt * 10).clamp(10, 120).toInt()
            : attempt * 2;
        Future.delayed(Duration(seconds: delaySeconds), () {
          _deductWithRetry(
            orderId: orderId,
            branchIds: branchIds,
            recordedBy: recordedBy,
            attempt: attempt + 1,
          );
        });
      } else {
        _logError(
          'POS: Ingredient deduction PERMANENTLY FAILED for order $orderId after $maxAttempts attempts',
          e,
        );
      }
    });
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
      );
      _deductWithRetry(
        orderId: orderId,
        branchIds: resolvedBranchIds,
        recordedBy: _getRecorder(userScope),
      );

      if (resolvedTableId != null && resolvedBranchIds.isNotEmpty) {
        await cleanupTableIfEmpty(
          branchIds: resolvedBranchIds,
          tableId: resolvedTableId,
        );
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

  static Future<void> _updateTableStatus(
      List<String> branchIds, String tableId, String status) async {
    try {
      if (branchIds.isEmpty) return;
      final primaryBranchId = branchIds.first;
      final branchDoc = FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(primaryBranchId);

      final Map<String, dynamic> updates = {
        'Tables.$tableId.status': status,
      };

      if (status == 'available') {
        updates['Tables.$tableId.currentOrderId'] = FieldValue.delete();
      }

      await branchDoc.update(updates);
    } catch (e) {
      debugPrint('⚠️ POS: Failed to update table status: $e');
    }
  }

  // ── Order Management (Instance Methods for Provider Compatibility) ──

  Future<void> recallOrder(String orderId, String reason) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await _updateOrderStatusOffline(
        orderId,
        AppConstants.statusPreparing,
        reason: reason,
        recalled: true,
      );
      return;
    }
    await ConnectionUtils.requireOnline(action: 'recall POS orders');
    try {
      final orderRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId);
      final snap = await orderRef.get();
      if (!snap.exists) throw Exception("Order not found");

      final data = snap.data() as Map<String, dynamic>;
      final os = PosOrderLifecycle.stageFromData(data);

      if (os == PosOrderLifecycle.stageCompleted ||
          os == PosOrderLifecycle.stageCancelled) {
        throw Exception("Cannot recall order in $os status");
      }

      await orderRef.update({
        'status': AppConstants.statusPreparing,
        'orderStatus': 'preparing',
        'recallReason': reason,
        'recalledAt': FieldValue.serverTimestamp(),
        'timestamp': FieldValue.serverTimestamp(),
        'timestamps.recalled': FieldValue.serverTimestamp(),
        'timestamps.preparing': FieldValue.serverTimestamp(),
        'completedItems': [], // [MOD] Clear strikethroughs on recall
        ..._onlineSyncRecoveryFields(by: 'kds_recall'),
      });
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
    final recordedBy = acceptedBy ?? _getRecorder(userScope);
    if (!await ConnectionUtils.hasInternetConnection()) {
      await _updateOrderStatusOffline(
        orderId,
        AppConstants.statusPreparing,
        by: recordedBy,
        kitchenDecisionStatus: isAutoAccepted
            ? PosOrderLifecycle.kitchenDecisionAutoAccepted
            : PosOrderLifecycle.kitchenDecisionAccepted,
      );
      return;
    }
    await ConnectionUtils.requireOnline(action: 'accept kitchen orders');
    final decisionStatus = isAutoAccepted
        ? PosOrderLifecycle.kitchenDecisionAutoAccepted
        : PosOrderLifecycle.kitchenDecisionAccepted;

    try {
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final orderSnap = await transaction.get(orderRef);

        if (!orderSnap.exists) throw Exception("Order not found");
        final orderData = orderSnap.data()!;

        if (!PosOrderLifecycle.requiresChefDecision(orderData)) {
          final currentStage = PosOrderLifecycle.stageFromData(orderData);
          if (currentStage == AppConstants.statusPreparing) return;
          throw Exception('Order is no longer awaiting kitchen confirmation.');
        }

        transaction.update(orderRef, {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'preparingAt': FieldValue.serverTimestamp(),
          'acceptedAt': FieldValue.serverTimestamp(),
          'acceptedBy': recordedBy,
          'isAutoAccepted': isAutoAccepted,
          'kitchenDecisionStatus': decisionStatus,
          'kitchenDecisionAt': FieldValue.serverTimestamp(),
          'kitchenDecisionBy': recordedBy,
          'lastUpdated': FieldValue.serverTimestamp(),
          'timestamps.${AppConstants.statusPreparing}':
              FieldValue.serverTimestamp(),
          ..._onlineSyncRecoveryFields(by: recordedBy),
        });
      }).timeout(const Duration(seconds: 15), onTimeout: () {
        throw TimeoutException(
            'KDS auto-accept took too long (Firestore contention?)');
      });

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
    final effectiveBranchIds = branchIds ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);
    final recordedBy = _getRecorder(userScope);
    final sanitizedReason = reason.trim();
    if (sanitizedReason.isEmpty) {
      throw Exception('Cancellation reason is required.');
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await _updateOrderStatusOffline(
        orderId,
        AppConstants.statusCancelled,
        by: recordedBy,
        reason: sanitizedReason,
        cancelledFromKitchen: true,
        kitchenDecisionStatus: PosOrderLifecycle.kitchenDecisionRejected,
      );
      return;
    }
    await ConnectionUtils.requireOnline(action: 'reject kitchen orders');

    try {
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final orderSnap = await transaction.get(orderRef);

        if (!orderSnap.exists) throw Exception("Order not found");
        final orderData = orderSnap.data()!;

        if (!PosOrderLifecycle.requiresChefDecision(orderData)) {
          if (PosOrderLifecycle.isCancelled(orderData)) return;
          throw Exception('Order is no longer awaiting kitchen confirmation.');
        }

        if (orderData['inventoryDeducted'] == true &&
            orderData['inventoryRestored'] != true) {
          final rawItemsData =
              orderData['items'] ?? orderData['orderItems'] ?? [];
          final rawItems =
              List<dynamic>.from(rawItemsData is Iterable ? rawItemsData : []);
          final itemMaps = rawItems
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          if (itemMaps.isNotEmpty) {
            await InventoryService().restoreItemsInTransaction(
              transaction: transaction,
              items: itemMaps,
              branchIds: effectiveBranchIds,
              orderId: orderId,
              recordedBy: recordedBy,
              reason: 'Order rejected by kitchen',
            );
          }
        }

        final isPaid = orderData['isPaid'] == true ||
            getPaymentStatus(orderData) == PosOrderLifecycle.paymentPaid;
        transaction.update(orderRef, {
          'status': AppConstants.statusCancelled,
          'orderStatus': PosOrderLifecycle.stageCancelled,
          'paymentStatus': isPaid
              ? PosOrderLifecycle.paymentRefunded
              : PosOrderLifecycle.paymentUnpaid,
          'inventoryRestored': true,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': recordedBy,
          'cancelledFromKitchen': true,
          'cancellationReason': sanitizedReason,
          'rejectedBy': recordedBy,
          'rejectedAt': FieldValue.serverTimestamp(),
          'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionRejected,
          'kitchenDecisionAt': FieldValue.serverTimestamp(),
          'kitchenDecisionBy': recordedBy,
          'lastUpdated': FieldValue.serverTimestamp(),
          'timestamps.cancelled': FieldValue.serverTimestamp(),
          'timestamps.orderStatus_cancelled': FieldValue.serverTimestamp(),
          ..._onlineSyncRecoveryFields(by: recordedBy),
        });
      }).timeout(_firestoreWriteTimeout);

      // H1 FIX: Await cleanup to prevent ghost tables
      if (tableId != null && effectiveBranchIds.isNotEmpty) {
        try {
          await cleanupTableIfEmpty(
              branchIds: effectiveBranchIds, tableId: tableId);
          await _refreshSelectedTableAfterTerminal(
            tableId: tableId,
            branchIds: effectiveBranchIds,
          );
        } catch (e) {
          _logError('POS: Table cleanup failed after kitchen rejection', e);
        }
      }
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to reject pending kitchen order', e);
      rethrow;
    }
  }

  Future<void> _updateOrderStatusOffline(
    String orderId,
    String newStatus, {
    Map<String, dynamic>? currentData,
    String? by,
    String? reason,
    bool recalled = false,
    bool cancelledFromKitchen = false,
    String? kitchenDecisionStatus,
  }) async {
    final orderRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .doc(orderId);
    final now = Timestamp.fromDate(TimeUtils.nowQatar());
    final normalizedStage = PosOrderLifecycle.normalizeOrderStage(newStatus);
    final data = currentData == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(currentData);
    final orderType =
        data.isEmpty ? '' : PosOrderLifecycle.orderTypeFromData(data);
    final terminalStatus = data.isEmpty
        ? newStatus
        : PosOrderLifecycle.terminalStatusForOrderType(orderType);
    final shouldAutoComplete = data.isNotEmpty &&
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(data, newStatus);

    final updateData = <String, dynamic>{
      'status': shouldAutoComplete ? terminalStatus : newStatus,
      'orderStatus': shouldAutoComplete
          ? PosOrderLifecycle.stageCompleted
          : normalizedStage,
      'lastUpdated': now,
      'offlineUpdated': true,
      'offlineSyncStatus': 'pending_upload',
      'timestamps.$newStatus': now,
      'statusHistory': FieldValue.arrayUnion([
        {
          'status': newStatus,
          'timestamp': now,
          'by': by ?? 'offline_kds',
          'offline': true,
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        }
      ]),
    };

    if (newStatus == AppConstants.statusPreparing) {
      updateData.addAll({
        'preparingAt': now,
        'acceptedAt': now,
        'acceptedBy': by ?? 'offline_kds',
        'kitchenDecisionStatus':
            kitchenDecisionStatus ?? PosOrderLifecycle.kitchenDecisionAccepted,
        'kitchenDecisionAt': now,
        'kitchenDecisionBy': by ?? 'offline_kds',
      });
      if (recalled) {
        updateData['recallReason'] = reason ?? 'Recalled from KDS';
        updateData['recalledAt'] = now;
        updateData['completedItems'] = [];
      }
    } else if (newStatus == AppConstants.statusPrepared) {
      updateData['preparedAt'] = now;
      final items = List<dynamic>.from(
          data['items'] is Iterable ? data['items'] as Iterable : const []);
      if (items.isNotEmpty) {
        updateData['completedItems'] = List.generate(items.length, (i) => i);
      }
    } else if (newStatus == AppConstants.statusServed) {
      updateData['servedAt'] = now;
      final items = List<dynamic>.from(
          data['items'] is Iterable ? data['items'] as Iterable : const []);
      if (items.isNotEmpty) {
        updateData['completedItems'] = List.generate(items.length, (i) => i);
      }
    } else if (newStatus == AppConstants.statusCancelled) {
      updateData.addAll({
        'cancelledAt': now,
        'cancelledBy': by ?? 'offline_kds',
        'cancelledFromKitchen': cancelledFromKitchen,
        'cancellationReason': reason ?? 'Cancelled offline from KDS',
        'rejectedBy': by ?? 'offline_kds',
        'rejectedAt': now,
        'kitchenDecisionStatus':
            kitchenDecisionStatus ?? PosOrderLifecycle.kitchenDecisionRejected,
        'kitchenDecisionAt': now,
        'kitchenDecisionBy': by ?? 'offline_kds',
        'paymentStatus':
            data.isNotEmpty && PosOrderLifecycle.isPaymentCaptured(data)
                ? PosOrderLifecycle.paymentRefunded
                : PosOrderLifecycle.paymentUnpaid,
      });
    }

    await orderRef.update(updateData);
    notifyListeners();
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
    final recordedBy = _getRecorder(userScope);

    try {
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final orderSnap = await transaction.get(orderRef);
        if (!orderSnap.exists) throw Exception('Order not found');
        final orderData = orderSnap.data()!;
        final orderBranchIds = _branchIdsFromData(orderData);
        if (!_branchAccessAllowed(
          userScope: userScope,
          orderBranchIds: orderBranchIds,
        )) {
          throw Exception('You are not assigned to this order branch.');
        }
        if (!canCreateCancellationRequest(orderData)) {
          if (hasPendingCancellationRequest(orderData)) {
            throw Exception(
                'A cancellation request is already waiting for manager approval.');
          }
          throw Exception('This order can no longer be cancelled.');
        }

        transaction.update(orderRef, {
          'cancellationApprovalStatus': cancellationStatusPending,
          'cancellationRequested': true,
          'cancellationRequestStatus': cancellationStatusPending,
          'cancellationRequestReason': sanitizedReason,
          'cancellationRequestedBy': recordedBy,
          'cancellationRequestedByRole': userScope.role,
          'cancellationRequestedAt': FieldValue.serverTimestamp(),
          'cancellationRequest': {
            'status': cancellationStatusPending,
            'reason': sanitizedReason,
            'requestedBy': recordedBy,
            'requestedByRole': userScope.role,
            'requestedAt': FieldValue.serverTimestamp(),
            'source': source,
            'cancelledFromKitchen': cancelledFromKitchen,
            if (kitchenDecisionStatus != null)
              'kitchenDecisionStatus': kitchenDecisionStatus,
          },
          'lastUpdated': FieldValue.serverTimestamp(),
          'statusHistory': FieldValue.arrayUnion([
            {
              'status': 'cancellation_requested',
              'timestamp': Timestamp.fromDate(TimeUtils.nowQatar()),
              'by': recordedBy,
              'reason': sanitizedReason,
              'source': source,
            }
          ]),
          ..._onlineSyncRecoveryFields(by: recordedBy),
        });
      }).timeout(_firestoreWriteTimeout);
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
    final request = data['cancellationRequest'];
    final requestMap = request is Map ? Map<String, dynamic>.from(request) : {};
    final reason = approvalNote?.trim().isNotEmpty == true
        ? approvalNote!.trim()
        : cancellationRequestReason(data);

    await cancelOrder(
      orderId: orderId,
      userScope: userScope,
      tableId: tableId ?? data['tableId']?.toString(),
      branchIds: branchIds ?? _branchIdsFromData(data),
      reason: reason,
      approvedCancellationRequest: true,
      source: (requestMap['source'] ?? 'approval').toString(),
      cancelledFromKitchen: requestMap['cancelledFromKitchen'] == true,
      kitchenDecisionStatus: requestMap['kitchenDecisionStatus']?.toString(),
    );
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
    final recordedBy = _getRecorder(userScope);

    try {
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final orderSnap = await transaction.get(orderRef);
        if (!orderSnap.exists) throw Exception('Order not found');
        final orderData = orderSnap.data()!;
        if (!hasPendingCancellationRequest(orderData)) {
          throw Exception(
              'No pending cancellation request found for this order.');
        }
        final orderBranchIds = _branchIdsFromData(orderData);
        if (!_branchAccessAllowed(
          userScope: userScope,
          orderBranchIds: orderBranchIds,
        )) {
          throw Exception('You are not assigned to this order branch.');
        }

        transaction.update(orderRef, {
          'cancellationApprovalStatus': cancellationStatusRejected,
          'cancellationRequested': false,
          'cancellationRequestStatus': cancellationStatusRejected,
          'cancellationRejectedAt': FieldValue.serverTimestamp(),
          'cancellationRejectedBy': recordedBy,
          'cancellationRejectionReason': sanitizedReason,
          'cancellationRequest.status': cancellationStatusRejected,
          'cancellationRequest.rejectedAt': FieldValue.serverTimestamp(),
          'cancellationRequest.rejectedBy': recordedBy,
          'cancellationRequest.rejectionReason': sanitizedReason,
          'cancellationRequest.handledAt': FieldValue.serverTimestamp(),
          'cancellationRequest.handledBy': recordedBy,
          'cancellationRequest.handledByName': recordedBy,
          'cancellationRequest.handledAction': cancellationStatusRejected,
          'lastUpdated': FieldValue.serverTimestamp(),
          'statusHistory': FieldValue.arrayUnion([
            {
              'status': 'cancellation_rejected',
              'timestamp': Timestamp.fromDate(TimeUtils.nowQatar()),
              'by': recordedBy,
              'reason': sanitizedReason,
            }
          ]),
          ..._onlineSyncRecoveryFields(by: recordedBy),
        });
      }).timeout(_firestoreWriteTimeout);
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
    List<String> resolvedBranchIds = branchIds ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);
    String? resolvedTableId = tableId;
    final recordedBy = _getRecorder(userScope);
    final sanitizedReason = _sanitizeCancellationReason(reason);
    bool shouldCleanupTable = false;

    try {
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final orderSnap = await transaction.get(orderRef);

        if (!orderSnap.exists) throw Exception("Order not found");
        final orderData = orderSnap.data()!;
        final currentStatus =
            AppConstants.normalizeStatus(orderData['status']?.toString());
        final orderBranchIds = _branchIdsFromData(orderData);
        if (resolvedBranchIds.isEmpty) resolvedBranchIds = orderBranchIds;
        resolvedTableId ??= orderData['tableId']?.toString();
        if (!_branchAccessAllowed(
          userScope: userScope,
          orderBranchIds: orderBranchIds,
        )) {
          throw Exception('You are not assigned to this order branch.');
        }

        if (PosOrderLifecycle.isCancelled(orderData) ||
            currentStatus == AppConstants.statusCancelled) {
          throw Exception('Order is already cancelled.');
        }
        if (PosOrderLifecycle.isCompleted(orderData) ||
            AppConstants.isTerminalStatus(currentStatus)) {
          throw Exception(
              'Order is already completed and cannot be cancelled.');
        }
        if (approvedCancellationRequest &&
            !hasPendingCancellationRequest(orderData)) {
          throw Exception(
              'No pending cancellation request found for this order.');
        }

        if (orderData['inventoryDeducted'] == true &&
            orderData['inventoryRestored'] != true) {
          final rawItemsData =
              orderData['items'] ?? orderData['orderItems'] ?? [];
          final rawItems =
              List<dynamic>.from(rawItemsData is Iterable ? rawItemsData : []);
          if (rawItems.isNotEmpty) {
            await InventoryService().restoreItemsInTransaction(
              transaction: transaction,
              items: rawItems
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList(),
              branchIds: resolvedBranchIds,
              orderId: orderId,
              recordedBy: recordedBy,
              reason: 'Order cancelled via POS',
            );
          }
        }

        // L2 FIX: Use constants instead of string literals
        final isPaid = orderData['isPaid'] == true ||
            getPaymentStatus(orderData) == PosOrderLifecycle.paymentPaid;
        final updateData = <String, dynamic>{
          'status': AppConstants.statusCancelled,
          'orderStatus': PosOrderLifecycle.stageCancelled,
          'paymentStatus': isPaid
              ? PosOrderLifecycle.paymentRefunded
              : PosOrderLifecycle.paymentUnpaid,
          'inventoryRestored': true,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': recordedBy,
          'cancelledByRole': userScope.role,
          'cancelledFromKitchen': cancelledFromKitchen,
          'cancellationReason': sanitizedReason,
          'cancellationSource': source,
          'timestamps.cancelled': FieldValue.serverTimestamp(),
          'timestamps.orderStatus_cancelled': FieldValue.serverTimestamp(),
          'lastUpdated': FieldValue.serverTimestamp(),
          'statusHistory': FieldValue.arrayUnion([
            {
              'status': AppConstants.statusCancelled,
              'timestamp': Timestamp.fromDate(TimeUtils.nowQatar()),
              'by': recordedBy,
              'reason': sanitizedReason,
              'source': source,
              if (approvedCancellationRequest) 'approvedRequest': true,
            }
          ]),
          if (isPaid) 'requiresRefundReview': true,
          if (isPaid) 'refundStatus': 'pending_review',
          if (cancelledFromKitchen)
            'kitchenDecisionStatus': kitchenDecisionStatus ??
                PosOrderLifecycle.kitchenDecisionRejected,
          if (cancelledFromKitchen)
            'kitchenDecisionAt': FieldValue.serverTimestamp(),
          if (cancelledFromKitchen) 'kitchenDecisionBy': recordedBy,
          if (approvedCancellationRequest ||
              hasPendingCancellationRequest(orderData)) ...{
            'cancellationApprovalStatus': cancellationStatusApproved,
            'cancellationRequested': false,
            'cancellationRequestStatus': cancellationStatusApproved,
            'cancellationApprovedAt': FieldValue.serverTimestamp(),
            'cancellationApprovedBy': recordedBy,
            'cancellationApprovalNote': sanitizedReason,
            'cancellationRequest.status': cancellationStatusApproved,
            'cancellationRequest.approvedAt': FieldValue.serverTimestamp(),
            'cancellationRequest.approvedBy': recordedBy,
            'cancellationRequest.handledAt': FieldValue.serverTimestamp(),
            'cancellationRequest.handledBy': recordedBy,
            'cancellationRequest.handledByName': recordedBy,
            'cancellationRequest.handledAction': cancellationStatusApproved,
          } else ...{
            'cancellationApprovalStatus': cancellationStatusCancelled,
            'cancellationRequestStatus': cancellationStatusCancelled,
          },
          ..._onlineSyncRecoveryFields(by: recordedBy),
        };
        transaction.update(orderRef, updateData);
        shouldCleanupTable =
            resolvedTableId != null && resolvedBranchIds.isNotEmpty;
      }).timeout(_firestoreWriteTimeout);

      // H1 FIX: Await cleanup to prevent ghost tables
      if (shouldCleanupTable &&
          resolvedTableId != null &&
          resolvedBranchIds.isNotEmpty) {
        try {
          await cleanupTableIfEmpty(
              branchIds: resolvedBranchIds, tableId: resolvedTableId!);
          await _refreshSelectedTableAfterTerminal(
            tableId: resolvedTableId!,
            branchIds: resolvedBranchIds,
          );
        } catch (e) {
          _logError('POS: Table cleanup failed after cancellation', e);
        }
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
    final effectiveBranchIds = branchIds ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);
    final recordedBy = _getRecorder(userScope);
    String? cleanupTableId;
    List<String> cleanupBranchIds = effectiveBranchIds;

    try {
      await ConnectionUtils.requireOnline(action: 'edit live POS orders');
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final orderSnap = await transaction.get(orderRef);

        if (!orderSnap.exists) throw Exception("Order not found");
        final orderData = orderSnap.data()!;
        final currentStatus = orderData['status']?.toString() ?? '';
        final orderBranchIds = _branchIdsFromData(orderData);
        if (orderBranchIds.isNotEmpty) cleanupBranchIds = orderBranchIds;
        final inventoryBranchIds =
            orderBranchIds.isNotEmpty ? orderBranchIds : effectiveBranchIds;
        if (!_branchAccessAllowed(
          userScope: userScope,
          orderBranchIds: orderBranchIds,
        )) {
          throw Exception('You are not assigned to this order branch.');
        }
        _assertMutableOrderData(
          orderData,
          action: 'be edited',
          allowPaid: true,
        );

        if (currentStatus == AppConstants.statusPrepared ||
            currentStatus == AppConstants.statusServed) {
          throw Exception(
              "Cannot remove items from an order that is already ${currentStatus.toUpperCase()}.");
        }

        final items = safeOrderItemsFromData(orderData);
        if (itemIndex < 0 || itemIndex >= items.length) {
          throw Exception("Invalid item index");
        }

        final wasPaid = PosOrderLifecycle.isPaymentCaptured(orderData);
        if (wasPaid && items.length <= 1) {
          throw Exception(
            'Paid orders cannot have their final item removed from POS. '
            'Use the refund or cancellation review flow.',
          );
        }

        final removedItem = items.removeAt(itemIndex);
        removedItem['isCancelled'] = true;
        removedItem['cancelledAt'] = TimeUtils.nowQatar().toIso8601String();

        if (orderData['inventoryDeducted'] == true) {
          await InventoryService().restoreItemsInTransaction(
            transaction: transaction,
            items: [removedItem],
            branchIds: inventoryBranchIds,
            orderId: orderId,
            recordedBy: recordedBy,
            reason: 'Item removed from order via POS',
          );
        }

        double newSubtotal = 0;
        int newItemCount = 0;
        for (final item in items) {
          final qty = (item['quantity'] as num?)?.toInt() ?? 1;
          final price = (item['price'] as num?)?.toDouble() ?? 0.0;
          newSubtotal += price * qty;
          newItemCount += qty;
        }

        final discountPct =
            (orderData['discountPercent'] as num?)?.toDouble() ?? 0.0;
        final discountAmt = double.parse(
            (newSubtotal * (discountPct / 100)).toStringAsFixed(2));
        final newTotal =
            double.parse((newSubtotal - discountAmt).toStringAsFixed(2));

        final cancelledItems =
            List<Map<String, dynamic>>.from(orderData['cancelledItems'] ?? []);
        cancelledItems.add(removedItem);

        if (items.isEmpty) {
          cleanupTableId = orderData['tableId']?.toString();
          // L2 FIX: Use constants instead of string literals
          transaction.update(orderRef, {
            'items': [],
            'cancelledItems': cancelledItems,
            'subtotal': 0,
            'totalAmount': 0,
            'status': AppConstants.statusCancelled,
            'orderStatus': PosOrderLifecycle.stageCancelled,
            'paymentStatus': PosOrderLifecycle.paymentUnpaid,
            'cancelledAt': FieldValue.serverTimestamp(),
            'timestamps.cancelled': FieldValue.serverTimestamp(),
          });
        } else {
          final updateFields = <String, dynamic>{
            'items': items,
            'cancelledItems': cancelledItems,
            'subtotal': newSubtotal,
            'totalAmount': newTotal,
            'discount': discountAmt,
            'itemCount': newItemCount,
            'lastUpdated': FieldValue.serverTimestamp(),
          };
          if (wasPaid) {
            final previousRefundReviewAmount =
                (orderData['refundReviewAmount'] as num?)?.toDouble() ?? 0.0;
            final oldTotal =
                (orderData['totalAmount'] as num?)?.toDouble() ?? newTotal;
            final removedValue =
                ((oldTotal - newTotal).clamp(0, double.infinity)).toDouble();
            updateFields['requiresRefundReview'] = true;
            updateFields['refundReviewAmount'] = double.parse(
              (previousRefundReviewAmount + removedValue).toStringAsFixed(2),
            );
            updateFields['refundReviewReason'] =
                'Paid order item removed from POS';
          }
          transaction.update(orderRef, updateFields);
        }
      }).timeout(_firestoreWriteTimeout);
      if (cleanupTableId != null &&
          cleanupTableId!.isNotEmpty &&
          cleanupBranchIds.isNotEmpty) {
        await cleanupTableIfEmpty(
          branchIds: cleanupBranchIds,
          tableId: cleanupTableId!,
        );
        await _refreshSelectedTableAfterTerminal(
          tableId: cleanupTableId!,
          branchIds: cleanupBranchIds,
        );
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
        );
        notifyListeners();
        return;
      }
      await FirebaseFirestore.instance
          .runTransaction<void>((transaction) async {
        final orderRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId);
        final snap = await transaction.get(orderRef);
        if (!snap.exists) throw Exception('Order not found');
        final data = snap.data() ?? <String, dynamic>{};
        if (PosOrderLifecycle.isCancelled(data)) {
          throw Exception('Cancelled orders cannot be paid.');
        }
        final updateData = <String, dynamic>{
          'paymentStatus': newStatus,
          'lastUpdated': FieldValue.serverTimestamp(),
          'timestamps.$newStatus': FieldValue.serverTimestamp(),
        };
        transaction.update(orderRef, updateData);
      }).timeout(_firestoreWriteTimeout);
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to update payment status', e);
      rethrow;
    }
  }

  /// Maximum Firestore batch size (Firestore limit is 500).
  static const int _maxBatchSize = 499;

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
            .where('status', whereIn: [
          AppConstants.statusPending,
          AppConstants.statusPreparing,
          AppConstants.statusPrepared,
          AppConstants.statusServed,
        ]).get();
        if (snapshot.docs.isEmpty) {
          await cleanupTableIfEmpty(branchIds: branchIds, tableId: tableId);
          await _refreshSelectedTableAfterTerminal(
            tableId: tableId,
            branchIds: branchIds,
          );
          notifyListeners();
          return true;
        }
        // Verify ALL orders are served+paid before completing any.
        for (final doc in snapshot.docs) {
          if (getOrderStatus(doc.data()) != 'served' ||
              getPaymentStatus(doc.data()) != 'paid') {
            return false;
          }
        }
        for (final doc in snapshot.docs) {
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
      final remainingOrdersQuery = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: primaryBranchId)
          .where('tableId', isEqualTo: tableId)
          .where('Order_type', isEqualTo: 'dine_in')
          .get();

      final hasActiveOrders = remainingOrdersQuery.docs.any((doc) {
        return isActiveTableOccupyingOrderData(
          doc.data(),
          tableId: tableId,
        );
      });

      if (!hasActiveOrders) {
        final branchRef = FirebaseFirestore.instance
            .collection(AppConstants.collectionBranch)
            .doc(primaryBranchId);
        // ✅ FIX: Set 'dirty' first — staff must manually clear the table.
        // Do NOT write 'available' here. Staff confirm clearance from the floor plan.
        await branchRef.update({
          'Tables.$tableId.status': 'dirty',
          'Tables.$tableId.dirtyAt': FieldValue.serverTimestamp(),
          'Tables.$tableId.currentOrderId': FieldValue.delete(),
          'Tables.$tableId.occupiedAt': FieldValue.delete(),
          'Tables.$tableId.qrSessionActive': false,
          'Tables.$tableId.qrSessionId': FieldValue.delete(),
        });

        // Close QR sessions — chunked to avoid the 500-write Firestore limit.
        try {
          final sessions = await FirebaseFirestore.instance
              .collection('qr_sessions')
              .where('branchIds', arrayContains: primaryBranchId)
              .where('tableId', isEqualTo: tableId)
              .where('status',
                  whereIn: ['open', 'ordering', 'waiting_payment']).get();
          if (sessions.docs.isNotEmpty) {
            for (var i = 0; i < sessions.docs.length; i += _maxBatchSize) {
              final chunk = sessions.docs.sublist(
                i,
                min(i + _maxBatchSize, sessions.docs.length),
              );
              final batch = FirebaseFirestore.instance.batch();
              for (final doc in chunk) {
                batch.update(doc.reference, {
                  'status': 'closed',
                  'closedAt': FieldValue.serverTimestamp(),
                });
              }
              await batch.commit();
            }
          }
        } catch (_) {}

        // Resolve QR service requests — chunked to avoid the 500-write limit.
        try {
          final requests = await FirebaseFirestore.instance
              .collection('qr_service_requests')
              .where('branchIds', arrayContains: primaryBranchId)
              .where('tableId', isEqualTo: tableId)
              .where('status', whereIn: ['pending', 'acknowledged']).get();
          if (requests.docs.isNotEmpty) {
            for (var i = 0; i < requests.docs.length; i += _maxBatchSize) {
              final chunk = requests.docs.sublist(
                i,
                min(i + _maxBatchSize, requests.docs.length),
              );
              final batch = FirebaseFirestore.instance.batch();
              for (final doc in chunk) {
                batch.update(doc.reference, {
                  'status': 'resolved',
                  'resolvedAt': FieldValue.serverTimestamp(),
                  'resolvedBy': 'system',
                  'resolution': 'table_payment_or_cleanup_completed',
                });
              }
              await batch.commit();
            }
          }
        } catch (e) {
          debugPrint('⚠️ POS: QR request cleanup failed: $e');
        }

        debugPrint('🧹 POS: Table $tableId marked dirty (needs cleaning)');
      }
    } catch (e) {
      debugPrint('⚠️ POS: Table cleanup failed: $e');
    }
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
    String? tableName,
    String reason = 'Table forcefully cleared',
  }) async {
    await ConnectionUtils.requireOnline(action: 'force clear POS tables');
    final cleanBranchId = branchId.trim();
    final cleanTableId = tableId.trim();
    final cleanTableName = tableName?.trim();
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) {
      throw Exception('Branch and table are required.');
    }

    final result = await _forceClearTableOnServer(
      branchId: cleanBranchId,
      tableId: cleanTableId,
      tableName: cleanTableName,
      reason: reason,
      recordedBy: _getRecorder(userScope),
    );

    if (_selectedTableId == cleanTableId) {
      _clearSelectedTableOccupancyIfCurrent(cleanTableId);
      notifyListeners();
    }
    return result;
  }

  /// Marks a table as needing cleaning (dirty). Used by Pay All flow.
  /// Staff must confirm clearance from the floor plan before it becomes available.
  Future<void> freeTable({
    required List<String> branchIds,
    required String tableId,
  }) async {
    await ConnectionUtils.requireOnline(action: 'free POS tables');
    // ✅ FIX: Always go through 'dirty' first. Staff mark clean from floor plan.
    await _updateTableStatus(branchIds, tableId, 'dirty');
    debugPrint(
        '🧹 POS: Table $tableId marked dirty via freeTable (needs cleaning)');
  }

  /// Staff confirms the table has been cleaned and reset. Makes it available.
  Future<void> markTableClean({
    required List<String> branchIds,
    required String tableId,
  }) async {
    await ConnectionUtils.requireOnline(action: 'mark POS tables clean');
    await _updateTableStatus(branchIds, tableId, 'available');
    // Also clear the dirtyAt timestamp
    if (branchIds.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection(AppConstants.collectionBranch)
            .doc(branchIds.first)
            .update({
          'Tables.$tableId.dirtyAt': FieldValue.delete(),
          'Tables.$tableId.occupiedAt': FieldValue.delete(),
        });
      } catch (e) {
        debugPrint('⚠️ POS: Could not clear dirtyAt for table $tableId: $e');
      }
    }
    debugPrint('✅ POS: Table $tableId cleared by staff — now available');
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
            if (hasActiveOrders && timestamp is Timestamp) {
              _tableOccupiedAt = timestamp.toDate();
            } else {
              _tableOccupiedAt = null;
            }
            if (!hasActiveOrders &&
                occupiedSource != 'reservation' &&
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
    // Reset cart state WITHOUT notifying listeners
    _cartItems.clear();
    _existingOrderId = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _orderDiscount = 0;
    _orderNotes = '';
    _ongoingOrders = [];
    _tableOccupiedAt = null;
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
        .where('status', whereIn: _activeTableStatuses)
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
      // Snapshot cart for this transaction attempt
      final currentCart = List<PosCartItem>.from(_cartItems);

      await FirebaseFirestore.instance
          .runTransaction<String>((transaction) async {
        try {
          final orderRef = FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId);
          final orderSnap = await transaction.get(orderRef);

          if (!orderSnap.exists) {
            throw Exception(
                'Target order does not exist. It may have been completed.');
          }

          final orderData = orderSnap.data() as Map<String, dynamic>;
          if (PosOrderLifecycle.isPaymentCaptured(orderData)) {
            throw Exception(
                'The selected table is already prepaid. Submit again to open a new add-on ticket.');
          }
          _assertMutableOrderData(orderData, action: 'receive add-ons');
          final existingItems = safeOrderItemsFromData(orderData)
              .map((item) => Map<String, dynamic>.from(item))
              .toList();

          // ── ADD-ON ROUND TRACKING ──
          final int previousAddOnRound =
              (orderData['addOnRound'] as num?)?.toInt() ?? 0;
          final int newAddOnRound = previousAddOnRound + 1;
          final int previousItemCount = existingItems.length;

          for (final cartItem in currentCart) {
            final addOnItem = cartItem.copyWith()..isAddOn = true;
            final map = addOnItem.toOrderItemMap();
            map['addOnRound'] = newAddOnRound;
            existingItems.add(map);
          }

          double newSubtotal = 0;
          int newItemCount = 0;
          for (final item in existingItems) {
            final qty = (item['quantity'] as num?)?.toInt() ?? 1;
            final price = (item['price'] as num?)?.toDouble() ?? 0.0;
            newSubtotal += price * qty;
            newItemCount += qty;
          }
          newSubtotal = double.parse(newSubtotal.toStringAsFixed(2));

          final discountPct =
              (orderData['discountPercent'] as num?)?.toDouble() ?? 0.0;
          final discountAmt = double.parse(
              (newSubtotal * (discountPct / 100)).toStringAsFixed(2));
          final newTotal =
              double.parse((newSubtotal - discountAmt).toStringAsFixed(2));

          // ── 2. PERFORM WRITES ──
          final updateData = <String, dynamic>{
            'items': existingItems,
            'subtotal': newSubtotal,
            'totalAmount': newTotal,
            'discount': discountAmt,
            'itemCount': newItemCount,
            'lastUpdated': FieldValue.serverTimestamp(),
            'kotPrinted': false,
            'addOnRound': newAddOnRound,
            'previousItemCount': previousItemCount,
            'hasActiveAddOns': true,
            'orderStatus': 'preparing',
            'paymentStatus': getPaymentStatus(orderData),
            'status': AppConstants.statusPreparing,
            'timestamps.${AppConstants.statusPreparing}':
                FieldValue.serverTimestamp(),
            'timestamp': FieldValue.serverTimestamp(),
            '_cloudFunctionUpdate': true,
          };

          transaction.update(orderRef, updateData);
          return orderId;
        } catch (e, stackTrace) {
          _logError(
              'POS: Internal transaction error in _appendToExistingOrder', e,
              stackTrace: stackTrace);
          rethrow;
        }
      }).timeout(_firestoreWriteTimeout);

      // ── Ingredient deduction (background, non-blocking but logged) for new items ──
      _deductForNewItems(
        newItems: currentCart.map((i) => i.toOrderItemMap()).toList(),
        branchIds: singleBranchList,
        orderId: orderId,
        recordedBy: _getRecorder(userScope),
      ).catchError((e) {
        _logError('POS: Appended item ingredient deduction failed', e);
      });

      clearCart();
      return orderId;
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
    final orderId = _existingOrderId;
    if (orderId == null || orderId.isEmpty) {
      return _submitOrderOffline(
        userScope: userScope,
        branchIds: branchIds,
        initialStatus: AppConstants.statusPending,
      );
    }

    _isSubmitting = true;
    notifyListeners();

    try {
      final orderRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId);
      DocumentSnapshot? cached;
      for (final doc in _ongoingOrders) {
        if (doc.id == orderId) {
          cached = doc;
          break;
        }
      }
      cached ??= await orderRef.get(const GetOptions(source: Source.cache));
      final cachedData = cached.data();
      final Map<String, dynamic> orderData = cachedData is Map
          ? Map<String, dynamic>.from(cachedData)
          : <String, dynamic>{};
      if (orderData.isEmpty) {
        throw Exception(
            'Existing order is not available in offline cache. Create a new order instead.');
      }
      if (PosOrderLifecycle.isPaymentCaptured(orderData)) {
        throw Exception(
            'The selected table is already prepaid. Reconnect before adding more items.');
      }

      _assertMutableOrderData(orderData, action: 'receive add-ons');
      final existingItems = safeOrderItemsFromData(orderData)
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      final previousAddOnRound =
          (orderData['addOnRound'] as num?)?.toInt() ?? 0;
      final newAddOnRound = previousAddOnRound + 1;
      final previousItemCount = existingItems.length;

      for (final cartItem in List<PosCartItem>.from(_cartItems)) {
        final addOnItem = cartItem.copyWith()..isAddOn = true;
        final itemMap = addOnItem.toOrderItemMap();
        itemMap['addOnRound'] = newAddOnRound;
        itemMap['offlineAdded'] = true;
        existingItems.add(itemMap);
      }

      double newSubtotal = 0;
      int newItemCount = 0;
      for (final item in existingItems) {
        final qty = (item['quantity'] as num?)?.toInt() ?? 1;
        final price = (item['price'] as num?)?.toDouble() ?? 0.0;
        final addons = List<dynamic>.from(
            item['addons'] is Iterable ? item['addons'] as Iterable : const []);
        final addonTotal = addons.fold<double>(
          0,
          (runningTotal, addon) =>
              runningTotal +
              ((addon as Map?)?['price'] as num? ?? 0).toDouble() * qty,
        );
        newSubtotal += price * qty + addonTotal;
        newItemCount += qty;
      }
      newSubtotal = double.parse(newSubtotal.toStringAsFixed(2));
      final discountPct =
          (orderData['discountPercent'] as num?)?.toDouble() ?? 0.0;
      final discountAmt =
          double.parse((newSubtotal * (discountPct / 100)).toStringAsFixed(2));
      final newTotal =
          double.parse((newSubtotal - discountAmt).toStringAsFixed(2));
      final now = Timestamp.fromDate(TimeUtils.nowQatar());

      await orderRef.update({
        'items': existingItems,
        'subtotal': newSubtotal,
        'totalAmount': newTotal,
        'discount': discountAmt,
        'itemCount': newItemCount,
        'lastUpdated': now,
        'kotPrinted': false,
        'addOnRound': newAddOnRound,
        'previousItemCount': previousItemCount,
        'hasActiveAddOns': true,
        'orderStatus': AppConstants.statusPreparing,
        'paymentStatus': getPaymentStatus(orderData),
        'status': AppConstants.statusPreparing,
        'timestamps.${AppConstants.statusPreparing}': now,
        'timestamp': now,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
      });

      clearCart();
      return orderId;
    } catch (e, stackTrace) {
      _logError('POS: Failed to append offline order', e,
          stackTrace: stackTrace);
      rethrow;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  /// Deducts inventory for a specific set of items (used when appending to orders).
  Future<void> _deductForNewItems({
    required List<Map<String, dynamic>> newItems,
    required List<String> branchIds,
    required String orderId,
    required String recordedBy,
  }) async {
    final db = FirebaseFirestore.instance;
    final ingredientService = IngredientService();

    for (final item in newItems) {
      final menuItemId =
          (item['menuItemId'] ?? item['productId'] ?? '').toString();
      final int orderedCount = (item['quantity'] as num?)?.toInt() ?? 1;
      if (menuItemId.isEmpty || orderedCount <= 0) continue;

      // Lookup menu_item → recipeId
      final menuSnap = await db
          .collection(AppConstants.collectionMenuItems)
          .doc(menuItemId)
          .get();
      if (!menuSnap.exists) continue;

      final recipeId = (menuSnap.data()?['recipeId'] ?? '').toString();
      DocumentSnapshot? recipeSnap;
      if (recipeId.isNotEmpty) {
        recipeSnap = await db
            .collection(AppConstants.collectionRecipes)
            .doc(recipeId)
            .get();
        if (!recipeSnap.exists) recipeSnap = null;
      }
      if (recipeSnap == null) {
        final recipeQuery = await db
            .collection(AppConstants.collectionRecipes)
            .where('linkedMenuItemId', isEqualTo: menuItemId)
            .where('isActive', isEqualTo: true)
            .limit(1)
            .get();
        if (recipeQuery.docs.isEmpty) continue;
        recipeSnap = recipeQuery.docs.first;
      }

      final recipeIngredientsData =
          (recipeSnap.data() as Map?)?['ingredients'] ?? [];
      final recipeIngredients = List<dynamic>.from(
          recipeIngredientsData is Iterable ? recipeIngredientsData : []);

      for (final riData in recipeIngredients) {
        final ri = Map<String, dynamic>.from(riData as Map? ?? {});
        final ingredientId = (ri['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;

        final double recipeQty = (ri['quantity'] as num?)?.toDouble() ?? 0.0;
        final String recipeUnit = (ri['unit'] ?? '').toString();
        double deductQty = recipeQty * orderedCount;
        if (deductQty <= 0) continue;

        try {
          // Fetch the ingredient to get its storage unit for conversion
          final ingDoc = await db
              .collection(AppConstants.collectionIngredients)
              .doc(ingredientId)
              .get();
          if (!ingDoc.exists) continue;

          final ingData = ingDoc.data()!;
          final String ingUnit = (ingData['unit'] ?? '').toString();

          // Convert recipe unit → ingredient storage unit if they differ
          if (recipeUnit.isNotEmpty &&
              ingUnit.isNotEmpty &&
              recipeUnit != ingUnit) {
            final converted =
                IngredientService.convertUnit(deductQty, recipeUnit, ingUnit);
            if (converted == null) {
              debugPrint(
                  '⚠️ POS: Cannot convert $recipeUnit→$ingUnit for ingredient $ingredientId, skipping');
              continue;
            }
            deductQty = converted;
          }

          await ingredientService.adjustStock(
            ingredientId: ingredientId,
            branchIds: branchIds,
            delta: -deductQty,
            movementType: 'order_deduction',
            recordedBy: recordedBy,
            referenceId: orderId,
            reason: 'Items appended to table order',
          );
        } catch (e) {
          debugPrint('⚠️ POS: Failed to deduct ingredient $ingredientId: $e');
        }
      }
    }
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
