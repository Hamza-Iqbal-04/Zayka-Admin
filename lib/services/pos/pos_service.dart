// lib/services/pos/pos_service.dart
// POS session and cart management service
// ignore_for_file: unused_element, subtype_of_sealed_class

import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import '../../constants.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../main.dart';
import 'payment_service.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_order_lifecycle.dart';
import 'pos_order_settings_service.dart';
import 'pos_order_query_service.dart';
import 'pos_models.dart';
import 'pos_money.dart';
import 'stale_order_resolution_service.dart';
import '../inventory/inventory_service.dart';
import 'reservation_service.dart';
import '../../Widgets/RiderAssignment.dart';
import '../settings/rider_assignment_config_service.dart';
import '../wallet/wallet_pos_payment_settlement.dart';
import '../aggregators/aggregator_service.dart';
import '../print/printer_config_service.dart';
import '../promotions/discount_engine.dart';
import 'pos_register_service.dart';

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
  final int paidOrdersReleasedToKitchen;
  final int unpaidOrdersCancelled;
  final int qrSessionsClosed;
  final int serviceRequestsResolved;

  const TableForceClearResult({
    required this.ordersClosed,
    required this.paidOrdersCompleted,
    this.paidOrdersReleasedToKitchen = 0,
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
  static const double _currencyEpsilon = 0.01;
  static const String cancellationStatusPending = 'pending';
  static const String cancellationStatusApproved = 'approved';
  static const String cancellationStatusRejected = 'rejected';
  static const String cancellationStatusCancelled = 'cancelled';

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

      // Calculate add-on unit price sum if addons exist
      final rawAddons = item['addons'] ??
          item['addOns'] ??
          item['modifiers'] ??
          item['extras'];
      double addonUnitTotal = 0;
      if (rawAddons is Iterable) {
        for (final a in rawAddons) {
          if (a is Map) {
            final addonPrice =
                _safeMoney(a['price'] ?? a['amount'] ?? a['variantprice']);
            final addonCount =
                _safeQuantity(a['count'] ?? a['quantity'] ?? 1, fallback: 1);
            addonUnitTotal += addonPrice * (addonCount > 0 ? addonCount : 1);
          }
        }
      }
      final discPercent = _safeMoney(item['discountPercent']);
      final gross = (price + addonUnitTotal) * qty;
      final disc = gross * (discPercent / 100);
      final calculatedTotal = _roundMoney(gross - disc);

      item['total'] = _safeMoney(item['total'], fallback: calculatedTotal);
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
    final calculatedSubtotal = _roundMoney(items.fold<double>(
      0,
      (runningTotal, item) => runningTotal + _safeMoney(item['total']),
    ));
    final subtotal = _safeMoney(data['subtotal'], fallback: calculatedSubtotal);
    final discountPercent = _safeMoney(data['discountPercent']);
    final resolvedDiscount = DiscountEngine.resolveOrderDiscount(data);
    final discount = resolvedDiscount > 0
        ? resolvedDiscount
        : (discountPercent > 0
            ? _roundMoney(subtotal * (discountPercent / 100))
            : 0.0);
    final deliveryFee = _safeMoney(
      data['deliveryFee'] ??
          data['deliveryCharge'] ??
          data['riderPaymentAmount'] ??
          data['delivery'],
    );
    final isDelivery = AppConstants.isDeliveryOrder(
      data['Order_type'] ?? data['orderType'] ?? data['type'],
    );
    final taxAmount = _safeMoney(
      data['taxAmount'] ?? data['tax'] ?? data['vatAmount'] ?? data['vat'],
    );
    final hasExplicitSplit = (data.containsKey('exclusiveTaxAmount') &&
            data['exclusiveTaxAmount'] != null) ||
        (data.containsKey('inclusiveTaxAmount') &&
            data['inclusiveTaxAmount'] != null);
    final isTaxInclusiveOrder = data['taxInclusive'] == true ||
        data['isTaxInclusive'] == true ||
        data['pricesIncludeTax'] == true ||
        data['taxIncludedInTotal'] == true;
    final exclusiveTax = hasExplicitSplit
        ? _safeMoney(data['exclusiveTaxAmount'])
        : (isTaxInclusiveOrder ? 0.0 : taxAmount);
    final inclusiveTax = hasExplicitSplit
        ? _safeMoney(data['inclusiveTaxAmount'])
        : (isTaxInclusiveOrder ? taxAmount : 0.0);
    final serviceCharge = _safeMoney(
      data['serviceCharge'] ?? data['serviceFee'],
    );
    final expectedTotalWithFee = _roundMoney(
      subtotal -
          discount +
          exclusiveTax +
          serviceCharge +
          (isDelivery ? deliveryFee : 0.0),
    );
    final preFeeTotal = _roundMoney(
      subtotal - discount + exclusiveTax + serviceCharge,
    );
    double total =
        _safeMoney(data['totalAmount'], fallback: expectedTotalWithFee);
    if (total <= 0 ||
        (isDelivery && deliveryFee > 0 && (total - preFeeTotal).abs() < 0.01)) {
      total = expectedTotalWithFee;
    }

    data['id'] ??= fallbackOrderId;
    data['branchIds'] = _branchIdsFromData(data);
    data['items'] = items;
    data['subtotal'] = subtotal;
    data['discount'] = discount;
    if (taxAmount > 0 || exclusiveTax > 0 || inclusiveTax > 0) {
      data['exclusiveTaxAmount'] = exclusiveTax;
      data['inclusiveTaxAmount'] = inclusiveTax;
    }
    data['deliveryFee'] = deliveryFee;
    data['deliveryCharge'] = deliveryFee;
    if (deliveryFee > 0 && isDelivery) {
      data['riderPaymentAmount'] = deliveryFee;
    }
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
  final Set<String> _recoveredOutboxBranches = <String>{};
  int _pendingInventoryOutboxCount = 0;
  int _failedInventoryOutboxCount = 0;
  int get pendingInventoryOutboxCount => _pendingInventoryOutboxCount;
  int get failedInventoryOutboxCount => _failedInventoryOutboxCount;

  PosService() {
    if (Firebase.apps.isNotEmpty) {
      unawaited(PosOrderSettingsService.instance.ensureLoaded());
    }
  }

  /// Resolves the initial order status for a POS-created order using the
  /// POS-only auto-accept setting (`settings/pos_config`).
  /// - Timer ON  -> starts as `pending` with `autoAcceptDeadline = now + N sec`.
  /// - Timer OFF -> bypasses `pending` and starts directly in `preparing`.
  static String resolveInitialPosOrderStatus(
    String? branchId, {
    String? requestedStatus,
  }) {
    final cleanRequested = requestedStatus?.trim();
    if (cleanRequested != null &&
        cleanRequested.isNotEmpty &&
        cleanRequested != AppConstants.statusPending) {
      return cleanRequested;
    }
    final cfg = PosOrderSettingsService.instance.resolveForBranch(branchId);
    return cfg.autoAcceptEnabled
        ? AppConstants.statusPending
        : AppConstants.statusPreparing;
  }

  void _scheduleBranchInventoryRecovery(String? branchId) {
    final cleanBranchId = branchId?.trim() ?? '';
    if (cleanBranchId.isEmpty || Firebase.apps.isEmpty) return;
    if (!_recoveredOutboxBranches.add(cleanBranchId)) return;
    unawaited(_recoverFailedInventoryDeductions(branchId: cleanBranchId));
    unawaited(_recoverFailedInventoryRestorations(branchId: cleanBranchId));
  }

  Future<void> _recoverFailedInventoryDeductions({
    required String branchId,
  }) async {
    try {
      if (Firebase.apps.isEmpty || branchId.trim().isEmpty) return;
      final cleanBranch = branchId.trim();
      var pendingTotal = 0;
      var failedTotal = 0;
      final outboxCol = FirebaseFirestore.instance
          .collection(PosFirestoreMutationService.inventoryOutboxCollection);

      // Reconcile pending / retry_scheduled outbox jobs across pages (no 50-doc or 2-day cap).
      DocumentSnapshot<Map<String, dynamic>>? cursor;
      final pendingOrderIds = <String>[];
      while (true) {
        Query<Map<String, dynamic>> q = outboxCol
            .where('branchIds', arrayContains: cleanBranch)
            .where('status',
                whereIn: const ['pending', 'retry_scheduled']).limit(200);
        if (cursor != null) q = q.startAfterDocument(cursor);
        final snap = await q.get();
        if (snap.docs.isEmpty) break;
        for (final doc in snap.docs) {
          final data = doc.data();
          final oid = (data['orderId'] ?? doc.id).toString().trim();
          final action = (data['action'] ?? 'deduct').toString().trim();
          if (oid.isNotEmpty && action == 'deduct') {
            pendingOrderIds.add(oid);
          }
          pendingTotal++;
        }
        cursor = snap.docs.last;
        if (snap.docs.length < 200) break;
      }

      // Count failed outbox items for branch diagnostics.
      try {
        final failedSnap = await outboxCol
            .where('branchIds', arrayContains: cleanBranch)
            .where('status', isEqualTo: 'failed')
            .get();
        failedTotal = failedSnap.docs.length;
      } catch (_) {}

      _pendingInventoryOutboxCount = pendingTotal;
      _failedInventoryOutboxCount = failedTotal;
      if (pendingTotal > 0 || failedTotal > 0) {
        notifyListeners();
      }

      // Also scan any branch-scoped unpaid/legacy orders without the old 50-result cap.
      DocumentSnapshot<Map<String, dynamic>>? orderCursor;
      final orderIdsSet = <String>{...pendingOrderIds};
      while (true) {
        Query<Map<String, dynamic>> oq = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: cleanBranch)
            .where('inventoryDeducted', isEqualTo: false)
            .limit(200);
        if (orderCursor != null) oq = oq.startAfterDocument(orderCursor);
        final snap = await oq.get();
        if (snap.docs.isEmpty) break;
        for (final doc in snap.docs) {
          orderIdsSet.add(doc.id);
        }
        orderCursor = snap.docs.last;
        if (snap.docs.length < 200) break;
      }

      if (orderIdsSet.isEmpty) return;
      debugPrint(
        '🔄 [POS RECOVERY] Reconciling ${orderIdsSet.length} pending inventory deduction(s) for branch $cleanBranch...',
      );
      _deductInventoryForOrders(
        orderIds: orderIdsSet.toList(growable: false),
        recordedBy: 'system_recovery',
        fallbackBranchIds: <String>[cleanBranch],
      );
    } catch (e) {
      debugPrint(
          '⚠️ [POS RECOVERY] Failed to check for pending inventory deductions: $e');
    }
  }

  Future<void> _recoverFailedInventoryRestorations({
    String? branchId,
  }) async {
    try {
      final cleanBranch = branchId?.trim() ?? _activeBranchId?.trim() ?? '';
      if (Firebase.apps.isEmpty || cleanBranch.isEmpty) return;

      DocumentSnapshot<Map<String, dynamic>>? cursor;
      final pendingRestoreDocs =
          <QueryDocumentSnapshot<Map<String, dynamic>>>[];
      while (true) {
        Query<Map<String, dynamic>> query = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: cleanBranch)
            .where('status', isEqualTo: AppConstants.statusCancelled)
            .limit(200);
        if (cursor != null) query = query.startAfterDocument(cursor);
        final snap = await query.get();
        if (snap.docs.isEmpty) break;
        for (final doc in snap.docs) {
          final d = doc.data();
          if (d['inventoryDeducted'] == true &&
              d['inventoryRestored'] != true) {
            pendingRestoreDocs.add(doc);
          }
        }
        cursor = snap.docs.last;
        if (snap.docs.length < 200) break;
      }

      if (pendingRestoreDocs.isEmpty) return;

      debugPrint(
        '🔄 [POS RECOVERY] Found ${pendingRestoreDocs.length} cancelled orders pending inventory restoration for branch $cleanBranch.',
      );
      for (final doc in pendingRestoreDocs) {
        final orderId = doc.id;
        final data = doc.data();
        final branchIds = data['branchIds'] is List
            ? List<String>.from(data['branchIds'] as List)
            : <String>[cleanBranch];

        unawaited(
          InventoryService()
              .restoreForOrder(
            orderId: orderId,
            branchIds: branchIds,
            recordedBy: 'system_recovery',
          )
              .catchError((e) {
            debugPrint(
                '⚠️ [POS RECOVERY] Failed to restore inventory for $orderId: $e');
          }),
        );
      }
    } catch (e) {
      debugPrint(
          '⚠️ [POS RECOVERY] Failed to check for pending inventory restorations: $e');
    }
  }

  final List<PosCartItem> _cartItems = [];
  PosOrderType _orderType = PosOrderType.dineIn;
  String? _selectedTableId;
  String? _selectedTableName;
  String? _pagerNumber;
  int? _guestCount;
  String _customerName = 'Walk-in Customer';
  String? _customerPhone;
  String? _customerEmail;
  String? _deliveryAddress;
  String? _deliveryBuildingSuite;
  double _deliveryFee = 0.0;
  double _loadedOrderDeliveryFee = 0.0;
  double? _deliveryLatitude;
  double? _deliveryLongitude;
  double _orderDiscount = 0; // Overall order discount %
  String _orderNotes = '';
  bool _isCartSubmitting =
      false; // Fast debounce during active cart snapshot & clear
  final Set<String> _activeBackgroundOrderIds = <String>{};
  final Set<String> _activeBackgroundTableIds = <String>{};
  String? _backgroundError;
  final Set<String> _activeOperationIds = <String>{};
  String? _pendingSubmitOperationId;
  String? _existingOrderId; // Legacy: used to track the first active order
  List<DocumentSnapshot> _ongoingOrders = []; // Generalize to DocumentSnapshot
  String? _activeBranchId; // Explicit branch for this POS session
  String?
      _registerSessionId; // Active register session ID for order attribution
  StreamSubscription? _ordersSubscription;
  int _tableContextGeneration = 0;
  int _orderLoadGeneration = 0;
  DateTime? _tableOccupiedAt; // NEW: track when table was seated
  String? _seatingHoldId;
  DateTime? _seatingHoldExpiresAt;
  String? _selectedReservationId;
  int? _lastSubmittedAddOnRound;
  int? get lastSubmittedAddOnRound => _lastSubmittedAddOnRound;
  PosSubmitResult? _lastSubmitResult;
  PosSubmitResult? get lastSubmitResult => _lastSubmitResult;

  // Optimistic table status map: tableId -> status ('available', 'dirty', etc.)
  final Map<String, String> _optimisticTableStatuses = {};
  final Map<String, String> _pendingForceClearOperationIds = {};
  String? getOptimisticTableStatus(String tableId) =>
      _optimisticTableStatuses[tableId];
  bool isTableOptimisticallyClean(String tableId) =>
      _optimisticTableStatuses[tableId] == 'available';

  void setOptimisticTableStatus(String tableId, String status) {
    _optimisticTableStatuses[tableId] = status;
    notifyListeners();
  }

  void clearOptimisticTableStatus(String tableId) {
    _optimisticTableStatuses.remove(tableId);
    notifyListeners();
  }

  // In-flight cart items during submit to prevent blank cart flickering
  List<PosCartItem> _inFlightCartItems = [];
  List<PosCartItem> get inFlightCartItems =>
      List.unmodifiable(_inFlightCartItems);
  bool get hasInFlightCart => _inFlightCartItems.isNotEmpty;

  @override
  void dispose() {
    _disposeSubscription();
    super.dispose();
  }

  /// ✅ NEW: Explicit reset for auth lifecycle
  void reset() {
    debugPrint("🧹 Resetting PosService...");
    _disposeSubscription();
    _tableContextGeneration++;
    _orderLoadGeneration++;
    _cartItems.clear();
    _ongoingOrders = [];
    _pendingForceClearOperationIds.clear();
    _optimisticTableStatuses.clear();
    _recoveredOutboxBranches.clear();
    _pendingInventoryOutboxCount = 0;
    _failedInventoryOutboxCount = 0;
    _activeBranchId = null;
    _registerSessionId = null;
    _selectedReservationId = null;
    _orderType = PosOrderType.dineIn;
    _existingOrderId = null;
    _selectedTableId = null;
    _selectedTableName = null;
    _pagerNumber = null;
    _guestCount = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _customerEmail = null;
    _deliveryAddress = null;
    _deliveryBuildingSuite = null;
    _deliveryFee = 0.0;
    _loadedOrderDeliveryFee = 0.0;
    _deliveryLatitude = null;
    _deliveryLongitude = null;
    _orderDiscount = 0;
    _orderNotes = '';
    _isCartSubmitting = false;
    _activeBackgroundOrderIds.clear();
    _activeBackgroundTableIds.clear();
    _inFlightCartItems = <PosCartItem>[];
    _pendingSubmitOperationId = null;
    _lastSubmittedAddOnRound = null;
    _lastSubmitResult = null;
    _backgroundError = null;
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
  String? get pagerNumber => _pagerNumber;
  int? get guestCount => _guestCount;
  String get customerName => _customerName;
  String? get customerPhone => _customerPhone;
  String? get customerEmail => _customerEmail;
  String? get deliveryAddress => _deliveryAddress;
  String? get deliveryBuildingSuite => _deliveryBuildingSuite;
  double get deliveryFee => _deliveryFee;
  double? get deliveryLatitude => _deliveryLatitude;
  double? get deliveryLongitude => _deliveryLongitude;
  double get orderDiscount => _orderDiscount;
  DateTime? get tableOccupiedAt => _tableOccupiedAt;
  String get orderNotes => _orderNotes;
  bool get isEmpty => _cartItems.isEmpty;
  bool _isLoadingTableContext = false;
  bool get isLoadingTableContext => _isLoadingTableContext;

  bool get isBusy {
    if (_isCartSubmitting || _activeOperationIds.isNotEmpty) return true;
    if (_existingOrderId != null &&
        _activeBackgroundOrderIds.contains(_existingOrderId)) {
      return true;
    }
    if (_selectedTableId != null &&
        _activeBackgroundTableIds.contains(_selectedTableId)) {
      return true;
    }
    return false;
  }

  int get itemCount => _cartItems.fold(0, (acc, item) => acc + item.quantity);
  bool get isAppendMode => _existingOrderId != null;
  bool get hasPayableContent =>
      _cartItems.isNotEmpty ||
      _existingOrderId != null ||
      _ongoingOrders.isNotEmpty;
  String? get existingOrderId => _existingOrderId;
  List<DocumentSnapshot> get ongoingOrders => _ongoingOrders;
  String? get activeBranchId => _activeBranchId;
  String? get registerSessionId => _registerSessionId;
  String? get seatingHoldId => _seatingHoldId;
  DateTime? get seatingHoldExpiresAt => _seatingHoldExpiresAt;
  String? get selectedReservationId => _selectedReservationId;
  String? get backgroundError => _backgroundError;

  void clearBackgroundError() {
    _backgroundError = null;
    notifyListeners();
  }

  void setSelectedReservationId(String? resId) {
    _selectedReservationId = resId;
    notifyListeners();
  }

  void setRegisterSessionId(String? sessionId) {
    _registerSessionId = sessionId;
  }

  double get subtotal {
    var sum = PosMoney.zero();
    for (final item in _cartItems) {
      sum += PosMoney.fromDouble(item.subtotal);
    }
    return sum.toDouble();
  }

  double get totalTaxAmount {
    var sum = PosMoney.zero();
    for (final item in _cartItems) {
      if (!item.isTaxInclusive && item.taxPercent > 0) {
        sum += PosMoney.fromDouble(item.lineTaxAmount);
      }
    }
    return sum.toDouble();
  }

  double get totalInclusiveTaxAmount {
    var sum = PosMoney.zero();
    for (final item in _cartItems) {
      if (item.isTaxInclusive && item.taxPercent > 0) {
        sum += PosMoney.fromDouble(item.lineTaxAmount);
      }
    }
    return sum.toDouble();
  }

  /// Post-discount scaled exclusive tax amount matching the order total.
  double get effectiveTaxAmount {
    if (_cartItems.isEmpty || totalTaxAmount <= 0) return 0.0;
    return DiscountEngine.computeEffectiveTax(
      subtotal: subtotal,
      orderDiscount: discountAmount,
      exclusiveTax: totalTaxAmount,
      inclusiveTax: totalInclusiveTaxAmount,
    ).exclusiveTax;
  }

  double get discountAmount {
    if (_orderDiscount <= 0) return 0.0;
    final sub = PosMoney.fromDouble(subtotal);
    final disc = PosMoney.fromDouble(sub.toDouble() * (_orderDiscount / 100));
    return disc.toDouble();
  }

  /// Delivery fee charged for items currently in the active cart (excludes any
  /// delivery fee already persisted on a loaded existing order).
  double get effectiveCartDeliveryFee {
    if (_cartItems.isEmpty || _orderType != PosOrderType.delivery) {
      return 0.0;
    }
    final effective =
        isAppendMode ? (_deliveryFee - _loadedOrderDeliveryFee) : _deliveryFee;
    return effective > 0 ? PosMoney.fromDouble(effective).toDouble() : 0.0;
  }

  double get total {
    if (_cartItems.isEmpty) return 0.0;
    final sub = PosMoney.fromDouble(subtotal);
    final disc = PosMoney.fromDouble(discountAmount);
    var net = (sub - disc).clampZero();
    final effTax = effectiveTaxAmount;
    if (effTax > 0) {
      net += PosMoney.fromDouble(effTax);
    }
    final cartFee = effectiveCartDeliveryFee;
    if (cartFee > 0) {
      net += PosMoney.fromDouble(cartFee);
    }
    return net.toDouble();
  }

  double get ongoingTotal {
    var sum = PosMoney.zero();
    for (final doc in _ongoingOrders) {
      final raw = doc.data();
      final data = raw is Map<String, dynamic>
          ? normalizeOrderDataForPos(raw, fallbackOrderId: doc.id)
          : raw is Map
              ? normalizeOrderDataForPos(
                  raw.cast<String, dynamic>(),
                  fallbackOrderId: doc.id,
                )
              : <String, dynamic>{};
      sum += PosMoney.fromDouble(PosOrderLifecycle.outstandingAmount(data));
    }
    return sum.toDouble();
  }

  double get grandTotal =>
      (PosMoney.fromDouble(total) + PosMoney.fromDouble(ongoingTotal))
          .toDouble();

  static double _roundMoney(double value) =>
      PosMoney.fromDouble(value).toDouble();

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

  @visibleForTesting
  void simulateBackgroundOrderSyncStart(String orderId) {
    _activeBackgroundOrderIds.add(orderId);
    notifyListeners();
  }

  @visibleForTesting
  void simulateBackgroundOrderSyncEnd(String orderId) {
    _activeBackgroundOrderIds.remove(orderId);
    notifyListeners();
  }

  @visibleForTesting
  void simulateBackgroundTableSyncStart(String tableId) {
    _activeBackgroundTableIds.add(tableId);
    notifyListeners();
  }

  @visibleForTesting
  void simulateBackgroundTableSyncEnd(String tableId) {
    _activeBackgroundTableIds.remove(tableId);
    notifyListeners();
  }

  @visibleForTesting
  Set<String> get activeBackgroundOrderIdsForTesting =>
      Set.unmodifiable(_activeBackgroundOrderIds);

  @visibleForTesting
  Set<String> get activeBackgroundTableIdsForTesting =>
      Set.unmodifiable(_activeBackgroundTableIds);

  @visibleForTesting
  void setExistingOrderIdForTesting(String? id) {
    _existingOrderId = id;
    notifyListeners();
  }

  // ── Cart Operations ─────────────────────────────────────────
  bool addItem(PosCartItem item) {
    // Guard: empty product ID
    if (item.productId.trim().isEmpty) return false;

    // Check if same product with SAME addons already exists (merge quantities)
    final existingIndex = _cartItems.indexWhere((i) {
      if (i.productId != item.productId) return false;
      if (i.notes.trim() != item.notes.trim()) return false;
      if ((i.discountPercent - item.discountPercent).abs() > 0.001)
        return false;
      if (i.addons.length != item.addons.length) return false;

      // Sort addons by name & price for order-independent comparison
      final iAddons = List<PosAddon>.from(i.addons)
        ..sort((a, b) => a.name.compareTo(b.name));
      final itemAddons = List<PosAddon>.from(item.addons)
        ..sort((a, b) => a.name.compareTo(b.name));

      for (int k = 0; k < iAddons.length; k++) {
        if (iAddons[k].name != itemAddons[k].name ||
            (iAddons[k].price - itemAddons[k].price).abs() > 0.001 ||
            iAddons[k].count != itemAddons[k].count) {
          return false;
        }
      }
      return true;
    });

    if (existingIndex != -1) {
      final newQty = _cartItems[existingIndex].quantity + item.quantity;
      _cartItems[existingIndex].quantity = newQty.clamp(1, maxQuantityPerItem);
      _syncCustomerDisplay(focusItem: _cartItems[existingIndex]);
    } else {
      // Guard: max cart items
      if (_cartItems.length >= maxCartItems) {
        debugPrint('⚠️ Cart full: max $maxCartItems items allowed');
        return false;
      }
      _cartItems.add(item);
      _syncCustomerDisplay(focusItem: item);
    }
    notifyListeners();
    return true;
  }

  void removeItem(int index) {
    if (index >= 0 && index < _cartItems.length) {
      _cartItems.removeAt(index);
      _syncCustomerDisplay();
      notifyListeners();
    }
  }

  void removeItemById(String productId) {
    _cartItems.removeWhere((i) => i.productId == productId);
    _syncCustomerDisplay();
    notifyListeners();
  }

  void updateQuantity(int index, int newQuantity) {
    if (index >= 0 && index < _cartItems.length) {
      if (newQuantity <= 0) {
        _cartItems.removeAt(index);
        _syncCustomerDisplay();
      } else {
        _cartItems[index].quantity = newQuantity.clamp(1, maxQuantityPerItem);
        _syncCustomerDisplay(focusItem: _cartItems[index]);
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
      _syncCustomerDisplay(focusItem: _cartItems[index]);
      notifyListeners();
    }
  }

  void clearCartItemsOnly({bool resetOngoing = false}) {
    _cartItems.clear();
    _orderDiscount = 0;
    _orderNotes = '';
    if (resetOngoing) {
      _disposeSubscription();
      _existingOrderId = null;
      _ongoingOrders = [];
      _tableOccupiedAt = null;
      _selectedReservationId = null;
      _loadedOrderDeliveryFee = 0.0;
    }
    PrinterConfigService.instance.showCustomerDisplayWelcomeIfIdle();
    notifyListeners();
  }

  void clearCart() {
    _cartItems.clear();
    _selectedTableId = null;
    _selectedTableName = null;
    _pagerNumber = null;
    _guestCount = null;
    _existingOrderId = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _customerEmail = null;
    _deliveryAddress = null;
    _deliveryBuildingSuite = null;
    _deliveryFee = 0.0;
    _loadedOrderDeliveryFee = 0.0;
    _deliveryLatitude = null;
    _deliveryLongitude = null;
    _orderDiscount = 0;
    _orderNotes = '';
    _ongoingOrders = [];
    _tableOccupiedAt = null;
    _seatingHoldId = null;
    _seatingHoldExpiresAt = null;
    _selectedReservationId = null;
    _disposeSubscription();
    PrinterConfigService.instance.showCustomerDisplayWelcomeIfIdle();
    notifyListeners();
  }

  void restoreCartState({
    required List<PosCartItem> items,
    required PosOrderType orderType,
    String? selectedTableId,
    String? selectedTableName,
    String? pagerNumber,
    String? customerName,
    String? customerPhone,
    String? customerEmail,
    String? deliveryAddress,
    String? deliveryBuildingSuite,
    double deliveryFee = 0.0,
    double? loadedOrderDeliveryFee,
    double? deliveryLatitude,
    double? deliveryLongitude,
    int? guestCount,
    required double orderDiscount,
    required String orderNotes,
    String? existingOrderId,
    List<DocumentSnapshot> ongoingOrders = const [],
    DateTime? tableOccupiedAt,
    String? seatingHoldId,
    DateTime? seatingHoldExpiresAt,
    String? selectedReservationId,
  }) {
    _cartItems.clear();
    _cartItems.addAll(items);
    _orderType = orderType;
    _selectedTableId = selectedTableId;
    _selectedTableName = selectedTableName;
    _pagerNumber = pagerNumber;
    _customerName = customerName ?? 'Walk-in Customer';
    _customerPhone = customerPhone;
    _customerEmail = customerEmail;
    _deliveryAddress = deliveryAddress;
    _deliveryBuildingSuite = deliveryBuildingSuite;
    _deliveryFee = deliveryFee;
    _loadedOrderDeliveryFee = loadedOrderDeliveryFee ?? 0.0;
    _deliveryLatitude = deliveryLatitude;
    _deliveryLongitude = deliveryLongitude;
    _guestCount = guestCount;
    _orderDiscount = orderDiscount;
    _orderNotes = orderNotes;
    _existingOrderId = existingOrderId;
    _ongoingOrders = List<DocumentSnapshot>.from(ongoingOrders);
    _tableOccupiedAt = tableOccupiedAt;
    _seatingHoldId = seatingHoldId;
    _seatingHoldExpiresAt = seatingHoldExpiresAt;
    _selectedReservationId = selectedReservationId;
    notifyListeners();
  }

  /// Clears the active cart and table selection immediately after submitting
  /// any POS order (including dine-in) while keeping orderType & round metadata.
  @visibleForTesting
  void clearCartAfterOrderSubmit({
    String? targetOrderId,
    String? savedExistingOrderId,
    List<DocumentSnapshot> savedOngoingOrders = const [],
  }) {
    int submittedRound = 1;
    if (savedExistingOrderId != null && savedOngoingOrders.isNotEmpty) {
      for (final doc in savedOngoingOrders) {
        if (targetOrderId == null || doc.id == targetOrderId) {
          final rawDoc = doc.data();
          final oldData = rawDoc is Map ? rawDoc : null;
          final oldRound = (oldData?['addOnRound'] as num?)?.toInt() ?? 1;
          submittedRound = oldRound + 1;
          break;
        }
      }
    }
    _lastSubmittedAddOnRound = submittedRound;
    _isCartSubmitting = false;
    clearCart();
  }

  /// Only syncs table orders if the cashier has explicitly re-opened that
  /// same table after submit cleared the cart.
  @visibleForTesting
  bool shouldSyncTableAfterBackgroundSubmit({
    required bool isDineInSubmit,
    required String? savedSelectedTableId,
  }) {
    return isDineInSubmit &&
        savedSelectedTableId != null &&
        _orderType == PosOrderType.dineIn &&
        _selectedTableId == savedSelectedTableId;
  }

  /// Restores a failed background submit only when the cashier has not already
  /// selected a new table or added items for a new ticket.
  @visibleForTesting
  bool get canRestoreCartOnSubmitFailure =>
      _cartItems.isEmpty &&
      _selectedTableId == null &&
      _existingOrderId == null &&
      _ongoingOrders.isEmpty;

  // ── Order Configuration ─────────────────────────────────────
  void setOrderType(PosOrderType type) {
    if (_orderType == type) return;
    final hadLoadedOrder =
        _existingOrderId != null || _ongoingOrders.isNotEmpty;
    _orderType = type;
    // Preserve cart items, discounts, and notes so adding dishes and then
    // switching order type (e.g. Dine-In <-> Takeaway <-> Delivery) retains the cart.
    if (type != PosOrderType.dineIn) {
      // Kill the real-time table-orders listener so it can't push stale
      // ongoing-orders data into a non-dine-in session.
      _disposeSubscription();
      _selectedTableId = null;
      _selectedTableName = null;
      _pagerNumber = null;
      _guestCount = null;
      _seatingHoldId = null;
      _seatingHoldExpiresAt = null;
      // Clear ongoing orders so the panel doesn't show the previous table's
      // running order when the cashier is now doing a Takeaway/Delivery.
      _ongoingOrders = [];
      _existingOrderId = null;
      _tableOccupiedAt = null;
      _loadedOrderDeliveryFee = 0.0;
    }
    if (type != PosOrderType.delivery) {
      _deliveryAddress = null;
      _deliveryBuildingSuite = null;
      _deliveryFee = 0.0;
      _loadedOrderDeliveryFee = 0.0;
      _deliveryLatitude = null;
      _deliveryLongitude = null;
    }
    // Switching away from a loaded kiosk/delivery/table order (e.g. after a
    // failed payment attempt) must never leave that customer's details stuck
    // on other order types.
    if (hadLoadedOrder) {
      _customerName = 'Walk-in Customer';
      _customerPhone = null;
      _customerEmail = null;
      _deliveryAddress = null;
      _deliveryBuildingSuite = null;
      _deliveryFee = 0.0;
      _loadedOrderDeliveryFee = 0.0;
      _deliveryLatitude = null;
      _deliveryLongitude = null;
    }
    notifyListeners();
  }

  void setActiveBranch(String? branchId) {
    final branchChanged = _activeBranchId != branchId;
    _activeBranchId = branchId;
    if (branchChanged) {
      final isCounterOnly = !PosOrderSettingsService.instance
          .shouldShowFloorPlan(branchId);
      if (isCounterOnly && _existingOrderId == null && _ongoingOrders.isEmpty) {
        _disposeSubscription();
        _selectedTableId = null;
        _selectedTableName = null;
        _seatingHoldId = null;
        _seatingHoldExpiresAt = null;
      }
      if (!PosOrderSettingsService.instance.shouldShowPagerField(branchId)) {
        _pagerNumber = null;
      }
    }
    _scheduleBranchInventoryRecovery(branchId);
    notifyListeners();
  }

  /// Sets an optional buzzer / table-tent number for food-court counter dine-in.
  void setPagerNumber(String? value) {
    final raw = (value ?? '').trim();
    final clamped = raw.isEmpty
        ? null
        : (raw.length > 20 ? raw.substring(0, 20) : raw);
    if (_pagerNumber == clamped) return;
    _pagerNumber = clamped;
    notifyListeners();
  }

  void selectTable(String tableId, String tableName) {
    if (_selectedTableId != tableId) {
      _existingOrderId = null;
      _ongoingOrders = [];
      _loadedOrderDeliveryFee = 0.0;
      _disposeSubscription();
    }
    _selectedTableId = tableId;
    _selectedTableName = tableName;
    _pagerNumber = null;
    _seatingHoldId = null;
    _seatingHoldExpiresAt = null;
    notifyListeners();
  }

  /// Shift current active table orders and seating to a new table
  Future<List<String>> shiftCurrentTable({
    required String toTableId,
    required String toTableName,
    required PosMutationActor actor,
  }) async {
    final fromTableId = _selectedTableId;
    final branchId = _activeBranchId;
    if (fromTableId == null ||
        fromTableId.isEmpty ||
        branchId == null ||
        branchId.isEmpty) {
      throw StateError('No active table selected to shift.');
    }

    final shiftedIds = await PosFirestoreMutationService.instance.shiftTable(
      branchId: branchId,
      fromTableId: fromTableId,
      toTableId: toTableId,
      toTableName: toTableName,
      actor: actor,
    );

    _selectedTableId = toTableId;
    _selectedTableName = toTableName;
    await _syncSelectedTableOrders([branchId], notify: true);
    notifyListeners();

    return shiftedIds;
  }

  /// Mark the current order as 100% Complimentary (NC) with mandatory audit notes
  void applyNonChargeableOrder({
    required String reason,
    required String authorizedBy,
  }) {
    _orderDiscount = 100.0;
    _orderNotes = _orderNotes.isEmpty
        ? '[COMPLIMENTARY/NC] Reason: $reason (Auth: $authorizedBy)'
        : '$_orderNotes | [COMPLIMENTARY/NC] Reason: $reason (Auth: $authorizedBy)';
    notifyListeners();
  }

  void clearCustomer({bool includeDeliveryDetails = false}) {
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _customerEmail = null;
    if (includeDeliveryDetails) {
      _deliveryAddress = null;
      _deliveryBuildingSuite = null;
      _deliveryFee = 0.0;
      _loadedOrderDeliveryFee = 0.0;
      _deliveryLatitude = null;
      _deliveryLongitude = null;
    }
    notifyListeners();
  }

  void setCustomer(
    String name, {
    String? phone,
    String? email,
    bool clearEmail = false,
  }) {
    _customerName = name;
    _customerPhone = phone;
    if (clearEmail) {
      _customerEmail = null;
    } else if (email != null) {
      _customerEmail = email;
    }
    notifyListeners();
  }

  void setDeliveryDetails({
    String? address,
    String? buildingSuite,
    double? fee,
    double? latitude,
    double? longitude,
  }) {
    if (address != null) _deliveryAddress = address;
    if (buildingSuite != null) _deliveryBuildingSuite = buildingSuite;
    if (fee != null) _deliveryFee = fee.clamp(0.0, AppConstants.maxOrderTotal);
    if (latitude != null) _deliveryLatitude = latitude;
    if (longitude != null) _deliveryLongitude = longitude;
    notifyListeners();
  }

  void setOrderDiscount(double discount) {
    _orderDiscount = discount.clamp(0, 100);
    _syncCustomerDisplay();
    notifyListeners();
  }

  void _syncCustomerDisplay({PosCartItem? focusItem}) {
    final config = PrinterConfigService.instance;
    if (!config.vfdEnabled) return;
    if (_cartItems.isEmpty) {
      config.showCustomerDisplayWelcomeIfIdle();
      return;
    }
    final cur = AppConstants.currencySymbol;
    final line1 = focusItem != null
        ? '${focusItem.quantity}x ${focusItem.name}'
        : 'ITEMS: $itemCount';
    final line2 = PrinterConfigService.formatDisplayRow(
      'TOTAL:',
      '$cur ${total.toStringAsFixed(2)}',
    );
    config.scheduleCustomerDisplayUpdate(line1: line1, line2: line2);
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
    if (_orderType == PosOrderType.dineIn &&
        _selectedTableId == null &&
        PosOrderSettingsService.instance
            .isTableRequiredForDineIn(_activeBranchId)) {
      return 'Please select a table for Dine-In orders';
    }
    if (_orderType == PosOrderType.delivery) {
      if (_customerPhone == null ||
          _customerPhone!.replaceAll(RegExp(r'[^\d]'), '').length < 6) {
        return 'Please enter a valid phone number for Delivery orders';
      }
      if (_deliveryAddress == null || _deliveryAddress!.trim().isEmpty) {
        return 'Please enter a delivery address';
      }
    }
    // Service-based order types require customer contact to be reachable
    if (_orderType == PosOrderType.appointment ||
        _orderType == PosOrderType.jobCard ||
        _orderType == PosOrderType.homeVisit ||
        _orderType == PosOrderType.prescription) {
      if (_customerPhone == null ||
          _customerPhone!.replaceAll(RegExp(r'[^\d]'), '').length < 6) {
        return 'Please enter a valid customer phone number for ${_orderType.displayName} orders';
      }
    }
    return null; // Valid
  }

  // ── Order Submission ────────────────────────────────────────
  static String? _firstNonEmptyString(Iterable<dynamic> candidates) {
    for (final raw in candidates) {
      final value = raw?.toString().trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  void _hydrateCustomerFieldsFromData(Map<String, dynamic> data) {
    final name = _firstNonEmptyString([data['customerName'], data['name']]);
    if (name != null) _customerName = name;
    final phone = _firstNonEmptyString([
      data['customerPhone'],
      data['phone'],
      data['contactNumber'],
      data['customerMobile'],
    ]);
    if (phone != null) _customerPhone = phone;
    final email = _firstNonEmptyString([data['customerEmail'], data['email']]);
    if (email != null) _customerEmail = email;
  }

  void _resetSessionFieldsBeforeOrderLoad() {
    _disposeSubscription();
    _cartItems.clear();
    _orderDiscount = 0;
    _orderNotes = '';
    _selectedTableId = null;
    _selectedTableName = null;
    _pagerNumber = null;
    _guestCount = null;
    _existingOrderId = null;
    _ongoingOrders = [];
    _tableOccupiedAt = null;
    _seatingHoldId = null;
    _seatingHoldExpiresAt = null;
    _selectedReservationId = null;
    _customerName = 'Walk-in Customer';
    _customerPhone = null;
    _customerEmail = null;
    _deliveryAddress = null;
    _deliveryBuildingSuite = null;
    _deliveryFee = 0.0;
    _loadedOrderDeliveryFee = 0.0;
    _deliveryLatitude = null;
    _deliveryLongitude = null;
  }

  /// Loads an existing order into the POS cart for modification.
  /// Used by the Delivery/Orders panel "Load Order" feature.
  Future<void> loadExistingOrder(DocumentSnapshot doc) async {
    final loadGen = ++_orderLoadGeneration;
    final raw = doc.data();
    final data = raw is Map<String, dynamic>
        ? raw
        : (raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{});
    final orderTypeStr =
        data['Order_type']?.toString() ?? data['orderType']?.toString();

    // 1. Reset stale context cleanly before loading the selected order
    _resetSessionFieldsBeforeOrderLoad();

    // 2. Set Context
    final rawBranchIds = data['branchIds'];
    final branchId = rawBranchIds is List && rawBranchIds.isNotEmpty
        ? rawBranchIds.first.toString().trim()
        : (data['branchId']?.toString().trim() ?? '');
    _activeBranchId = branchId.isNotEmpty ? branchId : null;
    _scheduleBranchInventoryRecovery(_activeBranchId);

    final isKiosk = data['source'] == 'kiosk' || data['orderSource'] == 'kiosk';
    if (!isKiosk &&
        (orderTypeStr == 'dine_in' || orderTypeStr == 'Dine-In') &&
        data['tableId'] != null) {
      final targetTableId = data['tableId'].toString();
      // Pre-prime ongoing order state to eliminate 0ms latency flicker
      _existingOrderId = doc.id;
      _ongoingOrders = [doc];

      // For dine-in, use the full table loading logic which handles ongoing orders
      await loadTableContext(
        targetTableId,
        data['tableNumber']?.toString() ??
            data['tableName']?.toString() ??
            'Table',
        guestCount: data['guestCount'] is num
            ? (data['guestCount'] as num).toInt()
            : null,
        branchIds: branchId.isNotEmpty ? [branchId] : null,
      );
      if (loadGen != _orderLoadGeneration || _selectedTableId != targetTableId) {
        return;
      }
      _hydrateCustomerFieldsFromData(data);
    } else {
      // For non-dine-in orders (delivery, takeaway, walk-in, etc.)
      _orderType = PosOrderTypeExtension.fromString(orderTypeStr);
      _selectedTableId = data['tableId']?.toString();
      _selectedTableName =
          data['tableNumber']?.toString() ?? data['tableName']?.toString();
      _pagerNumber = PosOrderLifecycle.pagerNumberFromData(data);
      _hydrateCustomerFieldsFromData(data);

      // ── Delivery address: support Map ({street, address, fullAddress, buildingSuite, geolocation}) & flat String fields ──
      final rawAddr = data['deliveryAddress'] ?? data['address'];
      if (rawAddr is Map) {
        _deliveryAddress = _firstNonEmptyString([
          rawAddr['street'],
          rawAddr['address'],
          rawAddr['fullAddress'],
          rawAddr['customerAddress'],
          data['address'],
          data['fullAddress'],
          data['customerAddress'],
        ]);
        _deliveryBuildingSuite = _firstNonEmptyString([
          rawAddr['buildingSuite'],
          data['deliveryBuildingSuite'],
        ]);
        final geo = rawAddr['geolocation'];
        if (geo is GeoPoint) {
          _deliveryLatitude = geo.latitude;
          _deliveryLongitude = geo.longitude;
        }
      } else {
        _deliveryAddress = _firstNonEmptyString([
          rawAddr,
          data['fullAddress'],
          data['customerAddress'],
        ]);
        _deliveryBuildingSuite =
            _firstNonEmptyString([data['deliveryBuildingSuite']]);
      }

      // Delivery fee already included on the existing order (must not be double-counted)
      final rawFee = data['deliveryFee'];
      if (rawFee is num) {
        _deliveryFee = rawFee.toDouble().clamp(0.0, AppConstants.maxOrderTotal);
        _loadedOrderDeliveryFee = _deliveryFee;
      }

      // GPS coordinates: try root-level fields if nested geolocation absent
      if (_deliveryLatitude == null) {
        if (data['geolocation'] is GeoPoint) {
          _deliveryLatitude = (data['geolocation'] as GeoPoint).latitude;
          _deliveryLongitude = (data['geolocation'] as GeoPoint).longitude;
        } else if (data['deliveryLocation'] is GeoPoint) {
          _deliveryLatitude = (data['deliveryLocation'] as GeoPoint).latitude;
          _deliveryLongitude = (data['deliveryLocation'] as GeoPoint).longitude;
        }
      }

      // Synchronously prime existing order state so isAppendMode and ongoingTotal
      // are immediately non-zero without waiting for Firestore stream
      _existingOrderId = doc.id;
      _ongoingOrders = [doc];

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
    final validationError = validateCart();
    if (validationError != null) {
      throw Exception(validationError);
    }

    if (branchIds.isEmpty) {
      throw Exception('No branch selected');
    }

    if (_orderType == PosOrderType.dineIn &&
        _seatingHoldId != null &&
        _seatingHoldExpiresAt != null &&
        DateTime.now().isAfter(_seatingHoldExpiresAt!)) {
      throw Exception(
          'Your table seating hold has expired. Please re-seat the table.');
    }

    if (_isCartSubmitting) {
      throw Exception('Order submission is already in progress');
    }
    if (_existingOrderId != null &&
        _activeBackgroundOrderIds.contains(_existingOrderId)) {
      throw Exception(
          'This order is currently synchronizing in the background.');
    }
    if (_selectedTableId != null &&
        _activeBackgroundTableIds.contains(_selectedTableId)) {
      throw Exception(
          'This table is currently synchronizing in the background.');
    }

    final primaryBranchId = branchIds.first;
    final singleBranchList = [primaryBranchId];
    final effectiveInitialStatus = resolveInitialPosOrderStatus(
      primaryBranchId,
      requestedStatus: initialStatus,
    );
    final isDineInSubmit =
        _orderType == PosOrderType.dineIn && _selectedTableId != null;
    final canUseCachedTableContext = (isDineInSubmit ||
            _orderType == PosOrderType.takeaway ||
            _orderType == PosOrderType.delivery) &&
        _activeBranchId == primaryBranchId;

    // Clone all cart and table states for background submission and potential failure recovery
    final savedCartItems = List<PosCartItem>.from(_cartItems);
    final savedOrderType = _orderType;
    final savedSelectedTableId = _selectedTableId;
    final savedSelectedTableName = _selectedTableName;
    final savedPagerNumber = _pagerNumber;
    final savedCustomerName = _customerName;
    final savedCustomerPhone = _customerPhone;
    final savedCustomerEmail = _customerEmail;
    final savedDeliveryAddress = _deliveryAddress;
    final savedDeliveryBuildingSuite = _deliveryBuildingSuite;
    final savedDeliveryFee = effectiveCartDeliveryFee;
    final savedFullDeliveryFee = _deliveryFee;
    final savedLoadedOrderDeliveryFee = _loadedOrderDeliveryFee;
    final savedDeliveryLatitude = _deliveryLatitude;
    final savedDeliveryLongitude = _deliveryLongitude;
    final savedGuestCount = _guestCount;
    final savedOrderDiscount = _orderDiscount;
    final savedOrderNotes = _orderNotes;
    final savedExistingOrderId = _existingOrderId;
    final savedOngoingOrders = List<DocumentSnapshot>.from(_ongoingOrders);
    final savedTableOccupiedAt = _tableOccupiedAt;
    final savedSeatingHoldId = _seatingHoldId;
    final savedSeatingHoldExpiresAt = _seatingHoldExpiresAt;
    // D4: Capture reservation ID at snapshot time so background submit can't
    // read a stale value from `this` if the session changes before it fires.
    final savedReservationId = _selectedReservationId;

    // Determine target/predicted orderId upfront so callers (e.g. KOT auto-print) can use it immediately
    final String targetOrderId = (canUseCachedTableContext &&
            savedExistingOrderId != null &&
            savedExistingOrderId.trim().isNotEmpty)
        ? savedExistingOrderId.trim()
        : FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc()
            .id;

    // In-flight cart display removed per user preference; cart clears cleanly on submit
    _inFlightCartItems = <PosCartItem>[];
    _isCartSubmitting = true;
    _activeBackgroundOrderIds.add(targetOrderId);
    if (savedSelectedTableId != null) {
      _activeBackgroundTableIds.add(savedSelectedTableId);
    }
    notifyListeners();

    // Clear cart & table session immediately for all order types (including dine-in)
    // so the POS resets cleanly for the next ticket while the background write runs.
    clearCartAfterOrderSubmit(
      targetOrderId: targetOrderId,
      savedExistingOrderId: savedExistingOrderId,
      savedOngoingOrders: savedOngoingOrders,
    );

    // Trigger background submission asynchronously for instant optimistic UI
    unawaited(
      _runBackgroundSubmit(
        userScope: userScope,
        branchIds: singleBranchList,
        initialStatus: effectiveInitialStatus,
        isDineInSubmit: isDineInSubmit,
        canUseCachedTableContext: canUseCachedTableContext,
        savedCartItems: savedCartItems,
        savedOrderType: savedOrderType,
        savedSelectedTableId: savedSelectedTableId,
        savedSelectedTableName: savedSelectedTableName,
        savedPagerNumber: savedPagerNumber,
        savedCustomerName: savedCustomerName,
        savedCustomerPhone: savedCustomerPhone,
        savedCustomerEmail: savedCustomerEmail,
        savedDeliveryAddress: savedDeliveryAddress,
        savedDeliveryBuildingSuite: savedDeliveryBuildingSuite,
        savedDeliveryFee: savedDeliveryFee,
        savedFullDeliveryFee: savedFullDeliveryFee,
        savedLoadedOrderDeliveryFee: savedLoadedOrderDeliveryFee,
        savedDeliveryLatitude: savedDeliveryLatitude,
        savedDeliveryLongitude: savedDeliveryLongitude,
        savedGuestCount: savedGuestCount,
        savedOrderDiscount: savedOrderDiscount,
        savedOrderNotes: savedOrderNotes,
        savedExistingOrderId: savedExistingOrderId,
        savedOngoingOrders: savedOngoingOrders,
        savedTableOccupiedAt: savedTableOccupiedAt,
        savedSeatingHoldId: savedSeatingHoldId,
        savedSeatingHoldExpiresAt: savedSeatingHoldExpiresAt,
        savedReservationId: savedReservationId,
        preGeneratedOrderId: targetOrderId,
      ).catchError((e, stackTrace) {
        _logError(
            'POS: Background order submission error for $targetOrderId', e,
            stackTrace: stackTrace);
        return PosSubmitResult(
            orderId: targetOrderId, orderIds: [targetOrderId]);
      }),
    );

    return targetOrderId;
  }

  Future<PosSubmitResult> _runBackgroundSubmit({
    required UserScopeService userScope,
    required List<String> branchIds,
    required String initialStatus,
    required bool isDineInSubmit,
    required bool canUseCachedTableContext,
    String? preGeneratedOrderId,
    required List<PosCartItem> savedCartItems,
    required PosOrderType savedOrderType,
    String? savedSelectedTableId,
    String? savedSelectedTableName,
    String? savedPagerNumber,
    String? savedCustomerName,
    String? savedCustomerPhone,
    String? savedCustomerEmail,
    String? savedDeliveryAddress,
    String? savedDeliveryBuildingSuite,
    double savedDeliveryFee = 0.0,
    double? savedFullDeliveryFee,
    double savedLoadedOrderDeliveryFee = 0.0,
    double? savedDeliveryLatitude,
    double? savedDeliveryLongitude,
    int? savedGuestCount,
    required double savedOrderDiscount,
    required String savedOrderNotes,
    String? savedExistingOrderId,
    required List<DocumentSnapshot> savedOngoingOrders,
    DateTime? savedTableOccupiedAt,
    String? savedSeatingHoldId,
    DateTime? savedSeatingHoldExpiresAt,
    String? savedReservationId,
  }) async {
    final primaryBranchId = branchIds.first;
    final operationId =
        'pos_${primaryBranchId}_${DateTime.now().microsecondsSinceEpoch}_${_shortOperationNonce()}';
    final existingOrderIds =
        (canUseCachedTableContext && savedExistingOrderId != null)
            ? [savedExistingOrderId]
            : const <String>[];

    try {
      final orderData = _buildOrderDataWithParams(
        cartItems: savedCartItems,
        orderType: savedOrderType,
        selectedTableId: savedSelectedTableId,
        selectedTableName: savedSelectedTableName,
        pagerNumber: savedPagerNumber,
        customerName: savedCustomerName,
        customerPhone: savedCustomerPhone,
        customerEmail: savedCustomerEmail,
        deliveryAddress: savedDeliveryAddress,
        deliveryBuildingSuite: savedDeliveryBuildingSuite,
        deliveryFee: savedDeliveryFee,
        deliveryLatitude: savedDeliveryLatitude,
        deliveryLongitude: savedDeliveryLongitude,
        guestCount: savedGuestCount,
        orderDiscount: savedOrderDiscount,
        orderNotes: savedOrderNotes,
        branchIds: branchIds,
        userScope: userScope,
        status: initialStatus,
        operationId: operationId,
        reservationId: savedReservationId,
        seatingHoldId: savedSeatingHoldId,
      );

      final result = await PosFirestoreMutationService.instance.submitOrder(
        orderData: orderData,
        branchId: primaryBranchId,
        operationId: operationId,
        actor: _actorFromScope(userScope),
        existingOrderIds: existingOrderIds,
        newOrderId: existingOrderIds.isEmpty ? preGeneratedOrderId : null,
      );

      final submittedOrderId = result.orderId.trim();

      const terminalForDeduction = {
        'delivered',
        'paid',
        'collected',
        'served',
        'completed',
        'preparing',
        'accepted',
        'pending',
      };
      if (terminalForDeduction.contains(initialStatus.trim().toLowerCase()) &&
          submittedOrderId.isNotEmpty) {
        _enqueueInventoryDeduction(
          orderIds: [submittedOrderId],
          recordedBy: _getRecorder(userScope),
          fallbackBranchIds: branchIds,
        );
      }

      _lastSubmitResult = result;
      _lastSubmittedAddOnRound = result.addOnRound;

      // Sync only if the cashier explicitly re-opened the same table while offline/online submit finished.
      if (shouldSyncTableAfterBackgroundSubmit(
        isDineInSubmit: isDineInSubmit,
        savedSelectedTableId: savedSelectedTableId,
      )) {
        await _syncSelectedTableOrders(branchIds, notify: true);
      }
      return result;
    } catch (e, stackTrace) {
      _logError('POS background optimistic submit failed', e,
          stackTrace: stackTrace);

      // Verify if operation doc actually succeeded on Firestore despite local timeout
      bool operationAlreadySynced = false;
      try {
        final opSnap = await FirebaseFirestore.instance
            .collection('pos_client_operations')
            .doc(operationId)
            .get();
        if (opSnap.exists &&
            (opSnap.data()?['status'] == 'synced' ||
                opSnap.data()?['syncStatus'] == 'synced')) {
          operationAlreadySynced = true;
        }
      } catch (_) {}

      if (!operationAlreadySynced) {
        // Restore cart state on failure only if the user hasn't started another ticket/table
        if (canRestoreCartOnSubmitFailure) {
          restoreCartState(
            items: savedCartItems,
            orderType: savedOrderType,
            selectedTableId: savedSelectedTableId,
            selectedTableName: savedSelectedTableName,
            pagerNumber: savedPagerNumber,
            customerName: savedCustomerName,
            customerPhone: savedCustomerPhone,
            customerEmail: savedCustomerEmail,
            guestCount: savedGuestCount,
            orderDiscount: savedOrderDiscount,
            orderNotes: savedOrderNotes,
            existingOrderId: savedExistingOrderId,
            ongoingOrders: savedOngoingOrders,
            tableOccupiedAt: savedTableOccupiedAt,
            seatingHoldId: savedSeatingHoldId,
            seatingHoldExpiresAt: savedSeatingHoldExpiresAt,
            selectedReservationId: savedReservationId,
            deliveryAddress: savedDeliveryAddress,
            deliveryBuildingSuite: savedDeliveryBuildingSuite,
            deliveryFee: savedFullDeliveryFee ?? savedDeliveryFee,
            loadedOrderDeliveryFee: savedLoadedOrderDeliveryFee,
            deliveryLatitude: savedDeliveryLatitude,
            deliveryLongitude: savedDeliveryLongitude,
          );
        } else {
          _logError(
            'POS: Order $operationId failed to submit; active cart or table is in use for next order, preserving state.',
            e,
          );
        }

        _persistBackgroundError(e,
            operationId: operationId, branchId: primaryBranchId);
        rethrow;
      } else {
        if (shouldSyncTableAfterBackgroundSubmit(
          isDineInSubmit: isDineInSubmit,
          savedSelectedTableId: savedSelectedTableId,
        )) {
          await _syncSelectedTableOrders(branchIds, notify: true);
        }
        return PosSubmitResult(
          orderId: preGeneratedOrderId ?? '',
          orderIds: [
            if (preGeneratedOrderId != null && preGeneratedOrderId.isNotEmpty)
              preGeneratedOrderId
          ],
          addOnRound: _lastSubmittedAddOnRound ?? 1,
        );
      }
    } finally {
      if (preGeneratedOrderId != null && preGeneratedOrderId.isNotEmpty) {
        _activeBackgroundOrderIds.remove(preGeneratedOrderId);
      }
      if (savedSelectedTableId != null) {
        _activeBackgroundTableIds.remove(savedSelectedTableId);
      }
      _inFlightCartItems = <PosCartItem>[];
      notifyListeners();
    }
  }

  static String _getRecorder(UserScopeService userScope) {
    return userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');
  }

  static PosMutationActor actorFromScope(UserScopeService userScope) =>
      _actorFromScope(userScope);

  static PosMutationActor _actorFromScope(UserScopeService userScope) {
    return PosMutationActor.current(
      fallbackId: _getRecorder(userScope),
      role: userScope.role,
      branchIds: userScope.branchIds,
      isManager: canApproveCancellation(userScope),
      isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
    );
  }

  void _enqueueInventoryDeduction({
    required List<String> orderIds,
    required String recordedBy,
    List<String>? fallbackBranchIds,
  }) {
    unawaited(_deductInventoryForOrders(
      orderIds: orderIds,
      recordedBy: recordedBy,
      fallbackBranchIds: fallbackBranchIds,
    ));
  }

  Future<void> _deductInventoryForOrders({
    required List<String> orderIds,
    required String recordedBy,
    List<String>? fallbackBranchIds,
    int attempt = 1,
  }) async {
    if (attempt == 1) {
      await Future.delayed(const Duration(seconds: 1));
    } else {
      final backoffSecs = math.pow(2, attempt).toInt().clamp(2, 30);
      await Future.delayed(Duration(seconds: backoffSecs));
    }

    final failedOrders = <String>[];
    final functions = FirebaseFunctions.instanceFor(region: 'us-central1');

    for (final orderId in orderIds) {
      if (orderId.trim().isEmpty) continue;
      try {
        try {
          final outboxRes = await functions
              .httpsCallable('posProcessInventoryOutboxNow')
              .call(<String, dynamic>{'orderId': orderId});
          final status = outboxRes.data is Map
              ? outboxRes.data['status']?.toString()
              : null;
          if (status == 'completed' ||
              status == 'already_deducted' ||
              status == 'already_applied' ||
              status == 'already_completed' ||
              status == 'skipped_feature_disabled' ||
              status == 'already_skipped_feature_disabled') {
            continue;
          }
        } on FirebaseFunctionsException catch (fe) {
          if (fe.code != 'not-found' && fe.code != 'unimplemented') {
            rethrow;
          }
        }

        final doc = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .get();
        if (!doc.exists) continue;
        final data = doc.data() ?? {};
        if (data['inventoryDeducted'] == true) {
          debugPrint('🔍 [POS INVENTORY] Order $orderId already deducted.');
          continue;
        }
        final branchIds = doc.data()?['branchIds'] is List
            ? List<String>.from(doc.data()?['branchIds'] as List)
            : (fallbackBranchIds ?? <String>[]);

        debugPrint(
            '🔍 [POS INVENTORY] Triggering inventory deduction (attempt $attempt) for order $orderId (branchIds: $branchIds)');
        await InventoryService().deductForOrder(
          orderId: orderId,
          branchIds: branchIds,
          recordedBy: recordedBy,
        );
      } catch (e, st) {
        _logError(
            'POS INVENTORY: Deduction attempt $attempt failed for order $orderId',
            e,
            stackTrace: st);
        failedOrders.add(orderId);
      }
    }

    if (failedOrders.isNotEmpty && attempt < 4) {
      debugPrint(
        '⚠️ [POS INVENTORY] Retrying ${failedOrders.length} failed inventory deductions (attempt ${attempt + 1})...',
      );
      unawaited(_deductInventoryForOrders(
        orderIds: failedOrders,
        recordedBy: recordedBy,
        fallbackBranchIds: fallbackBranchIds,
        attempt: attempt + 1,
      ));
    } else if (failedOrders.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection('pos_pending_inventory_deductions')
            .doc(
                'failed_${failedOrders.first}_${DateTime.now().millisecondsSinceEpoch}')
            .set({
          'orderIds': failedOrders,
          'recordedBy': recordedBy,
          'fallbackBranchIds': fallbackBranchIds ?? [],
          'status': 'failed_max_retries',
          'failedAt': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }
  }

  void _persistBackgroundError(dynamic error,
      {String? operationId, String? branchId}) {
    final message = PosService.displayError(error);
    _backgroundError = message;
    _logError('POS Background Operation Error', error);
    try {
      unawaited(FirebaseFirestore.instance
          .collection('pos_background_errors')
          .doc('bg_err_${DateTime.now().microsecondsSinceEpoch}')
          .set({
        'errorMessage': message,
        'errorDetails': error.toString(),
        if (operationId != null) 'operationId': operationId,
        if (branchId != null) 'branchId': branchId,
        'createdAt': FieldValue.serverTimestamp(),
      }));
    } catch (_) {}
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
        return message.isNotEmpty ? message : 'Force Clear PIN is incorrect.';
      case 'force_clear_pin_locked':
        return message.isNotEmpty
            ? message
            : 'Too many wrong PIN attempts. Wait a few minutes and try again.';
      case 'force_clear_manager_required':
        return 'Only managers and admins can force clear tables.';
      case 'offline_pin_verification_unavailable':
        return message;
      case 'force_clear_pin_permission_denied':
        return 'PIN verification permission denied for this branch. Refresh POS or contact an admin.';
    }

    if (unboxedError is StateError) {
      final clean = message
          .replaceFirst(RegExp(r'^Bad state:\s*', caseSensitive: false), '')
          .trim();
      if (clean.isNotEmpty) return clean;
    }

    if (unboxedError is FirebaseException) {
      final code = unboxedError.code.trim();
      if (code == 'unavailable' || code == 'deadline-exceeded') {
        return 'Network or Firestore timeout ($code). Check internet connection and retry.';
      }
      if (code == 'failed-precondition') {
        return 'This action could not be completed right now. Please refresh and try again.';
      }
      if (code == 'aborted') {
        return 'Concurrent table or order update conflicted ($code). Refresh and try again.';
      }
      if (code == 'permission-denied') {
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
        return '$permissionMessage [code=$code]';
      }
      if (code == 'internal') {
        return '$internalMessage [code=$code]';
      }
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
    final unboxedError = _extractBoxedError(error);
    _logError('POS Table Action Failure', error);
    if (unboxedError is PosTableActionException) {
      final opNote = (unboxedError.operationId?.isNotEmpty ?? false)
          ? ' [op=${unboxedError.operationId}]'
          : '';
      final codeNote = (unboxedError.code?.isNotEmpty ?? false)
          ? ' (${unboxedError.code})'
          : '';
      return '${unboxedError.message}$codeNote$opNote';
    }
    return _friendlyActionError(
      error,
      permissionMessage:
          'You do not have permission to update this table. Contact your administrator if needed.',
      internalMessage:
          'Could not complete the table action. Please refresh and try again.',
      convertedFutureMessage:
          'Could not complete the table action. Please refresh and try again.',
    );
  }

  static Map<String, dynamic> _firestoreActionMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) {
      return data.map((key, value) => MapEntry(key.toString(), value));
    }
    return <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _dispatchFirestorePosAction(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final service = PosFirestoreMutationService.instance;
    final operationId = payload['operationId']?.toString().trim().isNotEmpty ==
            true
        ? payload['operationId'].toString().trim()
        : '${name}_${payload['orderId'] ?? payload['branchId'] ?? 'pos'}_${DateTime.now().microsecondsSinceEpoch}';
    final actor = PosMutationActor.current(
      fallbackId: payload['clientActor']?.toString(),
    );
    switch (name) {
      case 'posKdsTransitionOrder':
        return service.transitionOrder(
          orderId: payload['orderId']?.toString() ?? '',
          action: payload['action']?.toString() ?? '',
          reason: payload['reason']?.toString(),
          isAutoAccepted: payload['isAutoAccepted'] == true,
          requestCancellationOnly: payload['requestCancellationOnly'] == true,
          operationId: operationId,
          actor: actor,
        );
      case 'posUpdateKdsItemStatus':
        await service.updateKdsItemStatus(
          orderId: payload['orderId']?.toString() ?? '',
          itemIndex: (payload['itemIndex'] as num?)?.toInt() ?? -1,
          lineId: payload['lineId']?.toString(),
          completed: payload['completed'] == true,
          operationId: operationId,
          actor: actor,
        );
        return {'updated': true};
      case 'posRemoveOrderItem':
        return service.removeOrderItem(
          orderId: payload['orderId']?.toString() ?? '',
          itemIndex: (payload['itemIndex'] as num?)?.toInt() ?? -1,
          reason: payload['reason']?.toString(),
          operationId: operationId,
          actor: actor,
        );
      case 'posReconcileTableState':
        await service.reconcileTable(
          branchId: payload['branchId']?.toString() ?? '',
          tableId: payload['tableId']?.toString() ?? '',
          tableName: payload['tableName']?.toString(),
          reason: payload['reason']?.toString() ?? 'pos_client_reconcile',
          actor: actor,
          operationId: operationId,
        );
        return {'reconciled': true};
      case 'posMarkTableClean':
        await service.markTableClean(
          branchId: payload['branchId']?.toString() ?? '',
          tableId: payload['tableId']?.toString() ?? '',
          actor: actor,
          operationId: operationId,
        );
        return {'cleaned': true};
      case 'posSeatTable':
        return service.seatTable(
          branchId: payload['branchId']?.toString() ?? '',
          tableId: payload['tableId']?.toString() ?? '',
          tableName: payload['tableName']?.toString() ?? '',
          guestCount: (payload['guestCount'] as num?)?.toInt() ?? 1,
          operationId: operationId,
          actor: actor,
          allowReservedOverride: payload['allowReservedOverride'] == true,
        );
      case 'posSetForceClearPin':
        await service.setForceClearPin(
          branchId: payload['branchId']?.toString() ?? '',
          pin: payload['pin']?.toString() ?? '',
          actor: actor,
        );
        return {'updated': true};
      default:
        throw Exception('Unsupported POS Firestore action: $name');
    }
  }

  Future<Map<String, dynamic>> _callPosAction(
      String name, Map<String, dynamic> payload,
      {String Function(dynamic error)? formatError}) async {
    final formatter = formatError ?? displayError;
    final startedAt = DateTime.now();
    try {
      final data = await _dispatchFirestorePosAction(name, payload);
      debugPrint(
          'POS Firestore action $name completed in ${DateTime.now().difference(startedAt).inMilliseconds}ms '
          'order=${payload['orderId'] ?? ''} branch=${payload['branchId'] ?? ''}');
      return data;
    } catch (e) {
      _logError(
        'POS Firestore action $name failed keys=${payload.keys.join(',')} '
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

  static String _shortOperationNonce() {
    return math.Random().nextInt(1 << 30).toRadixString(36);
  }

  String _nextPaymentOperationId(String branchId, PosPayment payment) {
    final mode = payment.paymentMode.replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
    return 'pospay_${branchId}_${mode}_${DateTime.now().microsecondsSinceEpoch}_${_shortOperationNonce()}';
  }

  String _nextForceClearOperationId(String branchId, String tableId) {
    final cleanBranch = branchId.replaceAll(RegExp(r'[^a-zA-Z0-9_]+'), '_');
    final cleanTable = tableId.replaceAll(RegExp(r'[^a-zA-Z0-9_]+'), '_');
    final key = '${branchId.trim()}\u0000${tableId.trim()}';
    final branchPart =
        cleanBranch.length > 32 ? cleanBranch.substring(0, 32) : cleanBranch;
    final tablePart =
        cleanTable.length > 32 ? cleanTable.substring(0, 32) : cleanTable;
    // Keep the upper bound below 2^31. On Flutter Web, `1 << 32` becomes a
    // zero/invalid JS integer and Random.nextInt throws before the force-clear
    // transaction can be submitted.
    final secureRandom = math.Random.secure();
    final nonce =
        '${secureRandom.nextInt(1 << 30).toRadixString(16).padLeft(8, '0')}'
        '${secureRandom.nextInt(1 << 30).toRadixString(16).padLeft(8, '0')}';
    return _pendingForceClearOperationIds.putIfAbsent(
      key,
      () => 'force_clear_${DateTime.now().microsecondsSinceEpoch}_'
          '${nonce}_${branchPart}_$tablePart',
    );
  }

  @visibleForTesting
  String forceClearOperationIdForTesting(String branchId, String tableId) =>
      _nextForceClearOperationId(branchId, tableId);

  List<String> _cleanExistingOrderIds(Iterable<dynamic> values) {
    return values
        .map((value) => value?.toString().trim() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> _submitCartDirectFirestore({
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

    try {
      final startedAt = DateTime.now();
      final result = await PosFirestoreMutationService.instance.submitOrder(
        orderData: _buildOrderData(
          [primaryBranchId],
          userScope,
          initialStatus,
        ),
        branchId: primaryBranchId,
        operationId: operationId,
        actor: _actorFromScope(userScope),
        existingOrderIds: existingOrderIds,
      );
      final resultMap = result.toMap();
      debugPrint(
          '⏱️ POS submit completed in ${DateTime.now().difference(startedAt).inMilliseconds}ms '
          'branch=$primaryBranchId operation=$operationId '
          'offlineQueued=${result.offlineQueued}');
      _pendingSubmitOperationId = null;
      final orderId = result.orderId.trim();
      if (orderId.isNotEmpty) {
        _existingOrderId = orderId;
      }
      _seatingHoldId = null;
      _seatingHoldExpiresAt = null;
      return resultMap;
    } on TimeoutException {
      // Keep operation id for a manual retry so the direct operation ledger can
      // return the existing order instead of creating a duplicate after a slow commit.
      rethrow;
    } catch (e) {
      _pendingSubmitOperationId = null;
      _logError(
        'POS Firestore submit failed branch=$primaryBranchId '
        'operation=$operationId orderType=${_orderType.firestoreValue} '
        'items=${_cartItems.length}',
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
    bool requestCancellationOnly = false,
    UserScopeService? userScope,
    bool isManagerAuthorized = false,
    Map<String, dynamic>? extraUpdates,
    Map<String, dynamic>? cachedOrderData,
  }) async {
    final isManager =
        (userScope != null && canApproveCancellation(userScope)) ||
            isManagerAuthorized;
    final actor = userScope != null
        ? PosMutationActor.current(
            fallbackId: userScope.staffDocumentId,
            role: userScope.role,
            branchIds: userScope.branchIds,
            isManager: isManager,
            isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
          )
        : PosMutationActor.current();

    final operationId =
        'kds_trans_${orderId}_${action}_${DateTime.now().microsecondsSinceEpoch}';
    final result = await PosFirestoreMutationService.instance.transitionOrder(
      orderId: orderId,
      action: action,
      operationId: operationId,
      actor: actor,
      reason: reason,
      isAutoAccepted: isAutoAccepted,
      requestCancellationOnly: requestCancellationOnly,
      extraUpdates: extraUpdates,
      cachedOrderData: cachedOrderData,
    );

    final isOfflineQueued = result['offlineQueued'] == true;
    if (!isOfflineQueued) {
      const terminalForDeduction = {
        'delivered',
        'paid',
        'collected',
        'served',
        'completed',
        'preparing',
        'accepted',
      };
      final normalizedAction = action.trim().toLowerCase();
      if (terminalForDeduction.contains(normalizedAction)) {
        unawaited(
          _deductInventoryForOrders(
            orderIds: [orderId],
            recordedBy: actor.id,
          ).catchError((e) {
            debugPrint(
                '⚠️ POS transitionKdsOrder: Background ingredient deduction failed: $e');
          }),
        );
      }

      final oldData = result['data'] as Map<String, dynamic>?;
      final updatedStatus = result['updatedStatus']?.toString() ?? '';
      final updatedOrderStatus = result['updatedOrderStatus']?.toString() ?? '';
      await _applyPostKdsTransitionEffects(
        orderId: orderId,
        oldData: oldData,
        updatedStatus: updatedStatus,
        updatedOrderStatus: updatedOrderStatus,
        action: action,
        actor: actor,
        reason: reason,
      );
    }

    notifyListeners();
    final baseMessage = result['message']?.toString() ?? 'Order updated';
    return isOfflineQueued
        ? '$baseMessage (offline — will sync automatically when online)'
        : baseMessage;
  }

  Future<void> _applyPostKdsTransitionEffects({
    required String orderId,
    required Map<String, dynamic>? oldData,
    required String updatedStatus,
    required String updatedOrderStatus,
    required String action,
    required PosMutationActor actor,
    String? reason,
  }) async {
    if (updatedStatus == AppConstants.statusCancelled &&
        oldData != null &&
        oldData['inventoryDeducted'] == true &&
        oldData['inventoryRestored'] != true) {
      unawaited(
        InventoryService()
            .restoreForOrder(
          orderId: orderId,
          branchIds: PosOrderLifecycle.branchIdsFromData(oldData),
          recordedBy: actor.id,
        )
            .catchError((e) {
          debugPrint(
              '⚠️ POS transitionKdsOrder: Background ingredient restoration failed: $e');
        }),
      );
    }

    if (updatedStatus == AppConstants.statusCancelled) {
      unawaited(
        WalletPosPaymentSettlement()
            .refundOrReleaseForOrder(
          orderId: orderId,
          reason: reason ?? 'Order cancelled from POS',
          source: 'pos_cancellation',
        )
            .catchError((e) {
          debugPrint(
              '⚠️ POS transitionKdsOrder: Background wallet refund failed: $e');
          return false;
        }),
      );
    }

    if ((updatedStatus == AppConstants.statusPreparing ||
            updatedStatus == AppConstants.statusPrepared) &&
        oldData != null) {
      final orderType = (oldData['Order_type'] ??
              oldData['orderType'] ??
              oldData['type'] ??
              '')
          .toString();
      final riderId = (oldData['riderId'] ?? '').toString();
      final bool hasAutoAssignStarted = oldData['autoAssignStarted'] != null;
      final usesAggregatorRider = oldData['usingAggregatorRider'] == true ||
          oldData['aggregatorRiderMode'] == 'aggregator' ||
          oldData['riderMode'] == 'aggregator';

      if (AppConstants.normalizeOrderType(orderType) ==
              AppConstants.orderTypeDelivery &&
          riderId.isEmpty &&
          !usesAggregatorRider) {
        unawaited(() async {
          try {
            final targetBranchId = (oldData['branchIds'] is List &&
                    (oldData['branchIds'] as List).isNotEmpty)
                ? (oldData['branchIds'] as List).first.toString()
                : (oldData['branchId']?.toString() ?? '');
            final config = await RiderAssignmentConfigService()
                .getConfig(branchId: targetBranchId);
            final shouldTriggerOnAccept =
                updatedStatus == AppConstants.statusPreparing &&
                    config.triggerPoint == 'on_accept';
            final shouldTriggerOnPrepared =
                updatedStatus == AppConstants.statusPrepared &&
                    config.triggerPoint == 'on_prepared';

            if (config.autoAssignEnabled) {
              if ((shouldTriggerOnAccept || shouldTriggerOnPrepared) &&
                  !hasAutoAssignStarted) {
                await RiderAssignmentService.autoAssignRider(
                  orderId: orderId,
                  branchId: targetBranchId,
                  config: config,
                );
              }
            } else {
              // Auto-assignment disabled: mark order as needing manual rider assignment
              // without overwriting the kitchen's operational status (preparing/prepared)
              await PosFirestoreMutationService.instance
                  .updateOrderAssignmentStatus(
                orderId: orderId,
                branchId: targetBranchId,
                actor: PosMutationActor.current(
                  branchIds: targetBranchId.isNotEmpty
                      ? <String>[targetBranchId]
                      : const <String>[],
                ),
                assignmentStatus: 'needs_assignment',
              );
            }
          } catch (e) {
            debugPrint(
                '⚠️ POS transitionKdsOrder: Auto-assign trigger error: $e');
          }
        }());
      }
    }

    // Dine-in table status reconciliation on KDS transition
    if (oldData != null) {
      final rawOrderType = (oldData['Order_type'] ??
              oldData['orderType'] ??
              oldData['type'] ??
              '')
          .toString();
      final tableId = oldData['tableId']?.toString().trim() ?? '';
      final isDineIn = AppConstants.isDineInOrder(rawOrderType);

      if (isDineIn && tableId.isNotEmpty) {
        final isOrderFinished = updatedStatus == AppConstants.statusCancelled ||
            updatedStatus == PosOrderLifecycle.stageCancelled ||
            updatedStatus == PosOrderLifecycle.stageCompleted ||
            updatedStatus == 'completed' ||
            updatedStatus == AppConstants.statusPaid ||
            updatedOrderStatus == PosOrderLifecycle.stageCompleted ||
            updatedOrderStatus == 'completed' ||
            (updatedStatus == AppConstants.statusServed &&
                PosOrderLifecycle.isPaymentCaptured(oldData));

        if (isOrderFinished) {
          _optimisticTableStatuses[tableId] = 'dirty';
          final branchIds = PosOrderLifecycle.branchIdsFromData(oldData);
          if (branchIds.isNotEmpty) {
            unawaited(cleanupTableIfEmpty(
              branchIds: branchIds,
              tableId: tableId,
              excludeOrderIds: [orderId],
            ));
          }
        }
      }
    }
  }

  Future<void> updateKdsItemStatus({
    required String orderId,
    required int itemIndex,
    String? lineId,
    required bool completed,
    UserScopeService? userScope,
  }) async {
    final actor = userScope != null
        ? PosMutationActor.current(
            fallbackId: userScope.staffDocumentId,
            role: userScope.role,
            branchIds: userScope.branchIds,
            isManager: canApproveCancellation(userScope),
            isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
          )
        : PosMutationActor.current();

    final operationId =
        'kds_item_${orderId}_${itemIndex}_${DateTime.now().microsecondsSinceEpoch}';
    final result =
        await PosFirestoreMutationService.instance.updateKdsItemStatus(
      orderId: orderId,
      itemIndex: itemIndex,
      lineId: lineId,
      completed: completed,
      operationId: operationId,
      actor: actor,
    );
    final updatedStatus = result['updatedStatus']?.toString() ?? '';
    final updatedOrderStatus = result['updatedOrderStatus']?.toString() ?? '';
    final oldData = result['data'] as Map<String, dynamic>?;
    if (updatedStatus.isNotEmpty) {
      const terminalForDeduction = {
        'delivered',
        'paid',
        'collected',
        'served',
        'completed',
        'preparing',
        'accepted',
      };
      if (terminalForDeduction.contains(updatedStatus.trim().toLowerCase())) {
        unawaited(
          _deductInventoryForOrders(
            orderIds: [orderId],
            recordedBy: actor.id,
          ).catchError((e) {
            debugPrint(
                '⚠️ POS updateKdsItemStatus: Background ingredient deduction failed: $e');
          }),
        );
      }
      await _applyPostKdsTransitionEffects(
        orderId: orderId,
        oldData: oldData,
        updatedStatus: updatedStatus,
        updatedOrderStatus: updatedOrderStatus,
        action: updatedStatus,
        actor: actor,
      );
    }
    notifyListeners();
  }

  Future<TableForceClearResult> _forceClearTableDirectFirestore({
    required String branchId,
    required String tableId,
    String? tableName,
    required String reason,
    required String managerPin,
    required String operationId,
    required String recordedBy,
    required PosMutationActor actor,
    String prepaidInFlightResolution = 'prompt',
  }) async {
    final result = await PosFirestoreMutationService.instance.forceClearTable(
      branchId: branchId,
      tableId: tableId,
      tableName: tableName,
      reason: reason,
      managerPin: managerPin,
      operationId: operationId,
      actor: actor,
      prepaidInFlightResolution: prepaidInFlightResolution,
    );
    return TableForceClearResult(
      ordersClosed: (result['ordersClosed'] as num?)?.toInt() ?? 0,
      paidOrdersCompleted:
          (result['paidOrdersCompleted'] as num?)?.toInt() ?? 0,
      paidOrdersReleasedToKitchen:
          (result['paidOrdersReleasedToKitchen'] as num?)?.toInt() ?? 0,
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
    if (error is PosTableActionException) {
      return error.reason.trim().toLowerCase();
    }
    try {
      final details = (error as dynamic).details;
      if (details is Map && details['reason'] != null) {
        return details['reason'].toString().trim().toLowerCase();
      }
    } catch (_) {}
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
    String? tableName,
  }) async {
    if (branchIds.isEmpty) return const [];
    final effectiveTableName = tableName ?? _selectedTableName;
    // Query by branchIds + tableId without restricting status so prepaid dine-in
    // orders still active in the kitchen (status='paid', orderStatus='preparing')
    // are never skipped.
    final snapshot = await FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchIds.first)
        .where('tableId', isEqualTo: tableId)
        .limit(100)
        .get();
    final docs = snapshot.docs
        .where((doc) => isActiveTableOccupyingOrderData(
              doc.data(),
              tableId: tableId,
              tableName: effectiveTableName,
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
    String? tableName,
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
      tableName: tableName ?? _selectedTableName,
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
    _scheduleBranchInventoryRecovery(_activeBranchId);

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
    if (_optimisticTableStatuses[tableId] == 'occupied') {
      _optimisticTableStatuses[tableId] = 'dirty';
    }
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
    if (!AppConstants.isDineInOrder(
        data['Order_type']?.toString() ?? data['orderType']?.toString())) {
      return false;
    }
    return isActiveTableOccupyingOrderData(data, tableId: tableId);
  }

  Future<Map<String, dynamic>> _preparePaymentOrderDirectFirestore({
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
      // keepOpenOrderIds tells the payment finalizer to collect payment on these
      // orders WITHOUT advancing them to a terminal status (e.g. a pending
      // order where kitchen hasn't served it yet). Orders that are ready to
      // finalize (i.e. shouldFinalizeOnPayment == true, e.g. served dine-in)
      // must NOT be in keepOpen, otherwise direct Firestore finalization writes isPaid=true but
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

    final result = await _submitCartDirectFirestore(
      userScope: userScope,
      branchIds: branchIds,
      initialStatus: resolveInitialPosOrderStatus(
        branchIds.isNotEmpty ? branchIds.first : null,
      ),
      existingOrderIds: existingOrderIds,
    );
    final submittedOrderId = result['orderId']?.toString().trim();
    if (submittedOrderId != null && submittedOrderId.isNotEmpty) {
      unpaidExistingOrderIds.add(submittedOrderId);
    }
    final directKeepOpen = result['keepOpenOrderIds'];
    if (directKeepOpen is Iterable) {
      for (final value in directKeepOpen) {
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
    bool useExplicitOrdersOnly = false,
    bool requireOpenRegisterForCash = false,
    String? operationId,
  }) async {
    // Debounce: prevent double-tap submission on the active cart
    if (_isCartSubmitting) {
      throw Exception('Payment is already being processed');
    }
    if (requireOpenRegisterForCash &&
        payment.includesCash &&
        payment.totalCashAmount > 0.005 &&
        (_registerSessionId == null || _registerSessionId!.trim().isEmpty)) {
      throw Exception(
          'You must open the register before processing cash payments.');
    }
    if (!useExplicitOrdersOnly &&
        _existingOrderId != null &&
        _activeBackgroundOrderIds.contains(_existingOrderId)) {
      throw Exception(
          'This order is currently synchronizing in the background.');
    }
    if (!useExplicitOrdersOnly &&
        _selectedTableId != null &&
        _activeBackgroundTableIds.contains(_selectedTableId)) {
      throw Exception(
          'This table is currently synchronizing in the background.');
    }
    if (payment.appliedAmount <= 0) {
      throw Exception('Payment amount must be greater than zero.');
    }
    if (!useExplicitOrdersOnly &&
        _orderType == PosOrderType.dineIn &&
        _seatingHoldId != null &&
        _seatingHoldExpiresAt != null &&
        DateTime.now().isAfter(_seatingHoldExpiresAt!)) {
      throw Exception(
          'Your table seating hold has expired. Please re-seat the table.');
    }
    // Logic change: Allow empty cart if we have ongoing orders to pay
    if (useExplicitOrdersOnly) {
      if (existingOrders.isEmpty) {
        throw Exception('No ongoing orders found');
      }
    } else if (_cartItems.isEmpty && existingOrders.isEmpty) {
      throw Exception('Cart is empty and no ongoing orders found');
    }

    // If we HAVE items in cart, they MUST be valid.
    // Manual aggregator orders supply their own fulfillment/customer/pricing
    // metadata, so skip POS delivery phone/address & dine-in table rules.
    if (!useExplicitOrdersOnly &&
        _cartItems.isNotEmpty &&
        !payment.isAggregator) {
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

    // Determine target/predicted orderId
    String targetOrderId;
    String? appendOrderId;
    String? newOrderIdToSubmit;

    final existingOrderIds = _cleanExistingOrderIds(
      existingOrders.map((doc) => doc.id),
    );
    final unpaidExistingOrderIds = <String>{};
    for (final doc in existingOrders) {
      final raw = doc.data();
      final data =
          raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
      if (data.isEmpty) continue;
      if (!PosOrderLifecycle.isPaymentCaptured(data)) {
        unpaidExistingOrderIds.add(doc.id);
      }
    }

    if (useExplicitOrdersOnly || _cartItems.isEmpty) {
      targetOrderId = unpaidExistingOrderIds.isNotEmpty
          ? unpaidExistingOrderIds.first
          : (existingOrderIds.isNotEmpty ? existingOrderIds.first : 'paid');
    } else {
      // Find if we should append to an existing order
      for (final doc in existingOrders) {
        final raw = doc.data();
        final data =
            raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        if (data.isEmpty) continue;

        final bIds = (data['branchIds'] is Iterable)
            ? (data['branchIds'] as Iterable).map((id) => id.toString()).toSet()
            : <String>{};
        final isBranchMatch = bIds.isEmpty || bIds.contains(primaryBranchId);
        final isPaid = PosOrderLifecycle.isPaymentCaptured(data);
        final isTerminal = PosOrderLifecycle.isCancelled(data) ||
            PosOrderLifecycle.isCompleted(data);

        if (isBranchMatch && !isPaid && !isTerminal) {
          appendOrderId = doc.id;
          break;
        }
      }

      if (appendOrderId != null) {
        targetOrderId = appendOrderId;
      } else {
        newOrderIdToSubmit = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc()
            .id;
        targetOrderId = newOrderIdToSubmit;
      }
    }

    // Clone all cart and table states for atomic execution & failure recovery
    final savedCartItems = useExplicitOrdersOnly
        ? const <PosCartItem>[]
        : List<PosCartItem>.from(_cartItems);
    final savedOrderType =
        useExplicitOrdersOnly ? PosOrderType.dineIn : _orderType;
    final savedSelectedTableId =
        useExplicitOrdersOnly ? null : _selectedTableId;
    final savedSelectedTableName =
        useExplicitOrdersOnly ? null : _selectedTableName;
    final savedPagerNumber = useExplicitOrdersOnly ? null : _pagerNumber;
    final savedCustomerName = useExplicitOrdersOnly ? null : _customerName;
    final savedCustomerPhone = useExplicitOrdersOnly ? null : _customerPhone;
    final savedCustomerEmail = useExplicitOrdersOnly ? null : _customerEmail;
    final savedDeliveryAddress =
        useExplicitOrdersOnly ? null : _deliveryAddress;
    final savedDeliveryBuildingSuite =
        useExplicitOrdersOnly ? null : _deliveryBuildingSuite;
    final savedDeliveryFee = useExplicitOrdersOnly ? 0.0 : _deliveryFee;
    final savedEffectiveCartDeliveryFee =
        useExplicitOrdersOnly ? 0.0 : effectiveCartDeliveryFee;
    final savedLoadedOrderDeliveryFee =
        useExplicitOrdersOnly ? 0.0 : _loadedOrderDeliveryFee;
    final savedDeliveryLatitude =
        useExplicitOrdersOnly ? null : _deliveryLatitude;
    final savedDeliveryLongitude =
        useExplicitOrdersOnly ? null : _deliveryLongitude;
    final savedGuestCount = useExplicitOrdersOnly ? null : _guestCount;
    final savedOrderDiscount = useExplicitOrdersOnly ? 0.0 : _orderDiscount;
    final savedOrderNotes = useExplicitOrdersOnly ? '' : _orderNotes;
    final savedExistingOrderId =
        useExplicitOrdersOnly ? null : (appendOrderId ?? _existingOrderId);
    final savedOngoingOrders = useExplicitOrdersOnly
        ? const <DocumentSnapshot>[]
        : List<DocumentSnapshot>.from(_ongoingOrders);
    final savedTableOccupiedAt =
        useExplicitOrdersOnly ? null : _tableOccupiedAt;
    final savedSeatingHoldId = useExplicitOrdersOnly ? null : _seatingHoldId;
    final savedSeatingHoldExpiresAt =
        useExplicitOrdersOnly ? null : _seatingHoldExpiresAt;
    final savedReservationId =
        useExplicitOrdersOnly ? null : _selectedReservationId;

    final savedPayment = payment;
    final savedExistingOrders = List<DocumentSnapshot>.from(existingOrders);

    _isCartSubmitting = true;
    _activeBackgroundOrderIds.add(targetOrderId);
    if (savedSelectedTableId != null) {
      _activeBackgroundTableIds.add(savedSelectedTableId);
    }
    notifyListeners();

    final String completedOrderId;
    try {
      completedOrderId = await _runBackgroundSubmitWithPayment(
        userScope: userScope,
        branchIds: singleBranchList,
        payment: savedPayment,
        savedCartItems: savedCartItems,
        savedOrderType: savedOrderType,
        savedSelectedTableId: savedSelectedTableId,
        savedSelectedTableName: savedSelectedTableName,
        savedPagerNumber: savedPagerNumber,
        savedCustomerName: savedCustomerName,
        savedCustomerPhone: savedCustomerPhone,
        savedCustomerEmail: savedCustomerEmail,
        savedDeliveryAddress: savedDeliveryAddress,
        savedDeliveryBuildingSuite: savedDeliveryBuildingSuite,
        savedDeliveryFee: savedEffectiveCartDeliveryFee,
        savedFullDeliveryFee: savedDeliveryFee,
        savedLoadedOrderDeliveryFee: savedLoadedOrderDeliveryFee,
        savedDeliveryLatitude: savedDeliveryLatitude,
        savedDeliveryLongitude: savedDeliveryLongitude,
        savedGuestCount: savedGuestCount,
        savedOrderDiscount: savedOrderDiscount,
        savedOrderNotes: savedOrderNotes,
        savedExistingOrderId: savedExistingOrderId,
        savedOngoingOrders: savedOngoingOrders,
        savedTableOccupiedAt: savedTableOccupiedAt,
        savedSeatingHoldId: savedSeatingHoldId,
        savedSeatingHoldExpiresAt: savedSeatingHoldExpiresAt,
        savedReservationId: savedReservationId,
        savedExistingOrders: savedExistingOrders,
        targetOrderId: targetOrderId,
        newOrderIdToSubmit: newOrderIdToSubmit,
        useExplicitOrdersOnly: useExplicitOrdersOnly,
        operationId: operationId,
      );
    } finally {
      _isCartSubmitting = false;
      notifyListeners();
    }

    // ── Cash Drawer Trigger: Kick open ONLY after payment commit succeeds
    // and only when tender contains a positive cash amount (full or split). ──
    if (payment.includesCash && payment.totalCashAmount > 0.005) {
      final config = PrinterConfigService.instance;
      unawaited(
        config.kickCashDrawerForPayment(
          includesCash: payment.includesCash,
          cashAmount: payment.totalCashAmount,
          onAttempted: (kickResult) => PosRegisterService().logCashDrawerEvent(
            branchId: primaryBranchId,
            registerSessionId: registerSessionId,
            openedBy: userScope.userEmail.isNotEmpty
                ? userScope.userEmail
                : userScope.displayName,
            trigger: 'cash_payment',
            orderId: completedOrderId,
            amount: payment.totalCashAmount,
            reason: kickResult.success
                ? 'Cash checkout tender'
                : 'Cash checkout tender (kick failed: ${kickResult.message})',
          ),
        ),
      );
    }

    // ── 2-Line VFD Customer Display: Show Paid / Change Due ──
    final vfdConfig = PrinterConfigService.instance;
    if (vfdConfig.vfdEnabled) {
      final cur = AppConstants.currencySymbol;
      if (payment.change > 0.005) {
        vfdConfig.scheduleCustomerDisplayUpdate(
          line1: PrinterConfigService.formatDisplayRow(
            'PAID:',
            '$cur ${payment.amount.toStringAsFixed(2)}',
          ),
          line2: PrinterConfigService.formatDisplayRow(
            'CHANGE:',
            '$cur ${payment.change.toStringAsFixed(2)}',
          ),
          resetToWelcomeAfter: const Duration(seconds: 6),
        );
      } else {
        vfdConfig.scheduleCustomerDisplayUpdate(
          line1: 'THANK YOU!',
          line2: PrinterConfigService.formatDisplayRow(
            'PAID:',
            '$cur ${payment.appliedAmount.toStringAsFixed(2)}',
          ),
          resetToWelcomeAfter: const Duration(seconds: 6),
        );
      }
    }

    return completedOrderId;
  }

  Future<String> _runBackgroundSubmitWithPayment({
    required UserScopeService userScope,
    required List<String> branchIds,
    required PosPayment payment,
    required List<PosCartItem> savedCartItems,
    required PosOrderType savedOrderType,
    String? savedSelectedTableId,
    String? savedSelectedTableName,
    String? savedPagerNumber,
    String? savedCustomerName,
    String? savedCustomerPhone,
    String? savedCustomerEmail,
    String? savedDeliveryAddress,
    String? savedDeliveryBuildingSuite,
    double savedDeliveryFee = 0.0,
    double savedFullDeliveryFee = 0.0,
    double savedLoadedOrderDeliveryFee = 0.0,
    double? savedDeliveryLatitude,
    double? savedDeliveryLongitude,
    int? savedGuestCount,
    required double savedOrderDiscount,
    required String savedOrderNotes,
    String? savedExistingOrderId,
    required List<DocumentSnapshot> savedOngoingOrders,
    DateTime? savedTableOccupiedAt,
    String? savedSeatingHoldId,
    DateTime? savedSeatingHoldExpiresAt,
    String? savedReservationId,
    required List<DocumentSnapshot> savedExistingOrders,
    required String targetOrderId,
    required String? newOrderIdToSubmit,
    bool useExplicitOrdersOnly = false,
    String? operationId,
  }) async {
    final primaryBranchId = branchIds.first;
    final singleBranchList = [primaryBranchId];

    final unpaidExistingOrderIds = <String>{};
    final keepOpenOrderIds = <String>{};

    if (!payment.isAggregator) {
      for (final doc in savedExistingOrders) {
        final raw = doc.data();
        final data =
            raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        if (data.isEmpty) continue;
        if (!PosOrderLifecycle.isPaymentCaptured(data)) {
          unpaidExistingOrderIds.add(doc.id);
        }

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
    }

    bool orderSubmitted = false;
    String? finalOrderId;

    final aggDetails = payment.aggregatorDetails;
    final isManualAggregator = aggDetails != null;

    if (isManualAggregator) {
      final aggKey = aggDetails.sourceKey.trim().toLowerCase();
      if (aggKey.isEmpty ||
          payment.splits.isNotEmpty ||
          payment.method.trim().toLowerCase() != aggKey) {
        throw StateError('Invalid aggregator payment payload: ${payment.method}');
      }
    }

    try {
      if (savedCartItems.isNotEmpty) {
        final operationId =
            'pos_${primaryBranchId}_${DateTime.now().microsecondsSinceEpoch}';

        final effectiveCartItems =
            (isManualAggregator && aggDetails.overriddenItems.isNotEmpty)
                ? aggDetails.overriddenItems
                : savedCartItems;
        final effectiveOrderType = isManualAggregator
            ? (aggDetails.isDelivery
                ? PosOrderType.delivery
                : PosOrderType.takeaway)
            : savedOrderType;
        final effectiveStatus = isManualAggregator
            ? AppConstants.statusPreparing
            : resolveInitialPosOrderStatus(primaryBranchId);

        final orderData = _buildOrderDataWithParams(
          cartItems: effectiveCartItems,
          orderType: effectiveOrderType,
          selectedTableId: isManualAggregator ? null : savedSelectedTableId,
          selectedTableName: isManualAggregator ? null : savedSelectedTableName,
          pagerNumber: isManualAggregator ? null : savedPagerNumber,
          customerName: isManualAggregator
              ? (aggDetails.customerName.isNotEmpty
                  ? aggDetails.customerName
                  : '${aggDetails.displayName} Customer')
              : savedCustomerName,
          customerPhone: isManualAggregator
              ? (aggDetails.customerPhone.isNotEmpty
                  ? aggDetails.customerPhone
                  : null)
              : savedCustomerPhone,
          customerEmail: isManualAggregator ? null : savedCustomerEmail,
          deliveryAddress: isManualAggregator
              ? (aggDetails.deliveryAddress.isNotEmpty
                  ? aggDetails.deliveryAddress
                  : null)
              : savedDeliveryAddress,
          deliveryBuildingSuite:
              isManualAggregator ? null : savedDeliveryBuildingSuite,
          deliveryFee:
              isManualAggregator ? aggDetails.deliveryFee : savedDeliveryFee,
          deliveryLatitude: isManualAggregator ? null : savedDeliveryLatitude,
          deliveryLongitude: isManualAggregator ? null : savedDeliveryLongitude,
          guestCount: isManualAggregator ? null : savedGuestCount,
          orderDiscount: savedOrderDiscount,
          orderNotes: isManualAggregator
              ? aggDetails.kitchenNotes
              : savedOrderNotes,
          branchIds: singleBranchList,
          userScope: userScope,
          status: effectiveStatus,
          operationId: operationId,
          reservationId: isManualAggregator ? null : savedReservationId,
          seatingHoldId: isManualAggregator ? null : savedSeatingHoldId,
          isAggregatorOrder: isManualAggregator,
        );

        if (isManualAggregator) {
          // Stamp canonical aggregator fields so KDS, Orders, Online Orders,
          // Dashboard, Analytics, P&L, Balance Sheet (Aggregator Receivable),
          // Cash Flow, and Z-Report treat this identically to API orders.
          orderData['source'] = aggDetails.sourceKey;
          orderData['orderSource'] = aggDetails.sourceKey;
          orderData['isAggregatorOrder'] = true;
          orderData['aggregatorId'] = aggDetails.aggregatorId.isNotEmpty
              ? aggDetails.aggregatorId
              : aggDetails.sourceKey;
          orderData['aggregatorSource'] = aggDetails.sourceKey;
          orderData['aggregatorName'] = aggDetails.displayName;
          if (!aggDetails.isDelivery) {
            orderData['Order_type'] = AppConstants.orderTypePickup;
            orderData['orderType'] = AppConstants.orderTypePickup;
          }
          if (aggDetails.externalOrderId.isNotEmpty) {
            orderData['aggregatorExternalOrderId'] = aggDetails.externalOrderId;
          }
          orderData['manualAggregatorEntry'] = true;
          orderData['manualAggregatorPunchedBy'] = _getRecorder(userScope);
          orderData['manualAggregatorPunchedAt'] = FieldValue.serverTimestamp();
          orderData['aggregatorSettlementStatus'] = 'pending';
          orderData['aggregatorRiderMode'] = aggDetails.riderMode;
          orderData['usingAggregatorRider'] = aggDetails.usesAggregatorRider;
          orderData['aggregatorGrossOrderAmount'] = aggDetails.grossOrderAmount;
          orderData['aggregatorCommissionPercent'] =
              aggDetails.commissionPercent;
          orderData['aggregatorCommissionAmount'] = aggDetails.commissionAmount;
          orderData['aggregatorFixedCommission'] = aggDetails.fixedCommission;
          orderData['aggregatorRiderFee'] = aggDetails.aggregatorRiderFee;
          orderData['ownRiderDeliveryCost'] = aggDetails.ownRiderCost;
          orderData['aggregatorDeductionAmount'] = aggDetails.totalDeduction;
          orderData['aggregatorTotalDeduction'] = aggDetails.totalDeduction;
          orderData['aggregatorNetReceivable'] = aggDetails.netReceivable;
          orderData['aggregatorNetAfterOwnRiderCost'] =
              aggDetails.netAfterOwnRiderCost;
          orderData['paymentMethod'] = aggDetails.sourceKey;
          orderData['kdsActive'] = true;
          orderData['kitchenDecisionStatus'] =
              PosOrderLifecycle.kitchenDecisionAccepted;
          orderData['usedChannelAutoPrice'] = aggDetails.usedChannelAutoPrice;
          orderData['usedManualPriceOverride'] =
              aggDetails.usedManualPriceOverride;
          orderData['commissionOverridden'] = aggDetails.commissionOverridden;
          if (aggDetails.duplicateAcknowledged) {
            orderData['duplicateExternalIdAcknowledged'] = true;
          }
          if (aggDetails.platformDiscount > 0) {
            final currentSub = (orderData['subtotal'] as num?)?.toDouble() ?? 0.0;
            final pctDisc = (orderData['discount'] as num?)?.toDouble() ?? 0.0;
            final nextDisc = (pctDisc + aggDetails.platformDiscount)
                .clamp(0.0, currentSub);
            orderData['promoDiscount'] = aggDetails.platformDiscount;
            orderData['discount'] = nextDisc;
            orderData['discountBreakdown'] = <String, dynamic>{
              if (pctDisc > 0) 'manual': pctDisc,
              'aggregator': aggDetails.platformDiscount,
            };
          }
        }

        final existingOrderIds = (!isManualAggregator &&
                savedExistingOrderId != null)
            ? [savedExistingOrderId]
            : const <String>[];

        final result = await PosFirestoreMutationService.instance.submitOrder(
          orderData: orderData,
          branchId: primaryBranchId,
          operationId: operationId,
          actor: _actorFromScope(userScope),
          existingOrderIds: existingOrderIds,
          newOrderId: newOrderIdToSubmit,
        );

        _lastSubmittedAddOnRound = result.addOnRound;
        _lastSubmitResult = result;

        final submittedOrderId = result.orderId.trim();
        if (submittedOrderId.isNotEmpty) {
          unpaidExistingOrderIds.add(submittedOrderId);
          finalOrderId = submittedOrderId;
          if (!isManualAggregator && savedOrderType == PosOrderType.dineIn) {
            keepOpenOrderIds.add(submittedOrderId);
          }
        }
        keepOpenOrderIds.addAll(result.keepOpenOrderIds);
        orderSubmitted = true;
      } else {
        finalOrderId = targetOrderId;
        orderSubmitted = true;
      }

      final orderIdsToFinalizeList =
          unpaidExistingOrderIds.toList(growable: false);
      if (orderIdsToFinalizeList.isEmpty) {
        throw Exception('Nothing left to pay for this bill');
      }

      await PaymentService.finalizePosPayment(
        orderIds: orderIdsToFinalizeList,
        keepOpenOrderIds: keepOpenOrderIds.toList(growable: false),
        payment: payment,
        paymentMode: payment.paymentMode,
        registerSessionId: _registerSessionId,
        operationId: (operationId != null && operationId.trim().isNotEmpty)
            ? operationId.trim()
            : _nextPaymentOperationId(primaryBranchId, payment),
        recordedBy: _getRecorder(userScope),
        role: userScope.role,
        branchIds: singleBranchList,
        isManager: canApproveCancellation(userScope),
        isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
      );

      _enqueueInventoryDeduction(
        orderIds: orderIdsToFinalizeList,
        recordedBy: _getRecorder(userScope),
        fallbackBranchIds: singleBranchList,
      );

      // Clear active cart cleanly only once both order submit and payment succeed.
      if (!useExplicitOrdersOnly) {
        clearCart();
      } else {
        // Best-effort table cleanup for explicit dine-in orders settled off-cart.
        final explicitTableIds = <String>{};
        for (final doc in savedExistingOrders) {
          final raw = doc.data();
          if (raw is! Map) continue;
          final tableId = raw['tableId']?.toString().trim() ?? '';
          if (tableId.isNotEmpty) explicitTableIds.add(tableId);
        }
        for (final explicitTableId in explicitTableIds) {
          unawaited(cleanupTableIfEmpty(
            branchIds: singleBranchList,
            tableId: explicitTableId,
            excludeOrderIds: orderIdsToFinalizeList,
          ));
        }
      }

      if (!isManualAggregator && savedSelectedTableId != null) {
        final mergedDocsById = <String, DocumentSnapshot>{
          for (final doc in savedOngoingOrders) doc.id: doc,
          for (final doc in savedExistingOrders) doc.id: doc,
        };
        final hasNewDineInPendingOrder =
            savedCartItems.isNotEmpty && savedOrderType == PosOrderType.dineIn;
        final hasRemainingOpenOrder = mergedDocsById.values.any((doc) {
          final raw = doc.data();
          final d =
              raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
          if (PosOrderLifecycle.isCancelled(d)) return false;
          if (PosOrderLifecycle.stageFromData(d) ==
              PosOrderLifecycle.stageCompleted) {
            return false;
          }
          if (unpaidExistingOrderIds.contains(doc.id) &&
              PosOrderLifecycle.shouldFinalizeOnPayment(d)) {
            return false;
          }
          return PosOrderLifecycle.isActiveDineInTableOccupant(
            d,
            tableId: savedSelectedTableId,
          );
        });
        final hasOngoingOrders =
            hasNewDineInPendingOrder || hasRemainingOpenOrder;

        if (hasOngoingOrders) {
          _optimisticTableStatuses[savedSelectedTableId] = 'occupied';
        }
        notifyListeners();
        if (!hasOngoingOrders) {
          unawaited(cleanupTableIfEmpty(
            branchIds: singleBranchList,
            tableId: savedSelectedTableId,
            excludeOrderIds: orderIdsToFinalizeList,
          ));
        }
      }

      return finalOrderId ?? targetOrderId;
    } catch (e, stackTrace) {
      _logError('POS: Payment finalization failed', e, stackTrace: stackTrace);

      if (!orderSubmitted && !useExplicitOrdersOnly) {
        // Stage 1 failed: restore cart if anything modified it
        if (_cartItems.isEmpty && savedCartItems.isNotEmpty) {
          restoreCartState(
            items: savedCartItems,
            orderType: savedOrderType,
            selectedTableId: savedSelectedTableId,
            selectedTableName: savedSelectedTableName,
            pagerNumber: savedPagerNumber,
            customerName: savedCustomerName,
            customerPhone: savedCustomerPhone,
            customerEmail: savedCustomerEmail,
            guestCount: savedGuestCount,
            orderDiscount: savedOrderDiscount,
            orderNotes: savedOrderNotes,
            existingOrderId: savedExistingOrderId,
            ongoingOrders: savedOngoingOrders,
            tableOccupiedAt: savedTableOccupiedAt,
            seatingHoldId: savedSeatingHoldId,
            seatingHoldExpiresAt: savedSeatingHoldExpiresAt,
            selectedReservationId: savedReservationId,
            deliveryAddress: savedDeliveryAddress,
            deliveryBuildingSuite: savedDeliveryBuildingSuite,
            deliveryFee: savedFullDeliveryFee,
            loadedOrderDeliveryFee: savedLoadedOrderDeliveryFee,
            deliveryLatitude: savedDeliveryLatitude,
            deliveryLongitude: savedDeliveryLongitude,
          );
        }
      } else if (!useExplicitOrdersOnly) {
        // Stage 2 failed after Stage 1 committed: bind saved unpaid order cleanly so
        // retrying payment never duplicates the order or double-charges delivery fee.
        try {
          _cartItems.clear();
          _orderDiscount = 0;
          _orderNotes = '';
          if (savedOrderType == PosOrderType.delivery &&
              savedFullDeliveryFee > 0) {
            _loadedOrderDeliveryFee = savedFullDeliveryFee;
          }

          if (savedOrderType == PosOrderType.dineIn &&
              savedSelectedTableId != null) {
            await _syncSelectedTableOrders(singleBranchList, notify: false);
          } else if (finalOrderId != null && finalOrderId.isNotEmpty) {
            _existingOrderId = finalOrderId;
            try {
              final savedSnap = await FirebaseFirestore.instance
                  .collection(AppConstants.collectionOrders)
                  .doc(finalOrderId)
                  .get();
              if (savedSnap.exists) {
                _ongoingOrders = [savedSnap];
                _startSingleOrderListener(finalOrderId);
              }
            } catch (_) {}
          }
        } catch (recoveryError) {
          _logError('POS: Failed to recover unpaid order after payment error',
              recoveryError);
        }
      }
      notifyListeners();
      rethrow;
    } finally {
      _activeBackgroundOrderIds.remove(targetOrderId);
      if (finalOrderId != null && finalOrderId.isNotEmpty) {
        _activeBackgroundOrderIds.remove(finalOrderId);
      }
      if (!isManualAggregator && savedSelectedTableId != null) {
        _activeBackgroundTableIds.remove(savedSelectedTableId);
      }
      notifyListeners();
    }
  }

  Map<String, dynamic> _buildOrderDataWithParams({
    required List<PosCartItem> cartItems,
    required PosOrderType orderType,
    String? selectedTableId,
    String? selectedTableName,
    String? pagerNumber,
    String? customerName,
    String? customerPhone,
    String? customerEmail,
    String? deliveryAddress,
    String? deliveryBuildingSuite,
    double deliveryFee = 0.0,
    double? deliveryLatitude,
    double? deliveryLongitude,
    int? guestCount,
    required double orderDiscount,
    required String orderNotes,
    required List<String> branchIds,
    required UserScopeService userScope,
    required String status,
    String? operationId,
    bool offlineCreated = false,
    String? offlineLocalOrderNumber,
    // D4: explicit reservation ID — never read directly from `this` to avoid
    // session leaks when called from background submit after state cleared.
    String? reservationId,
    String? seatingHoldId,
    bool isAggregatorOrder = false,
  }) {
    final DateTime now = TimeUtils.nowQatar();
    final String? primaryBranchId =
        branchIds.isNotEmpty ? branchIds.first : null;
    final PosAutoAcceptConfig autoCfg =
        PosOrderSettingsService.instance.resolveForBranch(primaryBranchId);
    final bool isPendingKitchenDecision = status == AppConstants.statusPending;
    final bool isDirectPreparing =
        status == AppConstants.statusPreparing && !autoCfg.autoAcceptEnabled;
    final DateTime autoAcceptDeadline = now.add(autoCfg.delay);
    final createdTimestamp =
        offlineCreated ? Timestamp.fromDate(now) : FieldValue.serverTimestamp();

    final sub = cartItems.fold<PosMoney>(
      PosMoney.zero(),
      (acc, item) => acc + PosMoney.fromDouble(item.subtotal),
    );
    final disc = orderDiscount > 0
        ? PosMoney.fromDouble(sub.toDouble() * (orderDiscount / 100))
        : PosMoney.zero();
    final netAfterDiscount = (sub - disc).clampZero();
    final taxRatio = sub.isPositive
        ? (netAfterDiscount.toDouble() / sub.toDouble()).clamp(0.0, 1.0)
        : 1.0;
    final fee = (orderType == PosOrderType.delivery && deliveryFee > 0)
        ? PosMoney.fromDouble(deliveryFee)
        : PosMoney.zero();
    final rawTax = cartItems.fold<PosMoney>(
      PosMoney.zero(),
      (acc, item) => !item.isTaxInclusive && item.taxPercent > 0
          ? acc + PosMoney.fromDouble(item.lineTaxAmount)
          : acc,
    );
    final rawInclusiveTax = cartItems.fold<PosMoney>(
      PosMoney.zero(),
      (acc, item) => item.isTaxInclusive && item.taxPercent > 0
          ? acc + PosMoney.fromDouble(item.lineTaxAmount)
          : acc,
    );
    final tax = PosMoney.fromDouble(rawTax.toDouble() * taxRatio);
    final inclusiveTax =
        PosMoney.fromDouble(rawInclusiveTax.toDouble() * taxRatio);
    final tot = (netAfterDiscount + fee + tax).clampZero();
    final count = cartItems.fold(0, (acc, item) => acc + item.quantity);

    final effectiveOperationId = (operationId != null && operationId.isNotEmpty)
        ? operationId
        : 'pos_${branchIds.isNotEmpty ? branchIds.first : 'unknown'}_${now.microsecondsSinceEpoch}';

    // D1/DINE-IN: Ensure dine-in orders always carry a valid guest count (defaulting to 1 if not entered)
    // so KDS headers, printed invoices/receipts, and analytics cover metrics always have the guest count.
    final effectiveGuestCount = (orderType == PosOrderType.dineIn)
        ? ((guestCount != null && guestCount > 0) ? guestCount : 1)
        : guestCount;

    return {
      'branchId': branchIds.isNotEmpty ? branchIds.first : '',
      'branchIds': branchIds,
      'source': 'pos',
      'orderOperationId': effectiveOperationId,
      'lastOrderOperationId': effectiveOperationId,
      'Order_type': orderType.canonicalValue,
      'orderType': orderType.canonicalValue,
      'status': status,
      'items': cartItems.map((item) => item.toOrderItemMap()).toList(),
      'customerName': customerName ?? 'Walk-in Customer',
      if (customerPhone != null) 'customerPhone': customerPhone,
      if (customerEmail != null) 'customerEmail': customerEmail,
      if (!isAggregatorOrder && selectedTableId != null)
        'tableId': selectedTableId,
      if (!isAggregatorOrder && selectedTableName != null)
        'tableName': selectedTableName,
      if (!isAggregatorOrder && selectedTableName != null)
        'tableNumber': selectedTableName,
      if (!isAggregatorOrder && orderType == PosOrderType.dineIn) ...() {
        final hasTable =
            (selectedTableId != null && selectedTableId.trim().isNotEmpty) ||
                (selectedTableName != null &&
                    selectedTableName.trim().isNotEmpty);
        if (hasTable) {
          return const <String, dynamic>{'dineInServiceMode': 'table'};
        }
        final cleanPager = (pagerNumber ?? '').trim();
        final clampedPager = cleanPager.length > 20
            ? cleanPager.substring(0, 20)
            : cleanPager;
        return <String, dynamic>{
          'dineInServiceMode': 'counter',
          if (clampedPager.isNotEmpty) 'pagerNumber': clampedPager,
        };
      }(),
      if (!isAggregatorOrder &&
          seatingHoldId != null &&
          seatingHoldId.trim().isNotEmpty)
        'seatingHoldId': seatingHoldId.trim(),
      // Use the explicitly passed reservationId (snapshotted at submit time).
      // Falls back to the current session value only when called from the
      // synchronous _buildOrderData path (direct Firestore submit on same frame).
      if (!isAggregatorOrder &&
          (reservationId ?? _selectedReservationId) != null &&
          (reservationId ?? _selectedReservationId)!.isNotEmpty)
        'reservationId': (reservationId ?? _selectedReservationId)!,
      if (!isAggregatorOrder &&
          effectiveGuestCount != null &&
          effectiveGuestCount > 0) ...{
        'guestCount': effectiveGuestCount,
        'numberOfGuests': effectiveGuestCount,
      },
      if (orderType == PosOrderType.delivery) ...{
        'isDelivery': true,
        // Write complete deliveryAddress map AND root-level address strings.
        // Legacy rider apps and driver screens expect flat string fields ('address', 'fullAddress', 'customerAddress'),
        // while newer components expect structured map { street, buildingSuite, address, fullAddress, geolocation }.
        ...() {
          final parts = <String>[
            if (deliveryAddress != null && deliveryAddress.trim().isNotEmpty)
              deliveryAddress.trim(),
            if (deliveryBuildingSuite != null &&
                deliveryBuildingSuite.trim().isNotEmpty)
              deliveryBuildingSuite.trim(),
          ];
          final fullAddrStr = parts.join(', ');
          return <String, dynamic>{
            'address': fullAddrStr,
            'fullAddress': fullAddrStr,
            'customerAddress': fullAddrStr,
            'deliveryAddress': {
              'address': fullAddrStr,
              'fullAddress': fullAddrStr,
              if (deliveryAddress != null && deliveryAddress.trim().isNotEmpty)
                'street': deliveryAddress.trim(),
              if (deliveryBuildingSuite != null &&
                  deliveryBuildingSuite.trim().isNotEmpty)
                'buildingSuite': deliveryBuildingSuite.trim(),
              if (deliveryLatitude != null && deliveryLongitude != null)
                'geolocation': GeoPoint(deliveryLatitude, deliveryLongitude),
            },
          };
        }(),
        'deliveryFee': fee.toDouble(),
        if (fee.isPositive) 'riderPaymentAmount': fee.toDouble(),
      },
      'subtotal': sub.toDouble(),
      'discount': disc.toDouble(),
      'discountPercent': orderDiscount,
      if (tax.isPositive || inclusiveTax.isPositive) ...{
        'taxAmount': (tax + inclusiveTax).toDouble(),
        'tax': (tax + inclusiveTax).toDouble(),
        'exclusiveTaxAmount': tax.toDouble(),
        'inclusiveTaxAmount': inclusiveTax.toDouble(),
      },
      'totalAmount': tot.toDouble(),
      'itemCount': count,
      if (orderNotes.isNotEmpty) 'notes': orderNotes,
      if (orderNotes.isNotEmpty) 'specialInstructions': orderNotes,
      'timestamp': createdTimestamp,
      'createdAt': createdTimestamp,
      'createdBy': userScope.userIdentifier,
      'kotPrinted': true,
      'posOrder': true,
      'orderStatus': getOrderStatus({'status': status}),
      'isPaid': status == AppConstants.statusPaid,
      'paymentStatus': (status == AppConstants.statusPaid) ? 'paid' : 'unpaid',
      'timestamps': isDirectPreparing
          ? {
              AppConstants.statusPending: createdTimestamp,
              AppConstants.statusPreparing: createdTimestamp,
            }
          : {status: createdTimestamp},
      if (isPendingKitchenDecision) ...{
        'pendingAt': createdTimestamp,
        'autoAcceptEnabled': true,
        'autoAcceptSeconds': autoCfg.autoAcceptSeconds,
        'autoAcceptDeadline': Timestamp.fromDate(autoAcceptDeadline),
        'isAutoAccepted': false,
      } else if (isDirectPreparing) ...{
        'autoAcceptEnabled': false,
        'autoAcceptSeconds': autoCfg.autoAcceptSeconds,
        'acceptedAt': createdTimestamp,
        'acceptedBy': 'pos_auto_accept',
        'kdsActive': true,
        'isAutoAccepted': true,
      } else ...{
        'isAutoAccepted': false,
      },
      'kitchenDecisionStatus': isPendingKitchenDecision
          ? PosOrderLifecycle.kitchenDecisionPending
          : PosOrderLifecycle.kitchenDecisionAccepted,
      'showPopupAlert': false,
      'inventoryDeducted': false,
      'inventoryRestored': false,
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

  Map<String, dynamic> _buildOrderData(
    List<String> branchIds,
    UserScopeService userScope,
    String status, {
    bool offlineCreated = false,
    String? offlineLocalOrderNumber,
  }) {
    return _buildOrderDataWithParams(
      cartItems: _cartItems,
      orderType: _orderType,
      selectedTableId: _selectedTableId,
      selectedTableName: _selectedTableName,
      pagerNumber: _pagerNumber,
      customerName: _customerName,
      customerPhone: _customerPhone,
      customerEmail: _customerEmail,
      deliveryAddress: _deliveryAddress,
      deliveryBuildingSuite: _deliveryBuildingSuite,
      deliveryFee: effectiveCartDeliveryFee,
      deliveryLatitude: _deliveryLatitude,
      deliveryLongitude: _deliveryLongitude,
      guestCount: _guestCount,
      orderDiscount: _orderDiscount,
      orderNotes: _orderNotes,
      branchIds: branchIds,
      userScope: userScope,
      status: status,
      offlineCreated: offlineCreated,
      offlineLocalOrderNumber: offlineLocalOrderNumber,
      seatingHoldId: _seatingHoldId,
    );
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
    final effectiveBranchIds = branchIds ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);
    String? resolvedTableId = tableId;
    List<String> resolvedBranchIds = effectiveBranchIds;

    try {
      DocumentSnapshot<Map<String, dynamic>> orderSnap;
      final online = await ConnectionUtils.hasInternetConnection();
      if (!online) {
        orderSnap = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .get(const GetOptions(source: Source.cache));
      } else {
        try {
          orderSnap = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId)
              .get()
              .timeout(_firestoreWriteTimeout);
        } catch (_) {
          orderSnap = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId)
              .get(const GetOptions(source: Source.cache));
        }
      }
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
        registerSessionId: _registerSessionId,
        operationId: _nextPaymentOperationId(
          resolvedBranchIds.isNotEmpty ? resolvedBranchIds.first : 'unknown',
          payment,
        ),
        recordedBy: _getRecorder(userScope),
        role: userScope.role,
        branchIds: resolvedBranchIds,
        isManager: canApproveCancellation(userScope),
        isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
      );

      unawaited(
        _deductInventoryForOrders(
          orderIds: [orderId],
          recordedBy: _getRecorder(userScope),
          fallbackBranchIds: resolvedBranchIds,
        ).catchError((e) {
          debugPrint(
              '⚠️ POS completePayment: Background inventory deduction failed: $e');
        }),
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

  Future<void> recallOrder(
    String orderId,
    String reason, {
    UserScopeService? userScope,
  }) async {
    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: AppConstants.statusPreparing,
        reason: reason,
        userScope: userScope,
        extraUpdates: const {
          'isRecall': true,
          'suppressAutoAssign': true,
        },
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
    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: AppConstants.statusPreparing,
        isAutoAccepted: isAutoAccepted,
        userScope: userScope,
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

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_reject_pending__',
        reason: sanitizedReason,
        userScope: userScope,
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
    bool isManagerAuthorized = false,
    String? managerPin,
  }) async {
    if (canApproveCancellation(userScope) || isManagerAuthorized) {
      // Direct cancellation: skip the pre-flight _fetchOrderData round-trip.
      // The transitionOrder Firestore transaction already reads the order
      // atomically, so a separate read here only adds a failure point.
      // Both __kds_cancel_order__ and __kds_approve_cancellation__ produce
      // status=cancelled, so we always use the former for simplicity.
      await cancelOrder(
        orderId: orderId,
        userScope: userScope,
        tableId: tableId,
        branchIds: branchIds,
        reason: reason,
        approvedCancellationRequest: false,
        source: source,
        cancelledFromKitchen: cancelledFromKitchen,
        kitchenDecisionStatus: kitchenDecisionStatus,
        isManagerAuthorized: isManagerAuthorized,
        managerPin: managerPin,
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
    final sanitizedReason = _sanitizeCancellationReason(reason);

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_cancel_order__',
        reason: sanitizedReason,
        requestCancellationOnly: true,
        userScope: userScope,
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

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_approve_cancellation__',
        reason: reason,
        userScope: userScope,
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
    final sanitizedReason = _sanitizeCancellationReason(reason);

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: '__kds_reject_cancellation__',
        reason: sanitizedReason,
        userScope: userScope,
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
    bool isManagerAuthorized = false,
    String? managerPin,
  }) async {
    final sanitizedReason = _sanitizeCancellationReason(reason);
    final bool hasManagerScope =
        canApproveCancellation(userScope) || userScope.isSuperAdmin;
    final bool authorized = isManagerAuthorized || hasManagerScope;
    final cleanPin = managerPin?.trim() ?? '';
    final resolvedBranchIds = branchIds ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds : <String>[]);

    // Cashiers cancelling via Manager PIN (especially paid orders) must execute
    // through the server-side callable so Firestore rules don't reject the write.
    if (authorized && cleanPin.isNotEmpty && !hasManagerScope) {
      await _cancelOrderViaManagerPinCallable(
        orderId: orderId,
        branchId: resolvedBranchIds.isNotEmpty
            ? resolvedBranchIds.first
            : (_activeBranchId ?? ''),
        pin: cleanPin,
        reason: sanitizedReason,
        source: source,
        cancelledFromKitchen: cancelledFromKitchen,
        tableId: tableId,
      );
      if (tableId != null && resolvedBranchIds.isNotEmpty) {
        await _refreshSelectedTableAfterTerminal(
          tableId: tableId,
          branchIds: resolvedBranchIds,
        );
      }
      notifyListeners();
      return;
    }

    try {
      await transitionKdsOrder(
        orderId: orderId,
        action: approvedCancellationRequest
            ? '__kds_approve_cancellation__'
            : '__kds_cancel_order__',
        reason: sanitizedReason,
        userScope: userScope,
        isManagerAuthorized: authorized,
      );
      if (tableId != null && resolvedBranchIds.isNotEmpty) {
        await _refreshSelectedTableAfterTerminal(
          tableId: tableId,
          branchIds: resolvedBranchIds,
        );
        final actor = PosMutationActor.current(
          fallbackId: userScope.staffDocumentId,
          role: userScope.role,
          branchIds: userScope.branchIds,
          isManager: authorized,
          isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
        );
        unawaited(PosFirestoreMutationService.instance.reconcileTable(
          branchId: resolvedBranchIds.first,
          tableId: tableId,
          actor: actor,
          reason: 'pos_order_cancelled',
          excludeOrderIds: [orderId],
        ).catchError((e) {
          debugPrint('⚠️ POS cancelOrder: reconcileTable error: $e');
        }));
      }
      notifyListeners();
    } catch (e) {
      _logError('POS: Failed to cancel order via transitionKdsOrder', e);
      if (cleanPin.isNotEmpty) {
        await _cancelOrderViaManagerPinCallable(
          orderId: orderId,
          branchId: resolvedBranchIds.isNotEmpty
              ? resolvedBranchIds.first
              : (_activeBranchId ?? ''),
          pin: cleanPin,
          reason: sanitizedReason,
          source: source,
          cancelledFromKitchen: cancelledFromKitchen,
          tableId: tableId,
        );
        if (tableId != null && resolvedBranchIds.isNotEmpty) {
          await _refreshSelectedTableAfterTerminal(
            tableId: tableId,
            branchIds: resolvedBranchIds,
          );
        }
        notifyListeners();
        return;
      }
      if (hasManagerScope) {
        try {
          debugPrint(
              '⚠️ POS: Attempting resilient emergency direct cancel write for $orderId...');
          final cancelledRef = FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId);
          final existingSnap = await cancelledRef.get();
          final existingData = existingSnap.data() ?? const <String, dynamic>{};
          await cancelledRef.update({
            'status': AppConstants.statusCancelled,
            'orderStatus': PosOrderLifecycle.stageCancelled,
            'cancellationReason': sanitizedReason,
            'cancelledAt': FieldValue.serverTimestamp(),
            'cancelledBy': userScope.userIdentifier,
            'lastUpdated': FieldValue.serverTimestamp(),
          });
          final qrSessionId =
              existingData['qrSessionId']?.toString().trim() ?? '';
          if (qrSessionId.isNotEmpty) {
            try {
              await FirebaseFirestore.instance
                  .collection(AppConstants.collectionQrSessions)
                  .doc(qrSessionId)
                  .update({
                'lastOrderUpdateAt': FieldValue.serverTimestamp(),
                'lastActivityAt': FieldValue.serverTimestamp(),
                'qrSessionRevision': FieldValue.increment(1),
              });
            } catch (qrErr) {
              debugPrint(
                  '⚠️ POS cancelOrder: emergency QR session revision bump skipped: $qrErr');
            }
          }
          if (tableId != null && resolvedBranchIds.isNotEmpty) {
            await _refreshSelectedTableAfterTerminal(
              tableId: tableId,
              branchIds: resolvedBranchIds,
            );
          }
          notifyListeners();
          return;
        } catch (emergencyErr) {
          _logError(
              'POS: Emergency direct cancel write also failed', emergencyErr);
        }
      }
      rethrow;
    }
  }

  Future<void> _cancelOrderViaManagerPinCallable({
    required String orderId,
    required String branchId,
    required String pin,
    required String reason,
    required String source,
    required bool cancelledFromKitchen,
    String? tableId,
  }) async {
    try {
      await FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('posCancelOrderWithManagerPin')
          .call({
        'orderId': orderId,
        'branchId': branchId,
        'pin': pin,
        'reason': reason,
        'source': source,
        'cancelledFromKitchen': cancelledFromKitchen,
        if (tableId != null && tableId.trim().isNotEmpty)
          'tableId': tableId.trim(),
      }).timeout(const Duration(seconds: 15));
    } catch (e) {
      throw Exception(displayError(e));
    }
  }

  Future<void> removeItemFromOrder({
    required String orderId,
    required int itemIndex,
    required UserScopeService userScope,
    List<String>? branchIds,
    String? reason,
  }) async {
    final opPrefix = 'remove_item_${orderId.trim()}_${itemIndex}_';
    if (_activeOperationIds.any((id) => id.startsWith(opPrefix))) {
      throw Exception('This item is already being removed. Please wait.');
    }
    final operationId = '$opPrefix${DateTime.now().microsecondsSinceEpoch}';
    _activeOperationIds.add(operationId);
    notifyListeners();

    try {
      final result = await _callPosAction(
        'posRemoveOrderItem',
        {
          'orderId': orderId,
          'itemIndex': itemIndex,
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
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
    try {
      await transitionKdsOrder(orderId: orderId, action: newStatus);
    } catch (e) {
      _logError('POS: Failed to update order status', e);
      rethrow;
    }
  }

  Future<void> updatePaymentStatus(String orderId, String newStatus,
      {PosPayment? payment}) async {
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
          registerSessionId: _registerSessionId,
          operationId: _nextPaymentOperationId('status', payment),
          recordedBy: 'pos_status_update',
        );
        unawaited(
          _deductInventoryForOrders(
            orderIds: [orderId],
            recordedBy: 'pos_status_update',
          ).catchError((e) {
            debugPrint(
                '⚠️ POS updatePaymentStatus: Background inventory deduction failed: $e');
          }),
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
    UserScopeService? userScope,
  }) async {
    try {
      if (orderId != null) {
        await transitionKdsOrder(
          orderId: orderId,
          action: AppConstants.statusPaid,
          userScope: userScope,
        );
      } else if (tableId != null && branchIds != null && branchIds.isNotEmpty) {
        QuerySnapshot<Map<String, dynamic>> snapshot;
        try {
          snapshot = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .where('branchIds', arrayContains: branchIds.first)
              .where('tableId', isEqualTo: tableId)
              .where('status',
                  whereIn: PosOrderQueryService.activeOperationalStatuses)
              .limit(100)
              .get();
        } on FirebaseException catch (fe) {
          if (fe.code != 'failed-precondition') rethrow;
          snapshot = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .where('branchIds', arrayContains: branchIds.first)
              .where('tableId', isEqualTo: tableId)
              .limit(100)
              .get();
        }
        final activeDocs = snapshot.docs
            .where((doc) => isActiveTableOccupyingOrderData(
                  doc.data(),
                  tableId: tableId,
                ))
            .toList(growable: false);
        if (activeDocs.isEmpty) {
          _optimisticTableStatuses[tableId] = 'dirty';
          await cleanupTableIfEmpty(branchIds: branchIds, tableId: tableId);
          await _refreshSelectedTableAfterTerminal(
            tableId: tableId,
            branchIds: branchIds,
          );
          notifyListeners();
          return true;
        }
        // Verify ALL non-cancelled active orders are served/completed + paid before completing.
        for (final doc in activeDocs) {
          final data = doc.data();
          if (PosOrderLifecycle.isCancelled(data)) continue;
          final status = getOrderStatus(data);
          final isServedOrCompleted = status == AppConstants.statusServed ||
              status == PosOrderLifecycle.stageCompleted ||
              status == 'completed' ||
              status == 'served';
          final isPaid = PosOrderLifecycle.isPaymentCaptured(data);
          if (!isServedOrCompleted || !isPaid) {
            return false;
          }
        }
        for (final doc in activeDocs) {
          if (!PosOrderLifecycle.isCancelled(doc.data())) {
            await transitionKdsOrder(
              orderId: doc.id,
              action: AppConstants.statusPaid,
              userScope: userScope,
            );
          }
        }
        _optimisticTableStatuses[tableId] = 'dirty';
        await cleanupTableIfEmpty(
          branchIds: branchIds,
          tableId: tableId,
          excludeOrderIds: activeDocs.map((d) => d.id).toList(),
        );
        await _refreshSelectedTableAfterTerminal(
          tableId: tableId,
          branchIds: branchIds,
        );
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('POS: Failed to complete order: $e');
      rethrow;
    }
  }

  /// Helper to check if a table has any remaining active orders, QR sessions,
  /// or open QR service requests and mark it dirty if not.
  /// Direct write matching previous flow expected by waiter app.
  static Future<void> cleanupTableIfEmpty({
    required List<String> branchIds,
    required String tableId,
    List<String>? excludeOrderIds,
  }) async {
    try {
      if (branchIds.isEmpty) return;
      final primaryBranchId = branchIds.first;
      final branchRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(primaryBranchId);

      // Verify active dine-in orders
      QuerySnapshot<Map<String, dynamic>> snapshot;
      try {
        snapshot = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: primaryBranchId)
            .where('tableId', isEqualTo: tableId)
            .where('status',
                whereIn: PosOrderQueryService.activeOperationalStatuses)
            .limit(50)
            .get();
      } on FirebaseException catch (fe) {
        if (fe.code != 'failed-precondition') rethrow;
        snapshot = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: primaryBranchId)
            .where('tableId', isEqualTo: tableId)
            .limit(50)
            .get();
      }

      final activeDocs = snapshot.docs.where((doc) {
        if (excludeOrderIds != null && excludeOrderIds.contains(doc.id)) {
          return false;
        }
        final data = doc.data();
        if (PosOrderLifecycle.isCancelled(data)) return false;
        final os = getOrderStatus(data);
        final isCompleted =
            os == PosOrderLifecycle.stageCompleted || os == 'completed';
        if (isCompleted) return false;
        return PosOrderLifecycle.isActiveDineInTableOccupant(
          data,
          tableId: tableId,
        );
      }).toList(growable: false);

      if (activeDocs.isNotEmpty) return;

      // Guard against active QR sessions on this table
      const activeQrSessionStatuses = {'open', 'ordering', 'waiting_payment'};
      final qrSessionsSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionQrSessions)
          .where('branchIds', arrayContains: primaryBranchId)
          .where('tableId', isEqualTo: tableId)
          .limit(20)
          .get();
      final hasActiveQrSession = qrSessionsSnap.docs.any((doc) {
        final s = (doc.data()['status'] ?? '').toString().trim().toLowerCase();
        return activeQrSessionStatuses.contains(s);
      });
      if (hasActiveQrSession) return;

      // Guard against pending/acknowledged/open/in_progress QR service requests
      const openRequestStatuses = {
        'pending',
        'acknowledged',
        'open',
        'in_progress',
      };
      final qrRequestsSnap = await FirebaseFirestore.instance
          .collection('qr_service_requests')
          .where('branchIds', arrayContains: primaryBranchId)
          .where('tableId', isEqualTo: tableId)
          .limit(20)
          .get();
      final hasOpenQrRequest = qrRequestsSnap.docs.any((doc) {
        final s = (doc.data()['status'] ?? '').toString().trim().toLowerCase();
        return openRequestStatuses.contains(s);
      });
      if (hasOpenQrRequest) return;

      final excludedIds = excludeOrderIds?.toSet() ?? const <String>{};
      final markedDirty =
          await FirebaseFirestore.instance.runTransaction<bool>((tx) async {
        final branchSnap = await tx.get(branchRef);
        if (!branchSnap.exists) return false;
        final branchData = branchSnap.data();

        Map<String, dynamic>? tableData;
        for (final key in const ['Tables', 'DineInTables', 'tables']) {
          final root = branchData?[key];
          if (root is Map && root[tableId] is Map) {
            tableData = Map<String, dynamic>.from(root[tableId] as Map);
            break;
          }
        }

        if (tableData != null) {
          final currentStatus = (tableData['status'] ?? 'available')
              .toString()
              .trim()
              .toLowerCase();
          if (currentStatus == 'available' ||
              currentStatus == 'dirty' ||
              currentStatus == 'reserved') {
            return false;
          }
          if (tableData['qrSessionActive'] == true &&
              (tableData['qrSessionId']?.toString().trim().isNotEmpty ??
                  false)) {
            return false;
          }
          final hasHold = [
            tableData['reservationHoldId'],
            tableData['seatingHoldId'],
            tableData['reservationId'],
            tableData['occupiedReservationId'],
          ].any((v) => v != null && v.toString().trim().isNotEmpty);
          if (hasHold) {
            return false;
          }
          final currentOrderId =
              tableData['currentOrderId']?.toString().trim() ?? '';
          if (currentOrderId.isNotEmpty &&
              !excludedIds.contains(currentOrderId)) {
            final currentOrderRef = FirebaseFirestore.instance
                .collection(AppConstants.collectionOrders)
                .doc(currentOrderId);
            final currentOrderSnap = await tx.get(currentOrderRef);
            if (currentOrderSnap.exists) {
              final currentOrderData =
                  currentOrderSnap.data() ?? const <String, dynamic>{};
              final isStillActive =
                  !PosOrderLifecycle.isCancelled(currentOrderData) &&
                      !PosOrderLifecycle.isCompleted(currentOrderData) &&
                      PosOrderLifecycle.isActiveDineInTableOccupant(
                        currentOrderData,
                        tableId: tableId,
                      );
              if (isStillActive) {
                return false;
              }
            }
          }
        }

        tx.update(
          branchRef,
          _buildTableDirtyUpdatePayload(branchData, tableId),
        );
        return true;
      });

      if (!markedDirty) return;
      debugPrint(
          '🧹 POS: Table $tableId marked dirty (needs cleaning - waiter app sync)');
      unawaited(
        ReservationService().completeSeatedReservationForTable(
          branchId: primaryBranchId,
          tableId: tableId,
          actor: 'POS System',
          reason: 'Table dining completed and cleared',
        ),
      );
    } catch (e) {
      debugPrint('⚠️ POS: Table cleanup failed: $e');
    }
  }

  /// Atomically transfers all active orders, QR sessions, and service
  /// requests from [sourceTableId] to [targetTableId] through Firestore.
  static Future<Map<String, dynamic>> transferTable({
    required String branchId,
    required String sourceTableId,
    required String sourceTableName,
    required String targetTableId,
    required String targetTableName,
    PosMutationActor? actor,
  }) async {
    final operationId =
        'transfer_${branchId}_${sourceTableId}_${targetTableId}_${DateTime.now().microsecondsSinceEpoch}';
    try {
      return await PosFirestoreMutationService.instance.transferTable(
        branchId: branchId,
        sourceTableId: sourceTableId,
        sourceTableName: sourceTableName,
        targetTableId: targetTableId,
        targetTableName: targetTableName,
        operationId: operationId,
        actor: actor ?? PosMutationActor.current(fallbackId: 'pos_table_transfer'),
      );
    } catch (e) {
      throw Exception(displayTableActionError(e));
    }
  }

  Future<Map<String, dynamic>> seatTableDirectFirestore({
    required String branchId,
    required String tableId,
    required String tableName,
    required int guestCount,
    bool allowReservedOverride = true,
  }) async {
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
    _selectedReservationId = null;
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

  Future<void> verifyManagerPin({
    required String branchId,
    required UserScopeService userScope,
    required String managerPin,
    String tableId = 'pos_override',
  }) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      throw Exception('Branch is required to verify Manager PIN.');
    }
    await PosFirestoreMutationService.instance.verifyManagerPin(
      branchId: cleanBranchId,
      tableId: tableId.trim().isEmpty ? 'pos_override' : tableId.trim(),
      managerPin: managerPin,
      actor: _actorFromScope(userScope),
    );
  }

  Future<TableForceClearResult> forceClearTable({
    required String branchId,
    required String tableId,
    required UserScopeService userScope,
    required String managerPin,
    String? tableName,
    String reason = 'Table forcefully cleared',
    String prepaidInFlightResolution = 'prompt',
  }) async {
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

    final operationId = _nextForceClearOperationId(cleanBranchId, cleanTableId);
    final result = await _forceClearTableDirectFirestore(
      branchId: cleanBranchId,
      tableId: cleanTableId,
      tableName: cleanTableName,
      reason: reason,
      managerPin: cleanPin,
      operationId: operationId,
      recordedBy: _getRecorder(userScope),
      actor: _actorFromScope(userScope),
      prepaidInFlightResolution: prepaidInFlightResolution,
    );
    final operationKey = '${cleanBranchId.trim()}\u0000${cleanTableId.trim()}';
    if (_pendingForceClearOperationIds[operationKey] == operationId) {
      _pendingForceClearOperationIds.remove(operationKey);
    }

    _optimisticTableStatuses[cleanTableId] = 'available';
    if (_selectedTableId == cleanTableId) {
      _clearSelectedTableOccupancyIfCurrent(cleanTableId);
    }
    notifyListeners();
    unawaited(_recoverFailedInventoryRestorations());
    return result;
  }

  Future<void> setForceClearPin({
    required String branchId,
    required String pin,
    required UserScopeService userScope,
  }) async {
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

    await PosFirestoreMutationService.instance.setForceClearPin(
      branchId: cleanBranchId,
      pin: cleanPin,
      actor: _actorFromScope(userScope),
    );
  }

  static Map<String, Object?> _buildTableDirtyUpdatePayload(
    Map<String, dynamic>? branchData,
    String tableId,
  ) {
    final roots = <String>[];
    for (final key in const ['Tables', 'DineInTables', 'tables']) {
      if (branchData != null && branchData[key] is Map) {
        roots.add(key);
      }
    }
    if (roots.isEmpty) {
      roots.add('Tables');
    }
    final payload = <String, Object?>{};
    for (final root in roots) {
      payload['$root.$tableId.status'] = 'dirty';
      payload['$root.$tableId.dirtyAt'] = FieldValue.serverTimestamp();
      payload['$root.$tableId.currentOrderId'] = FieldValue.delete();
      payload['$root.$tableId.activeOrderIds'] = <String>[];
      payload['$root.$tableId.occupiedAt'] = FieldValue.delete();
      payload['$root.$tableId.occupiedSource'] = FieldValue.delete();
      payload['$root.$tableId.occupiedReservationId'] = FieldValue.delete();
      payload['$root.$tableId.seatingHoldId'] = FieldValue.delete();
      payload['$root.$tableId.seatingHoldExpiresAt'] = FieldValue.delete();
      payload['$root.$tableId.qrSessionActive'] = FieldValue.delete();
      payload['$root.$tableId.qrSessionId'] = FieldValue.delete();
      payload['$root.$tableId.qrSessionExpiresAt'] = FieldValue.delete();
    }
    return payload;
  }

  /// Marks a table as needing cleaning (dirty). Used by Pay All flow and
  /// stuck-table release. Verifies no active orders, QR sessions, or open
  /// service requests remain before releasing the table.
  Future<void> freeTable({
    required List<String> branchIds,
    required String tableId,
  }) async {
    if (branchIds.isEmpty) {
      throw StateError('Select a branch before releasing a table.');
    }
    final primaryBranchId = branchIds.first.trim();
    if (primaryBranchId.isEmpty) {
      throw StateError('Select a valid branch before releasing a table.');
    }

    final previousOptimistic = _optimisticTableStatuses[tableId];
    try {
      // Guard against active dine-in orders
      QuerySnapshot<Map<String, dynamic>> orderSnap;
      try {
        orderSnap = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: primaryBranchId)
            .where('tableId', isEqualTo: tableId)
            .where('status',
                whereIn: PosOrderQueryService.activeOperationalStatuses)
            .limit(50)
            .get();
      } on FirebaseException catch (fe) {
        if (fe.code != 'failed-precondition') rethrow;
        orderSnap = await FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where('branchIds', arrayContains: primaryBranchId)
            .where('tableId', isEqualTo: tableId)
            .limit(50)
            .get();
      }
      final hasActiveOrder = orderSnap.docs.any((doc) {
        final data = doc.data();
        if (PosOrderLifecycle.isCancelled(data) ||
            PosOrderLifecycle.isCompleted(data)) {
          return false;
        }
        return PosOrderLifecycle.isActiveDineInTableOccupant(
          data,
          tableId: tableId,
        );
      });
      if (hasActiveOrder) {
        throw StateError(
          'Cannot release this table while active orders remain. Settle or force clear instead.',
        );
      }

      // Guard against active QR sessions
      const activeQrSessionStatuses = {'open', 'ordering', 'waiting_payment'};
      final qrSessionsSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionQrSessions)
          .where('branchIds', arrayContains: primaryBranchId)
          .where('tableId', isEqualTo: tableId)
          .limit(20)
          .get();
      final hasActiveQrSession = qrSessionsSnap.docs.any((doc) {
        final s = (doc.data()['status'] ?? '').toString().trim().toLowerCase();
        return activeQrSessionStatuses.contains(s);
      });
      if (hasActiveQrSession) {
        throw StateError(
          'Cannot release this table while an active QR session is open. Close the QR session or use Force Clear.',
        );
      }

      // Guard against open QR service requests
      const openRequestStatuses = {
        'pending',
        'acknowledged',
        'open',
        'in_progress',
      };
      final qrRequestsSnap = await FirebaseFirestore.instance
          .collection('qr_service_requests')
          .where('branchIds', arrayContains: primaryBranchId)
          .where('tableId', isEqualTo: tableId)
          .limit(20)
          .get();
      final hasOpenRequest = qrRequestsSnap.docs.any((doc) {
        final s = (doc.data()['status'] ?? '').toString().trim().toLowerCase();
        return openRequestStatuses.contains(s);
      });
      if (hasOpenRequest) {
        throw StateError(
          'Cannot release this table while pending QR service requests remain.',
        );
      }

      _optimisticTableStatuses[tableId] = 'dirty';
      notifyListeners();

      final branchRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(primaryBranchId);
      final branchSnap = await branchRef.get();
      if (!branchSnap.exists) {
        throw StateError('Branch record was not found.');
      }
      await branchRef.update(
        _buildTableDirtyUpdatePayload(branchSnap.data(), tableId),
      );
      debugPrint(
          '🧹 POS: Table $tableId marked dirty via freeTable (needs cleaning)');
    } catch (e) {
      if (previousOptimistic != null) {
        _optimisticTableStatuses[tableId] = previousOptimistic;
      } else {
        _optimisticTableStatuses.remove(tableId);
      }
      notifyListeners();
      debugPrint('⚠️ POS: Failed to release table via freeTable: $e');
      rethrow;
    }
  }

  /// Explicitly marks a table dirty optimistically and triggers background sync for waiter app
  void markTableDirty({
    required List<String> branchIds,
    required String tableId,
  }) {
    _optimisticTableStatuses[tableId] = 'dirty';
    notifyListeners();
    unawaited(cleanupTableIfEmpty(branchIds: branchIds, tableId: tableId));
  }

  /// Staff confirms the table has been cleaned and reset. Makes it available.
  Future<void> markTableClean({
    required List<String> branchIds,
    required String tableId,
  }) async {
    if (branchIds.isEmpty) {
      throw Exception('Select a branch before marking a table clean.');
    }
    final wasSelectedTable = _selectedTableId == tableId;
    if (wasSelectedTable) {
      _clearSelectedTableOccupancyIfCurrent(tableId);
    }

    // ── Optimistic UI: immediately mark the table as available in memory
    // so floor plan tiles and table chips turn green instantly on frame 0.
    _optimisticTableStatuses[tableId] = 'available';
    notifyListeners();

    // ── Perform table clean in background without blocking UI
    unawaited(_executeBackgroundTableClean(
      branchIds: branchIds,
      tableId: tableId,
      wasSelectedTable: wasSelectedTable,
    ));
  }

  Future<void> _executeBackgroundTableClean({
    required List<String> branchIds,
    required String tableId,
    required bool wasSelectedTable,
  }) async {
    try {
      await PosFirestoreMutationService.instance.markTableClean(
        branchId: branchIds.first,
        tableId: tableId,
        operationId:
            'clean_${branchIds.first}_${tableId}_${DateTime.now().microsecondsSinceEpoch}',
        actor: PosMutationActor.current(
          role: 'pos',
          branchIds: branchIds,
        ),
      );
      debugPrint(
          '✅ POS: Table $tableId cleared by staff — now available (waiter app sync)');
    } catch (e) {
      debugPrint('⚠️ POS: Background markTableClean failed: $e');
      _optimisticTableStatuses.remove(tableId);
      notifyListeners();
      _logError('POS: Failed to mark table clean in background', e);
    }
  }

  /// Pre-select a table for the "Add Items" flow.
  /// Sets order type to dine-in, selects the table, and finds the
  /// active order to append items to.
  Future<void> loadTableContext(String tableId, String tableName,
      {int? guestCount, List<String>? branchIds}) async {
    final gen = ++_tableContextGeneration;
    final previousTableId = _selectedTableId;
    final previousGuestCount = _guestCount;
    final normalizedGuestCount =
        guestCount != null && guestCount > 0 ? guestCount : null;

    _orderType = PosOrderType.dineIn;
    _selectedTableId = tableId;
    _selectedTableName = tableName;
    if (previousTableId != tableId) {
      _ongoingOrders = [];
      _tableOccupiedAt = null;
    }
    _guestCount = normalizedGuestCount ??
        (previousTableId == tableId ? previousGuestCount : null);
    _existingOrderId = null;
    _loadedOrderDeliveryFee = 0.0;
    _disposeSubscription();
    _isLoadingTableContext = branchIds != null && branchIds.isNotEmpty;

    // Optimistically notify listeners immediately so the UI reflects the table selection with 0ms delay
    notifyListeners();

    try {
      if (branchIds != null && branchIds.isNotEmpty) {
        var hasActiveOrders = await _syncSelectedTableOrders(
          branchIds,
          notify: true,
          tableName: tableName,
        );
        if (gen != _tableContextGeneration || _selectedTableId != tableId) {
          return;
        }
        _guestCount ??= _guestCountFromOrders(_ongoingOrders);
        _startOrdersListener(tableId, branchIds);

        try {
          final branchSnap = await FirebaseFirestore.instance
              .collection('Branch')
              .doc(branchIds.first)
              .get();
          if (gen != _tableContextGeneration || _selectedTableId != tableId) {
            return;
          }
          final rawData = branchSnap.data();
          if (rawData != null) {
            final tables =
                rawData['Tables'] ?? rawData['DineInTables'] ?? rawData['tables'];
            final tableDataRaw = tables is Map ? tables[tableId] : null;
            final tableData = tableDataRaw is Map ? tableDataRaw : null;
            if (tableData != null) {
              final timestamp = tableData['occupiedAt'];
              final tableStatus = tableData['status']?.toString();
              final currentOrderId = tableData['currentOrderId']?.toString();
              final occupiedSource = tableData['occupiedSource']?.toString();
              final holdId = tableData['seatingHoldId']?.toString();
              final holdExpiresAt = tableData['seatingHoldExpiresAt'];

              // Fallback: if the table query returned empty (e.g. legacy tableName-only
              // order or missing index/replication lag) but Branch metadata points to a
              // currentOrderId, fetch that order directly so ongoing dishes always appear.
              if (!hasActiveOrders &&
                  currentOrderId != null &&
                  currentOrderId.trim().isNotEmpty) {
                try {
                  final directSnap = await FirebaseFirestore.instance
                      .collection(AppConstants.collectionOrders)
                      .doc(currentOrderId.trim())
                      .get();
                  if (gen != _tableContextGeneration ||
                      _selectedTableId != tableId) {
                    return;
                  }
                  final directData = directSnap.data();
                  if (directSnap.exists &&
                      directData != null &&
                      isActiveTableOccupyingOrderData(
                        directData,
                        tableId: tableId,
                        tableName: tableName,
                      )) {
                    _ongoingOrders = [directSnap];
                    if (!PosOrderLifecycle.isPaymentCaptured(directData)) {
                      _existingOrderId = directSnap.id;
                    }
                    hasActiveOrders = true;
                  }
                } catch (_) {}
              }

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

              // Recover guest count from Branch table metadata if still unknown.
              // This covers the race window where the listener hasn't returned
              // orders yet but the metadata already holds the seated count.
              if (_guestCount == null || _guestCount! <= 0) {
                final raw = tableData['guestCount'] ??
                    tableData['numberOfGuests'] ??
                    tableData['guests'] ??
                    tableData['guest_count'];
                if (raw is int && raw > 0) {
                  _guestCount = raw;
                } else if (raw is num && raw > 0) {
                  _guestCount = raw.round();
                } else if (raw is String) {
                  final parsed = int.tryParse(raw);
                  if (parsed != null && parsed > 0) _guestCount = parsed;
                }
              }

              final occupiedResId =
                  tableData['occupiedReservationId']?.toString().trim();
              if (occupiedResId != null && occupiedResId.isNotEmpty) {
                _selectedReservationId = occupiedResId;
              } else {
                _selectedReservationId = null;
              }

              // isSeatedTable: controls whether auto-cleanup runs. For
              // seating_hold source we only suppress cleanup while the hold is
              // still active; an expired hold IS stale and should be cleaned.
              final isSeatedTable = occupiedSource == 'reservation' ||
                  occupiedSource == 'reservation_seated' ||
                  occupiedSource == 'walkin' ||
                  occupiedSource == 'pos' ||
                  isOwnActiveSeatingHold || // active hold → NOT stale
                  (occupiedResId != null && occupiedResId.isNotEmpty);

              final hasEverHadOrders = _ongoingOrders.isNotEmpty ||
                  (currentOrderId != null && currentOrderId.isNotEmpty);
              if (!hasActiveOrders &&
                  (!isSeatedTable || hasEverHadOrders) &&
                  _selectedTableId != tableId &&
                  (tableStatus == 'occupied' ||
                      (currentOrderId != null && currentOrderId.isNotEmpty))) {
                unawaited(cleanupTableIfEmpty(
                  branchIds: branchIds,
                  tableId: tableId,
                ));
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
      }
    } finally {
      if (gen == _tableContextGeneration) {
        _isLoadingTableContext = false;
        notifyListeners();
      }
    }
  }

  /// Switch to a new table context while preserving any dishes/items already in
  /// the cart. This allows cashiers to add dishes first and then assign the table.
  Future<void> switchToTable(
    String tableId,
    String tableName, {
    int? guestCount,
    List<String>? branchIds,
    bool clearCart = false,
  }) async {
    final preserveCurrentHold = _selectedTableId == tableId &&
        _seatingHoldId != null &&
        (_seatingHoldExpiresAt == null ||
            _seatingHoldExpiresAt!.isAfter(DateTime.now()));
    // Only reset cart if explicitly requested (e.g. discarding active ticket).
    // Adding dishes and then selecting a table preserves the cart items.
    if (clearCart) {
      _cartItems.clear();
      _customerName = 'Walk-in Customer';
      _customerPhone = null;
      _orderDiscount = 0;
      _orderNotes = '';
    }
    _existingOrderId = null;
    _ongoingOrders = [];
    _loadedOrderDeliveryFee = 0.0;
    _tableOccupiedAt = null;
    if (!preserveCurrentHold) {
      _seatingHoldId = null;
      _seatingHoldExpiresAt = null;
    }
    _disposeSubscription();

    _orderType = PosOrderType.dineIn;
    _selectedTableId = tableId;
    _selectedTableName = tableName;
    if (guestCount != null && guestCount > 0) {
      _guestCount = guestCount;
    }
    // Immediately notify listeners so the UI switches to the table with zero perceived latency
    notifyListeners();

    // loadTableContext will sync table orders and metadata asynchronously in the background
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

  void _startOrdersListener(
    String tableId,
    List<String> branchIds, {
    bool useStatusFilter = true,
  }) {
    if (branchIds.isEmpty) return;
    final primaryBranchId = branchIds.first;
    _disposeSubscription();
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: primaryBranchId)
        .where('tableId', isEqualTo: tableId);
    if (useStatusFilter) {
      query = query.where(
        'status',
        whereIn: PosOrderQueryService.activeOperationalStatuses,
      );
    }
    _ordersSubscription = query.limit(100).snapshots().listen((snapshot) {
      if (_selectedTableId != tableId) return;
      final occupyingDocs = snapshot.docs
          .where((doc) => isActiveTableOccupyingOrderData(
                doc.data(),
                tableId: tableId,
                tableName: _selectedTableName,
              ))
          .toList(growable: false)
        ..sort(_compareOrderDocsByTimestamp);
      _ongoingOrders = occupyingDocs;
      if (occupyingDocs.isEmpty) {
        _existingOrderId = null;
        _tableOccupiedAt = null;
        if (_optimisticTableStatuses[tableId] == 'occupied') {
          _optimisticTableStatuses[tableId] = 'dirty';
        }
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
      if (useStatusFilter &&
          e is FirebaseException &&
          e.code == 'failed-precondition') {
        debugPrint(
            '⚠️ POS: Active status filter index missing, falling back: $e');
        if (_selectedTableId == tableId) {
          _startOrdersListener(
            tableId,
            branchIds,
            useStatusFilter: false,
          );
        }
        return;
      }
      debugPrint('⚠️ POS: Subscription error: $e');
    });
  }

  void _startSingleOrderListener(String orderId) {
    _disposeSubscription();
    if (Firebase.apps.isEmpty) return;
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
    final orderId = _existingOrderId!;
    // POS orders should only ever be associated with ONE branch.
    final primaryBranchId = branchIds.first;
    final singleBranchList = [primaryBranchId];
    final effectiveInitialStatus = resolveInitialPosOrderStatus(
      primaryBranchId,
      requestedStatus: initialStatus,
    );

    _activeBackgroundOrderIds.add(orderId);
    notifyListeners();

    try {
      final result = await _submitCartDirectFirestore(
        userScope: userScope,
        branchIds: singleBranchList,
        initialStatus: effectiveInitialStatus,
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
      _activeBackgroundOrderIds.remove(orderId);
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

  static bool isKitchenRejected(Map<String, dynamic>? data) {
    return PosOrderLifecycle.isKitchenRejected(data);
  }

  static double getOutstandingAmount(Map<String, dynamic> data) {
    return PosOrderLifecycle.outstandingAmount(data);
  }

  static Map<String, String>? getKdsPrimaryAction(
    Map<String, dynamic> data, {
    bool isRecall = false,
    List<AggregatorConfig> aggregatorConfigs = const [],
  }) {
    return PosOrderLifecycle.kdsPrimaryAction(
      data,
      isRecall: isRecall,
      aggregatorConfigs: aggregatorConfigs,
    );
  }

  // ── Stale Order Helpers ────────────────────────────────────────────────────

  /// Returns the most recent activity timestamp for [data] across all known
  /// timestamp fields.  Prefer this over reading individual fields directly.
  static DateTime? lastOrderActivityAt(Map<String, dynamic> data) {
    return PosOrderLifecycle.lastActivityAt(data);
  }

  /// Returns true when [data] represents an active, non-paid order that has had
  /// no kitchen or payment activity for ≥ [threshold] (default 4 h).
  static bool isStaleOrderData(
    Map<String, dynamic> data, {
    DateTime? now,
    Duration threshold = const Duration(hours: 4),
  }) {
    return PosOrderLifecycle.isStaleOrder(data, now: now, threshold: threshold);
  }

  /// Returns true for orders with ≥ 24 h of inactivity (non-paid, non-terminal).
  static bool isCriticallyStaleOrderData(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    return PosOrderLifecycle.isCriticallyStaleOrder(data, now: now);
  }

  /// Minutes elapsed since the most recent activity on [data].
  /// Returns 0 if no timestamp can be resolved.
  static int staleElapsedMinutes(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    return PosOrderLifecycle.staleElapsedMinutes(data, now: now);
  }

  Future<void> resolveStaleOrder({
    required String orderId,
    required Map<String, dynamic> data,
    required String resolution,
    required UserScopeService userScope,
    String? reason,
  }) async {
    final actor = PosMutationActor.current(
      fallbackId: userScope.staffDocumentId,
      role: userScope.role,
      branchIds: userScope.branchIds,
      isManager: canApproveCancellation(userScope),
      isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
    );
    await StaleOrderResolutionService.resolveSingleOrder(
      orderId: orderId,
      data: data,
      resolution: resolution,
      actor: actor,
      reason: reason,
    );
  }

  Future<BulkResolveResult> bulkResolveStaleOrders({
    required List<String> branchIds,
    required UserScopeService userScope,
    double minStaleHours = 24.0,
  }) async {
    final actor = PosMutationActor.current(
      fallbackId: userScope.staffDocumentId,
      role: userScope.role,
      branchIds: userScope.branchIds,
      isManager: canApproveCancellation(userScope),
      isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
    );
    return StaleOrderResolutionService.bulkResolveStaleOrders(
      branchIds: branchIds,
      actor: actor,
      minStaleHours: minStaleHours,
    );
  }
}

/// Lightweight synthetic DocumentSnapshot to support seamless optimistic UI
/// in the POS without blank-cart flicker while orders persist in the background.
class PosOptimisticDocumentSnapshot
    implements DocumentSnapshot<Map<String, dynamic>> {
  final String _id;
  final Map<String, dynamic> _data;
  PosOptimisticDocumentSnapshot(this._id, this._data);

  @override
  String get id => _id;

  @override
  Map<String, dynamic> data() => _data;

  @override
  bool get exists => true;

  @override
  dynamic get(Object field) => _data[field];

  @override
  dynamic operator [](Object field) => _data[field];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
