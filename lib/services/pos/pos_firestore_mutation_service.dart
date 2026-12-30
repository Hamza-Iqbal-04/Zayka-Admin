import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../../Screens/core/ConnectionUtils.dart';
import '../../utils/app_logger.dart';
import '../../utils/display_name_formatter.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import 'pos_direct_write_guard.dart';
import 'pos_models.dart';
import 'pos_money.dart';
import 'pos_order_lifecycle.dart';
import 'pos_order_settings_service.dart';
import 'reservation_service.dart';
import 'bulk_order_service.dart';
import '../../Widgets/RiderAssignment.dart';
import '../inventory/inventory_service.dart';
import '../promotions/discount_engine.dart';
import '../aggregators/aggregator_service.dart';
import 'offline_pos_storage_queue.dart';

List<String> _stringList(dynamic value) =>
    PosFirestoreMutationService._stringList(value);

List<String> _normalizeIds(Iterable<String> ids) =>
    PosFirestoreMutationService._normalizeIds(ids);

class ManagerPinApproval {
  final String? uid;
  final String? name;
  final String? email;
  final String? role;
  final int? verifiedAtMs;

  const ManagerPinApproval({
    this.uid,
    this.name,
    this.email,
    this.role,
    this.verifiedAtMs,
  });

  String get displayLabel {
    final cleanName = (name ?? '').trim();
    final cleanEmail = (email ?? '').trim();
    if (cleanName.isNotEmpty) return DisplayNameFormatter.fromEmailOrName(cleanName);
    if (cleanEmail.isNotEmpty) return DisplayNameFormatter.fromEmailOrName(cleanEmail);
    return 'Verified MOD (PIN)';
  }

  factory ManagerPinApproval.fromMap(Map<String, dynamic> data) {
    final uid = data['approverUid']?.toString().trim();
    final name = data['approverName']?.toString().trim();
    final email = data['approverEmail']?.toString().trim();
    final role = data['approverRole']?.toString().trim();
    final verifiedAt = (data['verifiedAtMs'] as num?)?.toInt();
    return ManagerPinApproval(
      uid: (uid != null && uid.isNotEmpty) ? uid : null,
      name: (name != null && name.isNotEmpty) ? name : null,
      email: (email != null && email.isNotEmpty) ? email : null,
      role: (role != null && role.isNotEmpty) ? role : null,
      verifiedAtMs: verifiedAt,
    );
  }
}

class PosSubmitResult {
  final String orderId;
  final List<String> orderIds;
  final List<String> keepOpenOrderIds;
  final bool offlineQueued;
  final bool appended;
  final bool alreadyHandled;
  final int addOnRound;

  const PosSubmitResult({
    required this.orderId,
    required this.orderIds,
    this.keepOpenOrderIds = const <String>[],
    this.offlineQueued = false,
    this.appended = false,
    this.alreadyHandled = false,
    this.addOnRound = 1,
  });

  Map<String, dynamic> toMap() => {
        'orderId': orderId,
        'orderIds': orderIds,
        'keepOpenOrderIds': keepOpenOrderIds,
        'offlineQueued': offlineQueued,
        'appended': appended,
        'alreadyHandled': alreadyHandled,
        'addOnRound': addOnRound,
      };

  static PosSubmitResult fromMap(Map<String, dynamic> data) {
    final orderId = data['orderId']?.toString() ?? '';
    return PosSubmitResult(
      orderId: orderId,
      orderIds: _stringList(data['orderIds']).isNotEmpty
          ? _stringList(data['orderIds'])
          : (orderId.isEmpty ? const <String>[] : <String>[orderId]),
      keepOpenOrderIds: _stringList(data['keepOpenOrderIds']),
      offlineQueued: data['offlineQueued'] == true,
      appended: data['appended'] == true,
      alreadyHandled: data['alreadyHandled'] == true,
      addOnRound: (data['addOnRound'] as num?)?.toInt() ?? 1,
    );
  }
}

class PosPaymentFinalizeResult {
  final List<String> finalizedOrderIds;
  final List<String> alreadyPaidOrderIds;
  final bool offlineQueued;
  final bool alreadyHandled;

  const PosPaymentFinalizeResult({
    required this.finalizedOrderIds,
    this.alreadyPaidOrderIds = const <String>[],
    this.offlineQueued = false,
    this.alreadyHandled = false,
  });

  Map<String, dynamic> toMap() => {
        'finalizedOrderIds': finalizedOrderIds,
        'alreadyPaidOrderIds': alreadyPaidOrderIds,
        'offlineQueued': offlineQueued,
        'alreadyHandled': alreadyHandled,
      };

  static PosPaymentFinalizeResult fromMap(Map<String, dynamic> data) =>
      PosPaymentFinalizeResult(
        finalizedOrderIds: _stringList(data['finalizedOrderIds']),
        alreadyPaidOrderIds: _stringList(data['alreadyPaidOrderIds']),
        offlineQueued: data['offlineQueued'] == true,
        alreadyHandled: data['alreadyHandled'] == true,
      );
}

class PosMutationActor {
  final String id;
  final String uid;
  final String email;
  final String name;
  final String role;
  final List<String> branchIds;
  final bool isManager;
  final bool isSuperAdmin;

  const PosMutationActor({
    required this.id,
    this.uid = '',
    this.email = '',
    this.name = '',
    this.role = '',
    this.branchIds = const <String>[],
    this.isManager = false,
    this.isSuperAdmin = false,
  });

  factory PosMutationActor.current({
    String? fallbackId,
    String? role,
    List<String> branchIds = const <String>[],
    bool isManager = false,
    bool isSuperAdmin = false,
  }) {
    final user = FirebaseAuth.instance.currentUser;
    final email = user?.email ?? '';
    final id = (fallbackId ?? '').trim().isNotEmpty
        ? fallbackId!.trim()
        : (email.isNotEmpty ? email : (user?.uid ?? 'pos_staff'));
    return PosMutationActor(
      id: id,
      uid: user?.uid ?? '',
      email: email,
      name: user?.displayName ?? id,
      role: role ?? '',
      branchIds: _normalizeIds(branchIds),
      isManager: isManager,
      isSuperAdmin: isSuperAdmin,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'uid': uid,
        'email': email,
        'name': name,
        'role': role,
        'branchIds': branchIds,
        'isManager': isManager,
        'isSuperAdmin': isSuperAdmin,
      };
}

class PosTableActionException implements Exception {
  final String reason;
  final String message;
  final String? code;
  final String? operationId;
  final Map<String, dynamic>? details;

  const PosTableActionException({
    required this.reason,
    required this.message,
    this.code,
    this.operationId,
    this.details,
  });

  @override
  String toString() => message;
}

class PosFirestoreMutationService {
  PosFirestoreMutationService({
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _functions = functions;

  static final PosFirestoreMutationService instance =
      PosFirestoreMutationService();

  static const String operationsCollection = 'pos_client_operations';
  static const String inventoryOutboxCollection = 'pos_inventory_outbox';
  static const String auditCollection = 'pos_audit_events';
  static const String forceClearAttemptsCollection =
      'pos_force_clear_pin_attempts';
  static const Duration writeTimeout = Duration(seconds: 30);
  static double get _currencyEpsilon =>
      PosMoney.globalDecimalPlaces == 3 ? 0.001 : 0.01;
  // Leave room for the branch, operation, and audit writes in Firestore's
  // 500-write transaction limit.
  static const int _maxForceClearLinkedDocuments = 450;

  final FirebaseFirestore _db;
  final FirebaseFunctions? _functions;

  FirebaseFunctions get _cloudFunctions =>
      _functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  CollectionReference<Map<String, dynamic>> get _orders =>
      _db.collection(AppConstants.collectionOrders);

  CollectionReference<Map<String, dynamic>> get _operations =>
      _db.collection(operationsCollection);

  DocumentReference<Map<String, dynamic>> _outboxRef(String orderId) =>
      _db.collection(inventoryOutboxCollection).doc(orderId);

  static Map<String, dynamic> _inventoryOutboxPayload({
    required String orderId,
    required List<String> branchIds,
    required String action,
    required String operationId,
    required PosMutationActor actor,
  }) {
    final normalizedBranches = _normalizeIds(branchIds);
    return {
      'orderId': orderId,
      'branchIds': normalizedBranches,
      'action': action,
      'status': 'pending',
      'attempts': 0,
      'operationId': operationId,
      'recordedBy': actor.name.isNotEmpty ? actor.name : actor.id,
      'actorUid': actor.uid,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  Future<PosSubmitResult> submitOrder({
    required Map<String, dynamic> orderData,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
    List<String> existingOrderIds = const <String>[],
    String? newOrderId,
    bool allowOfflineQueuing = true,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanOperationId = _operationDocId(operationId);
    if (cleanBranchId.isEmpty) {
      throw StateError('Select a branch before submitting POS orders.');
    }
    if (cleanOperationId.isEmpty) {
      throw StateError('POS operation id is required.');
    }
    orderData['branchId'] = cleanBranchId;
    orderData['orderOperationId'] = cleanOperationId;
    orderData['lastOrderOperationId'] = cleanOperationId;

    PosDirectWriteGuard.requireSubmit(
      branchId: cleanBranchId,
      operationId: cleanOperationId,
      actor: actor,
      orderData: orderData,
    );

    final online = await _hasInternet();
    if (online) {
      try {
        final onlineResult = await _submitOrderOnline(
          orderData: orderData,
          branchId: cleanBranchId,
          operationId: cleanOperationId,
          actor: actor,
          existingOrderIds: existingOrderIds,
          newOrderId: newOrderId,
        ).timeout(writeTimeout);
        final vaultId =
            (orderData['localVaultId'] ?? orderData['offlineVaultId'])
                ?.toString()
                .trim();
        if (!onlineResult.offlineQueued &&
            onlineResult.orderId.trim().isNotEmpty &&
            vaultId != null &&
            vaultId.isNotEmpty) {
          try {
            await OfflinePosStorageQueue.removeOrder(vaultId);
          } catch (vaultErr) {
            AppLogger.warning(
              'OfflinePosVault: failed to remove confirmed online order $vaultId: $vaultErr',
            );
          }
        }
        return onlineResult;
      } catch (error, stackTrace) {
        if (!_isOfflineLike(error)) rethrow;
        if (!allowOfflineQueuing) {
          throw Exception('Network connection lost. Offline ordering is not permitted for this operation.');
        }
        AppLogger.error('POS submit falling back to offline ledger', error: error, stackTrace: stackTrace);
      }
    } else if (!allowOfflineQueuing) {
      throw Exception('Network connection lost. Offline ordering is not permitted for this operation.');
    }

    return _submitOrderOffline(
      orderData: orderData,
      branchId: cleanBranchId,
      operationId: cleanOperationId,
      actor: actor,
      existingOrderIds: existingOrderIds,
      newOrderId: newOrderId,
    ).timeout(writeTimeout);
  }

  Future<PosSubmitResult> _submitOrderOnline({
    required Map<String, dynamic> orderData,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
    required List<String> existingOrderIds,
    String? newOrderId,
  }) async {
    final opRef = _operations.doc(operationId);
    final newOrderRef =
        newOrderId != null ? _orders.doc(newOrderId) : _orders.doc();
    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(branchId);
    final now = TimeUtils.nowQatar();
    final clientCreatedAt = Timestamp.fromDate(DateTime.now());
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final counterRef =
        _db.collection('Counters').doc('branch_${branchId}_$today');

    return _runSafeTransaction<PosSubmitResult>((tx) async {
      final existingRefs = existingOrderIds
          .map(_cleanId)
          .where((id) => id.isNotEmpty)
          .toSet()
          .map((id) => _orders.doc(id))
          .toList(growable: false);

      final willCreateNew = existingRefs.isEmpty;

      // ── Sequential reads ─────────────────────────────────────────────────
      // The Firestore Web SDK (JS) requires all reads inside a transaction to
      // be sequential. Using Future.wait() on the same transaction object
      // violates the protocol and causes cascading failures under load.
      final opSnap = await tx.get(opRef);
      final prior = _resultFromOperation<PosSubmitResult>(
        opSnap,
        PosSubmitResult.fromMap,
      );
      if (prior != null) return prior;

      final branchSnap = await tx.get(branchRef);
      final branchData = branchSnap.data();
      final isDineIn = AppConstants.isDineInOrder(
        orderData['Order_type']?.toString() ?? orderData['orderType']?.toString(),
      );
      final tableId = orderData['tableId']?.toString().trim() ?? '';
      final tableRoot = _tableRootKey(branchData, tableId: tableId);
      final rawTables = branchData?[tableRoot];
      final tables = rawTables is Map ? Map<String, dynamic>.from(rawTables) : {};
      final holdId = orderData['seatingHoldId']?.toString().trim();
      final tableData = tables[tableId] is Map ? Map<String, dynamic>.from(tables[tableId] as Map) : {};

      // Read existing order docs sequentially BEFORE seating hold check
      DocumentSnapshot<Map<String, dynamic>>? appendSnap;
      if (!willCreateNew) {
        for (final ref in existingRefs) {
          final snap = await tx.get(ref);
          if (!snap.exists) continue;
          final data = snap.data() ?? <String, dynamic>{};
          if (_canAppendToOrder(data, branchId)) {
            appendSnap = snap;
            break;
          }
        }
      }

      // Enforce Seating Hold Ownership & Expiry (allow append onto existing order)
      if (isDineIn && tableId.isNotEmpty) {
        final activeHoldId = tableData['seatingHoldId']?.toString().trim() ?? '';
        final holdExpiresAt = tableData['seatingHoldExpiresAt'];
        DateTime? holdExpiry;
        if (holdExpiresAt is Timestamp) {
          holdExpiry = holdExpiresAt.toDate();
        } else if (holdExpiresAt is num) {
          holdExpiry = DateTime.fromMillisecondsSinceEpoch(holdExpiresAt.toInt());
        }
        final holdStillValid = activeHoldId.isNotEmpty &&
            (holdExpiry == null || !DateTime.now().isAfter(holdExpiry));
        if (holdId != null && holdId.isNotEmpty) {
          if (holdStillValid && activeHoldId != holdId) {
            throw StateError('This table was just claimed by another terminal. Refresh the floor plan.');
          }
          if (holdExpiry != null && DateTime.now().isAfter(holdExpiry)) {
            throw StateError('Your table seating hold has expired. Please re-seat the table.');
          }
        } else if (holdStillValid && appendSnap == null) {
          throw StateError('This table is currently held by another staff member. Refresh the floor plan.');
        }
      }

      DocumentSnapshot<Map<String, dynamic>>? counterSnap;
      if (appendSnap == null) {
        counterSnap = await tx.get(counterRef);

        // Concurrent table conflict check on new order creation (applies to real table-linked kiosk orders too!)
        if (isDineIn && tableId.isNotEmpty) {
          final tableStatus = (tableData['status'] ?? 'available').toString().toLowerCase();
          final currentOrderId = tableData['currentOrderId']?.toString().trim();
          if (tableStatus == 'occupied' &&
              currentOrderId != null &&
              currentOrderId.isNotEmpty &&
              !existingOrderIds.contains(currentOrderId)) {
            throw StateError(
                'Table was just taken by another device (order $currentOrderId). Please reload the floor plan.');
          }
        }
      }

      final result = appendSnap != null
          ? _appendOrderInTransaction(
              tx: tx,
              orderSnap: appendSnap,
              orderData: orderData,
              branchRef: branchRef,
              tableRoot: tableRoot,
              branchId: branchId,
              operationId: operationId,
              actor: actor,
            )
          : _createOrderInTransaction(
              tx: tx,
              orderRef: newOrderRef,
              counterSnap: counterSnap!,
              orderData: orderData,
              branchRef: branchRef,
              tableRoot: tableRoot,
              branchId: branchId,
              operationId: operationId,
              actor: actor,
            );

      _writeOperation(
        tx,
        opRef,
        type: appendSnap != null ? 'order_append' : 'order_create',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: result.orderIds,
        actor: actor,
        payload: _safePayload(orderData),
        result: result.toMap(),
        clientCreatedAt: clientCreatedAt,
        isExistingOperation: opSnap.exists,
      );
      return result;
    });
  }

  PosSubmitResult _appendOrderInTransaction({
    required Transaction tx,
    required DocumentSnapshot<Map<String, dynamic>> orderSnap,
    required Map<String, dynamic> orderData,
    required DocumentReference<Map<String, dynamic>> branchRef,
    required String tableRoot,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
  }) {
    final current = orderSnap.data() ?? <String, dynamic>{};
    final currentItems = _mapList(current['items']);
    final newItems = _mapList(orderData['items']);
    if (newItems.isEmpty) {
      throw StateError('Add at least one item before submitting.');
    }

    final String currentStatus =
        current['status']?.toString() ?? AppConstants.statusPending;
    final bool isPreviousServed = currentStatus == AppConstants.statusPrepared ||
        currentStatus == AppConstants.statusServed ||
        currentStatus == AppConstants.statusPaid ||
        currentStatus == AppConstants.statusDelivered ||
        currentStatus == AppConstants.statusCollected ||
        currentStatus == 'needs_rider_assignment' ||
        currentStatus == 'rider_assigned';

    // A held unpaid kiosk order has NEVER been printed to kitchen or shown on
    // KDS yet. When the cashier adds items to it before taking payment, merge
    // them into Round 1 (single initial ticket) instead of tagging them as a
    // Round-2 add-on so KOT and KDS include ALL items (original + added).
    final bool isHeldUnpaidKiosk =
        PosOrderLifecycle.isUnpaidKioskOrder(current) ||
            (PosOrderLifecycle.isKioskOrder(current) &&
                currentStatus == AppConstants.statusPending &&
                !PosOrderLifecycle.isPaymentCaptured(current));

    final int currentAddOnRound = _intValue(current['addOnRound'], fallback: 0);
    final int nextAddOnRound = isHeldUnpaidKiosk ? 1 : (currentAddOnRound + 1);
    final String nextAddOnRevision =
        DateTime.now().microsecondsSinceEpoch.toString();

    // Mark previous items as completed only if the prior round has already been
    // prepared/served. If Round 1 is still cooking (pending/preparing), keep it
    // uncompleted & unlockable so chefs can still bump Round 1 dishes cleanly.
    final int existingPrevCount =
        _intValue(current['previousItemCount'], fallback: 0);
    final int lockedPrevCount = isHeldUnpaidKiosk
        ? 0
        : (isPreviousServed
            ? currentItems.length
            : (existingPrevCount > 0 && existingPrevCount <= currentItems.length
                ? existingPrevCount
                : 0));

    final List<Map<String, dynamic>> updatedCurrentItems =
        currentItems.map((item) {
      if (!isHeldUnpaidKiosk && isPreviousServed) {
        return {
          ...item,
          'kdsCompleted': true,
          'completed': true,
        };
      }
      return item;
    }).toList();

    final taggedNewItems = newItems.map((item) {
      if (isHeldUnpaidKiosk) {
        return Map<String, dynamic>.from(item);
      }
      return {
        ...item,
        'isAddOnItem': true,
        'addOnRound': nextAddOnRound,
      };
    }).toList();

    final nextItems = <Map<String, dynamic>>[
      ...updatedCurrentItems,
      ...taggedNewItems,
    ];
    final nextSubtotal = _roundMoney(
      _money(current['subtotal']) + _money(orderData['subtotal']),
    );
    final currentDiscount = DiscountEngine.resolveOrderDiscount(current);
    final addedDiscount = DiscountEngine.resolveOrderDiscount(orderData);
    final nextDiscount = _roundMoney(currentDiscount + addedDiscount);
    final currentDiscPct = _money(current['discountPercent']);
    final addedDiscPct = _money(orderData['discountPercent']);
    final nextDiscPct =
        (currentDiscPct > 0 && (currentDiscPct - addedDiscPct).abs() < 0.001)
            ? currentDiscPct
            : 0.0;
    final nextTotal = _roundMoney(
      _money(current['totalAmount']) + _money(orderData['totalAmount']),
    );
    final addedDeliveryFee = _money(orderData['deliveryFee']);
    final addedExclusiveTax = _money(orderData['exclusiveTaxAmount']);
    final addedInclusiveTax = _money(orderData['inclusiveTaxAmount']);
    final addedTax = _money(orderData['taxAmount']);
    final nextItemCount = _itemCount(nextItems);
    final paidAmount = PosOrderLifecycle.paidAmountFromData(current);
    final remainingDue =
        _roundMoney((nextTotal - paidAmount).clamp(0.0, double.infinity));
    final isFullyPaid = remainingDue <= _currencyEpsilon;

    final DateTime nowQatar = TimeUtils.nowQatar();
    final bool isPurePosOrder = PosOrderLifecycle.isPosOrder(current) &&
        !PosOrderLifecycle.isKioskOrder(current) &&
        !PosOrderLifecycle.isUnpaidKioskOrder(current) &&
        !PosOrderLifecycle.isQrOrder(current) &&
        current['isAggregatorOrder'] != true &&
        current['isAggregator'] != true &&
        current['aggregatorName'] == null;
    final PosAutoAcceptConfig autoCfg =
        PosOrderSettingsService.instance.resolveForBranch(branchId);
    final bool directPreparingOnReopen =
        isPreviousServed && isPurePosOrder && !autoCfg.autoAcceptEnabled;
    final DateTime autoAcceptDeadline = nowQatar.add(autoCfg.delay);

    final completedSync = _syncCompletedLists(nextItems);

    final String newStatus = isPreviousServed
        ? (directPreparingOnReopen
            ? AppConstants.statusPreparing
            : AppConstants.statusPending)
        : currentStatus;

    final updatePayload = <String, dynamic>{
      'items': nextItems,
      'subtotal': nextSubtotal,
      'discount': nextDiscount,
      if (addedDiscount > 0)
        'discountBreakdown': () {
          final existingBreakdown = current['discountBreakdown'] is Map
              ? Map<String, dynamic>.from(current['discountBreakdown'] as Map)
              : <String, dynamic>{};
          if (existingBreakdown.isNotEmpty) {
            final currentManual = _money(existingBreakdown['manual']);
            existingBreakdown['manual'] =
                _roundMoney(currentManual + addedDiscount);
            return existingBreakdown;
          }
          return <String, dynamic>{'manual': nextDiscount};
        }(),
      if (addedDiscount > 0 || (currentDiscPct > 0 && nextDiscPct == 0.0))
        'discountPercent': nextDiscPct,
      'totalAmount': nextTotal,
      if (addedDeliveryFee > 0)
        'deliveryFee':
            _roundMoney(_money(current['deliveryFee']) + addedDeliveryFee),
      if (addedExclusiveTax > 0)
        'exclusiveTaxAmount': _roundMoney(
            _money(current['exclusiveTaxAmount']) + addedExclusiveTax),
      if (addedInclusiveTax > 0)
        'inclusiveTaxAmount': _roundMoney(
            _money(current['inclusiveTaxAmount']) + addedInclusiveTax),
      if (addedTax > 0) ...{
        'taxAmount': _roundMoney(_money(current['taxAmount']) + addedTax),
        'tax': _roundMoney(
            _money(current['tax'] ?? current['taxAmount']) + addedTax),
      },
      'itemCount': nextItemCount,
      'status': newStatus,
      'balanceDue': remainingDue,
      'isPaid': isFullyPaid,
      'paymentStatus': isFullyPaid
          ? PosOrderLifecycle.paymentPaid
          : (PosOrderLifecycle.paidAmountFromData(current) > 0
              ? PosOrderLifecycle.paymentPartial
              : PosOrderLifecycle.paymentUnpaid),

      // Add-on metadata (kept at Round 1 for pre-payment kiosk merges so KOT
      // prints every item in the combined order).
      'hasActiveAddOns': !isHeldUnpaidKiosk,
      if (!isHeldUnpaidKiosk) 'addOnSubmittedAt': FieldValue.serverTimestamp(),
      if (isHeldUnpaidKiosk) 'kioskMergedPrePayment': true,
      'previousItemCount': lockedPrevCount,
      'addOnRound': nextAddOnRound,
      'addOnRevision': nextAddOnRevision,

      // Sync completed root collections
      'completedItems': completedSync['completedItems'],
      'completedItemLineIds': completedSync['completedItemLineIds'],

      'lastUpdated': FieldValue.serverTimestamp(),
      'lastOrderOperationId': operationId,
      'posOperationIds': FieldValue.arrayUnion([operationId]),
      'offlineUpdated': false,
      'offlineSyncStatus': 'synced',
      if (isFullyPaid && current['kioskUnpaid'] == true)
        'kioskUnpaid': FieldValue.delete()
      else if (!isFullyPaid &&
          (current['kioskUnpaid'] == true ||
              PosOrderLifecycle.isKioskOrder(current)))
        'kioskUnpaid': true,
    };

    if (isPreviousServed) {
      final keepKioskPending = !isFullyPaid &&
          (current['kioskUnpaid'] == true ||
              PosOrderLifecycle.isKioskOrder(current));
      if (keepKioskPending) {
        updatePayload['orderStatus'] =
            PosOrderLifecycle.normalizeOrderStage(AppConstants.statusPending);
        updatePayload['kitchenDecisionStatus'] = 'awaiting_payment';
        updatePayload['isAutoAccepted'] = false;
        updatePayload['autoAcceptEnabled'] = false;
        updatePayload['autoAcceptDeadline'] = FieldValue.delete();
        updatePayload['pendingAt'] = FieldValue.serverTimestamp();
      } else if (directPreparingOnReopen) {
        updatePayload['orderStatus'] =
            PosOrderLifecycle.normalizeOrderStage(AppConstants.statusPreparing);
        updatePayload['kitchenDecisionStatus'] =
            PosOrderLifecycle.kitchenDecisionAccepted;
        updatePayload['isAutoAccepted'] = true;
        updatePayload['autoAcceptEnabled'] = false;
        updatePayload['autoAcceptSeconds'] = autoCfg.autoAcceptSeconds;
        updatePayload['autoAcceptDeadline'] = FieldValue.delete();
        updatePayload['acceptedAt'] = FieldValue.serverTimestamp();
        updatePayload['acceptedBy'] = 'pos_auto_accept';
        updatePayload['kdsActive'] = true;
        updatePayload['timestamps.${AppConstants.statusPreparing}'] =
            FieldValue.serverTimestamp();
      } else {
        updatePayload['orderStatus'] =
            PosOrderLifecycle.normalizeOrderStage(AppConstants.statusPending);
        updatePayload['kitchenDecisionStatus'] =
            PosOrderLifecycle.kitchenDecisionPending;
        updatePayload['isAutoAccepted'] = false;
        updatePayload['autoAcceptEnabled'] = true;
        updatePayload['autoAcceptSeconds'] = autoCfg.autoAcceptSeconds;
        updatePayload['autoAcceptDeadline'] =
            Timestamp.fromDate(autoAcceptDeadline);
        updatePayload['pendingAt'] = FieldValue.serverTimestamp();
      }
      updatePayload['preparedAt'] = FieldValue.delete();
      updatePayload['timestamps.prepared'] = FieldValue.delete();
      updatePayload['servedAt'] = FieldValue.delete();
      updatePayload['timestamps.served'] = FieldValue.delete();
      updatePayload['completedAt'] = FieldValue.delete();
    }

    tx.update(orderSnap.reference, updatePayload);

    // Enqueue inventory adjustment for Round 2+ / add-on items so they are deducted
    // even if Round 1 already marked inventoryDeducted = true.
    final addedLineIds = taggedNewItems
        .map((item) => (item['lineId'] ?? '').toString().trim())
        .where((id) => id.isNotEmpty)
        .toList();
    tx.set(
      _outboxRef(orderSnap.id),
      {
        ..._inventoryOutboxPayload(
          orderId: orderSnap.id,
          action: 'deduct',
          branchIds: <String>[branchId],
          operationId: operationId,
          actor: actor,
        ),
        'isAdjustment': true,
        'batchKey': isHeldUnpaidKiosk
            ? 'kiosk_prepay_merge_$nextAddOnRevision'
            : 'addon_r$nextAddOnRound',
        if (addedLineIds.isNotEmpty) 'lineIds': addedLineIds,
      },
      SetOptions(merge: true),
    );

    _occupyTableIfNeeded(
      tx: tx,
      branchRef: branchRef,
      tableRoot: tableRoot,
      branchId: branchId,
      orderId: orderSnap.id,
      data: {...current, ...orderData},
      actor: actor,
      operationId: operationId,
      reason: 'pos_direct_append',
    );

    return PosSubmitResult(
      orderId: orderSnap.id,
      orderIds: <String>[orderSnap.id],
      appended: true,
      addOnRound: nextAddOnRound,
    );
  }

  PosSubmitResult _createOrderInTransaction({
    required Transaction tx,
    required DocumentReference<Map<String, dynamic>> orderRef,
    required DocumentSnapshot<Map<String, dynamic>> counterSnap,
    required Map<String, dynamic> orderData,
    required DocumentReference<Map<String, dynamic>> branchRef,
    required String tableRoot,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
  }) {
    final currentCounter = _intValue(counterSnap.data()?['count'], fallback: 0);
    final nextSequence = currentCounter + 1;

    final now = TimeUtils.nowQatar();
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final year = now.year.toString();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    final seqPadded = nextSequence.toString().padLeft(3, '0');
    final formatted = '$year$month$day$seqPadded';

    final payload = _canonicalOrderPayload(
      orderData,
      branchId: branchId,
      operationId: operationId,
      actor: actor,
      orderNumber: int.parse(formatted),
      offline: false,
    );

    tx.set(
        counterSnap.reference,
        {
          'count': nextSequence,
          'branchIds': [branchId],
          'date': today,
          'lastPosOperationId': operationId,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastUpdatedBy': actor.id,
        },
        SetOptions(merge: true));
    tx.set(orderRef, payload);
    if (PosOrderLifecycle.isPaymentCaptured(payload)) {
      tx.set(
        _outboxRef(orderRef.id),
        _inventoryOutboxPayload(
          orderId: orderRef.id,
          branchIds: <String>[branchId],
          action: 'deduct',
          operationId: operationId,
          actor: actor,
        ),
        SetOptions(merge: true),
      );
    }

    _occupyTableIfNeeded(
      tx: tx,
      branchRef: branchRef,
      tableRoot: tableRoot,
      branchId: branchId,
      orderId: orderRef.id,
      data: payload,
      actor: actor,
      operationId: operationId,
      reason: 'pos_direct_create',
    );

    return PosSubmitResult(
      orderId: orderRef.id,
      orderIds: <String>[orderRef.id],
      appended: false,
      addOnRound: 1,
    );
  }

  Future<PosSubmitResult> _submitOrderOffline({
    required Map<String, dynamic> orderData,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
    required List<String> existingOrderIds,
    String? newOrderId,
  }) async {
    final opRef = _operations.doc(operationId);
    final prior = await _readLocalOperationResult(
      opRef,
      PosSubmitResult.fromMap,
    );
    if (prior != null) return prior;

    final batch = _db.batch();
    final cleanExisting = existingOrderIds.map(_cleanId).where((id) {
      return id.isNotEmpty;
    }).toList(growable: false);
    final orderId = cleanExisting.isNotEmpty
        ? cleanExisting.first
        : (newOrderId ?? 'offline_${_operationDocId(operationId)}');
    int offlineRound = 1;
    final orderRef = _orders.doc(orderId);

    if (cleanExisting.isNotEmpty) {
      Map<String, dynamic> current = {};
      try {
        final snap = await orderRef.get(const GetOptions(source: Source.cache));
        if (snap.exists) {
          current = snap.data() ?? {};
        }
      } catch (e, stackTrace) {
        AppLogger.error('Offline append: failed to fetch cached order', error: e, stackTrace: stackTrace);
      }

      final currentItems = _mapList(current['items']);
      final newItems = _mapList(orderData['items']);
      final DateTime nowQatar = TimeUtils.nowQatar();
      final PosAutoAcceptConfig autoCfg =
          PosOrderSettingsService.instance.resolveForBranch(branchId);
      final DateTime autoAcceptDeadline = nowQatar.add(autoCfg.delay);
      final bool isPurePosOffline = (current.isEmpty
              ? PosOrderLifecycle.isPosOrder(orderData)
              : PosOrderLifecycle.isPosOrder(current)) &&
          !PosOrderLifecycle.isKioskOrder(current) &&
          !PosOrderLifecycle.isUnpaidKioskOrder(current) &&
          !PosOrderLifecycle.isQrOrder(current) &&
          current['isAggregatorOrder'] != true &&
          current['isAggregator'] != true &&
          current['aggregatorName'] == null;
      final bool directPreparingOffline =
          isPurePosOffline && !autoCfg.autoAcceptEnabled;

      if (currentItems.isNotEmpty) {
        final String currentStatus =
            current['status']?.toString() ?? AppConstants.statusPending;
        final bool isPreviousServed =
            currentStatus == AppConstants.statusServed ||
                currentStatus == AppConstants.statusPrepared ||
                currentStatus == AppConstants.statusPaid ||
                currentStatus == AppConstants.statusCollected ||
                currentStatus == 'ready' ||
                currentStatus == 'completed';

        final List<Map<String, dynamic>> updatedCurrentItems =
            currentItems.map((item) {
          if (isPreviousServed) {
            return {
              ...item,
              'kdsCompleted': true,
              'completed': true,
            };
          }
          return item;
        }).toList();

        final nextItems = <Map<String, dynamic>>[
          ...updatedCurrentItems,
          ...newItems,
        ];
        final nextSubtotal = _roundMoney(
          _money(current['subtotal']) + _money(orderData['subtotal']),
        );
        final currentDiscount = DiscountEngine.resolveOrderDiscount(current);
        final addedDiscount = DiscountEngine.resolveOrderDiscount(orderData);
        final nextDiscount = _roundMoney(currentDiscount + addedDiscount);
        final currentDiscPct = _money(current['discountPercent']);
        final addedDiscPct = _money(orderData['discountPercent']);
        final nextDiscPct = (currentDiscPct > 0 &&
                (currentDiscPct - addedDiscPct).abs() < 0.001)
            ? currentDiscPct
            : 0.0;
        final nextTotal = _roundMoney(
          _money(current['totalAmount']) + _money(orderData['totalAmount']),
        );
        final nextItemCount = _itemCount(nextItems);

        final bool isHeldUnpaidKioskOffline =
            PosOrderLifecycle.isUnpaidKioskOrder(current) ||
                (PosOrderLifecycle.isKioskOrder(current) &&
                    currentStatus == AppConstants.statusPending &&
                    !PosOrderLifecycle.isPaymentCaptured(current));
        final int currentAddOnRound =
            _intValue(current['addOnRound'], fallback: 0);
        final int nextAddOnRound =
            isHeldUnpaidKioskOffline ? 1 : (currentAddOnRound + 1);
        offlineRound = nextAddOnRound;
        final String nextAddOnRevision =
            DateTime.now().microsecondsSinceEpoch.toString();
        final paidAmount = PosOrderLifecycle.paidAmountFromData(current);
        final remainingDue =
            _roundMoney((nextTotal - paidAmount).clamp(0.0, double.infinity));
        final isFullyPaid = remainingDue <= _currencyEpsilon;

        final completedSync = _syncCompletedLists(nextItems);

        final String newStatus = isPreviousServed
            ? (directPreparingOffline
                ? AppConstants.statusPreparing
                : AppConstants.statusPending)
            : currentStatus;

        final updatePayload = <String, dynamic>{
          'items': nextItems,
          'subtotal': nextSubtotal,
          'discount': nextDiscount,
          if (addedDiscount > 0 || (currentDiscPct > 0 && nextDiscPct == 0.0))
            'discountPercent': nextDiscPct,
          'totalAmount': nextTotal,
          'itemCount': nextItemCount,
          'status': newStatus,
          'balanceDue': remainingDue,
          'isPaid': isFullyPaid,
          'paymentStatus': isFullyPaid
              ? PosOrderLifecycle.paymentPaid
              : (paidAmount > 0
                  ? PosOrderLifecycle.paymentPartial
                  : PosOrderLifecycle.paymentUnpaid),
          'hasActiveAddOns': !isHeldUnpaidKioskOffline,
          if (!isHeldUnpaidKioskOffline)
            'addOnSubmittedAt': FieldValue.serverTimestamp(),
          if (isHeldUnpaidKioskOffline) 'kioskMergedPrePayment': true,
          'previousItemCount': isHeldUnpaidKioskOffline ? 0 : currentItems.length,
          'addOnRound': nextAddOnRound,
          'addOnRevision': nextAddOnRevision,
          'completedItems': completedSync['completedItems'],
          'completedItemLineIds': completedSync['completedItemLineIds'],
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastOrderOperationId': operationId,
          'posOperationIds': FieldValue.arrayUnion([operationId]),
          'offlineUpdated': true,
          'offlineSyncStatus': 'pending_upload',
        };

        if (isPreviousServed) {
          if (directPreparingOffline) {
            updatePayload['orderStatus'] = PosOrderLifecycle.normalizeOrderStage(
                AppConstants.statusPreparing);
            updatePayload['kitchenDecisionStatus'] =
                PosOrderLifecycle.kitchenDecisionAccepted;
            updatePayload['isAutoAccepted'] = true;
            updatePayload['autoAcceptEnabled'] = false;
            updatePayload['autoAcceptSeconds'] = autoCfg.autoAcceptSeconds;
            updatePayload['autoAcceptDeadline'] = FieldValue.delete();
            updatePayload['acceptedAt'] = FieldValue.serverTimestamp();
            updatePayload['acceptedBy'] = 'pos_auto_accept';
            updatePayload['kdsActive'] = true;
            updatePayload['timestamps.${AppConstants.statusPreparing}'] =
                FieldValue.serverTimestamp();
          } else {
            updatePayload['orderStatus'] = PosOrderLifecycle.normalizeOrderStage(
                AppConstants.statusPending);
            updatePayload['kitchenDecisionStatus'] =
                PosOrderLifecycle.kitchenDecisionPending;
            updatePayload['isAutoAccepted'] = false;
            updatePayload['autoAcceptEnabled'] = true;
            updatePayload['autoAcceptSeconds'] = autoCfg.autoAcceptSeconds;
            updatePayload['autoAcceptDeadline'] =
                Timestamp.fromDate(autoAcceptDeadline);
            updatePayload['pendingAt'] = FieldValue.serverTimestamp();
          }
          updatePayload['servedAt'] = FieldValue.delete();
          updatePayload['completedAt'] = FieldValue.delete();
        }

        batch.update(orderRef, updatePayload);
      } else {
        // Fallback if cached document was not found or is empty
        final addedDeliveryFee = _money(orderData['deliveryFee']);
        final addedExclusiveTax = _money(orderData['exclusiveTaxAmount']);
        final addedInclusiveTax = _money(orderData['inclusiveTaxAmount']);
        final addedTax = _money(orderData['taxAmount']);
        final addedDiscount = DiscountEngine.resolveOrderDiscount(orderData);
        batch.update(orderRef, {
          'items': FieldValue.arrayUnion(newItems),
          'subtotal': FieldValue.increment(_money(orderData['subtotal'])),
          'discount': FieldValue.increment(addedDiscount),
          if (addedDiscount > 0) 'discountPercent': 0.0,
          'totalAmount': FieldValue.increment(_money(orderData['totalAmount'])),
          if (addedDeliveryFee > 0)
            'deliveryFee': FieldValue.increment(addedDeliveryFee),
          if (addedExclusiveTax > 0)
            'exclusiveTaxAmount': FieldValue.increment(addedExclusiveTax),
          if (addedInclusiveTax > 0)
            'inclusiveTaxAmount': FieldValue.increment(addedInclusiveTax),
          if (addedTax > 0) ...{
            'taxAmount': FieldValue.increment(addedTax),
            'tax': FieldValue.increment(addedTax),
          },
          'balanceDue': FieldValue.increment(_money(orderData['totalAmount'])),
          'isPaid': false,
          'paymentStatus': PosOrderLifecycle.paymentUnpaid,
          'itemCount': FieldValue.increment(_itemCount(newItems)),
          'status': directPreparingOffline
              ? AppConstants.statusPreparing
              : AppConstants.statusPending,
          'orderStatus': PosOrderLifecycle.normalizeOrderStage(
            directPreparingOffline
                ? AppConstants.statusPreparing
                : AppConstants.statusPending,
          ),
          'kitchenDecisionStatus': directPreparingOffline
              ? PosOrderLifecycle.kitchenDecisionAccepted
              : PosOrderLifecycle.kitchenDecisionPending,
          'isAutoAccepted': directPreparingOffline,
          'autoAcceptEnabled': !directPreparingOffline,
          'autoAcceptSeconds': autoCfg.autoAcceptSeconds,
          if (directPreparingOffline) ...{
            'autoAcceptDeadline': FieldValue.delete(),
            'acceptedAt': FieldValue.serverTimestamp(),
            'acceptedBy': 'pos_auto_accept',
            'kdsActive': true,
          } else ...{
            'autoAcceptDeadline': Timestamp.fromDate(autoAcceptDeadline),
            'pendingAt': FieldValue.serverTimestamp(),
          },
          'servedAt': FieldValue.delete(),
          'completedAt': FieldValue.delete(),
          'hasActiveAddOns': true,
          'addOnSubmittedAt': FieldValue.serverTimestamp(),
          'addOnRound': FieldValue.increment(1),
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastOrderOperationId': operationId,
          'posOperationIds': FieldValue.arrayUnion([operationId]),
          'offlineUpdated': true,
          'offlineSyncStatus': 'pending_upload',
        });
      }
    } else {
      batch.set(
        orderRef,
        _canonicalOrderPayload(
          orderData,
          branchId: branchId,
          operationId: operationId,
          actor: actor,
          orderNumber: null,
          offline: true,
        ),
      );
    }

    final tableUpdate = _offlineTableOccupiedUpdate(
      branchId: branchId,
      orderId: orderId,
      data: orderData,
      actor: actor,
      operationId: operationId,
      reason: cleanExisting.isNotEmpty
          ? 'pos_offline_append'
          : 'pos_offline_create',
    );
    if (tableUpdate.isNotEmpty) {
      batch.set(
        _db.collection(AppConstants.collectionBranch).doc(branchId),
        tableUpdate,
        SetOptions(merge: true),
      );
    }

    final result = PosSubmitResult(
      orderId: orderId,
      orderIds: <String>[orderId],
      offlineQueued: true,
      appended: cleanExisting.isNotEmpty,
      addOnRound: cleanExisting.isNotEmpty ? offlineRound : 1,
    );

    batch.set(
      opRef,
      _operationPayload(
        operationId: operationId,
        type: cleanExisting.isNotEmpty ? 'order_append' : 'order_create',
        status: 'pending',
        branchIds: <String>[branchId],
        orderIds: result.orderIds,
        actor: actor,
        payload: _safePayload(orderData),
        result: result.toMap(),
        offlineQueued: true,
      ),
      SetOptions(merge: true),
    );
    if (PosOrderLifecycle.isPaymentCaptured(orderData)) {
      batch.set(
        _outboxRef(orderId),
        _inventoryOutboxPayload(
          orderId: orderId,
          branchIds: <String>[branchId],
          action: 'deduct',
          operationId: operationId,
          actor: actor,
        ),
        SetOptions(merge: true),
      );
    }
    await _enqueueOfflineWrite(
      batch.commit(),
      label: 'submit_offline:$operationId',
    );

    // ENTERPRISE CRASH-PROOF VAULT:
    // Persist to browser hard drive (SharedPreferences / localStorage) so that
    // browser closures, tab refreshes, PC crashes, or power cuts DO NOT lose this order!
    try {
      final double total = _money(orderData['totalAmount']);
      final items = (orderData['items'] as List?) ?? [];
      final vaultedPayload = Map<String, dynamic>.from(orderData)
        ..['orderOperationId'] = operationId;
      await OfflinePosStorageQueue.queueOrder(
        branchId: branchId,
        orderPayload: vaultedPayload,
        orderType: orderData['orderType']?.toString() ?? 'dineIn',
        tableId: orderData['tableId']?.toString(),
        tableName: orderData['tableName']?.toString(),
        customerName: orderData['customerName']?.toString(),
        customerPhone: orderData['customerPhone']?.toString(),
        totalAmount: total,
        itemCount: items.length,
        existingVaultId: orderData['localVaultId']?.toString() ??
            orderData['offlineVaultId']?.toString(),
        originalOperationId: operationId,
        existingOrderIds: cleanExisting,
      );
    } catch (e, stackTrace) {
      AppLogger.error('OfflinePosVault: failed to serialize order to disk vault',
          error: e, stackTrace: stackTrace);
    }

    return result;
  }

  Future<PosPaymentFinalizeResult> finalizePayment({
    required List<String> orderIds,
    required PosPayment payment,
    List<String> keepOpenOrderIds = const <String>[],
    required String operationId,
    required PosMutationActor actor,
    String? paymentMode,
    String? registerSessionId,
  }) async {
    final cleanOrderIds = _normalizeIds(orderIds);
    final cleanOperationId = _operationDocId(operationId);
    if (cleanOrderIds.isEmpty || cleanOrderIds.length > 20) {
      throw StateError('One to twenty payable order ids are required.');
    }
    PosDirectWriteGuard.requirePayment(
      orderIds: cleanOrderIds,
      payment: payment,
      operationId: cleanOperationId,
      actor: actor,
    );
    _assertRecordedTenderOnly(payment);

    final online = await _hasInternet();
    if (online) {
      try {
        return await _finalizePaymentOnline(
          orderIds: cleanOrderIds,
          payment: payment,
          keepOpenOrderIds: keepOpenOrderIds,
          operationId: cleanOperationId,
          actor: actor,
          paymentMode: paymentMode,
          registerSessionId: registerSessionId,
        ).timeout(writeTimeout);
      } catch (error, stackTrace) {
        if (!_isOfflineLike(error)) rethrow;
        AppLogger.error('POS payment falling back to offline ledger', error: error, stackTrace: stackTrace);
      }
    }

    return _finalizePaymentOffline(
      orderIds: cleanOrderIds,
      payment: payment,
      keepOpenOrderIds: keepOpenOrderIds,
      operationId: cleanOperationId,
      actor: actor,
      paymentMode: paymentMode,
      registerSessionId: registerSessionId,
    ).timeout(writeTimeout);
  }

  Future<PosPaymentFinalizeResult> _finalizePaymentOnline({
    required List<String> orderIds,
    required PosPayment payment,
    required List<String> keepOpenOrderIds,
    required String operationId,
    required PosMutationActor actor,
    String? paymentMode,
    String? registerSessionId,
  }) {
    final opRef = _operations.doc(operationId);
    final keepOpen = keepOpenOrderIds.toSet();
    final mode = paymentMode ?? payment.paymentMode;
    final allBranchIds = <String>{};

    return _runSafeTransaction<PosPaymentFinalizeResult>((tx) async {
      final opSnap = await tx.get(opRef);
      final prior = _resultFromOperation<PosPaymentFinalizeResult>(
        opSnap,
        PosPaymentFinalizeResult.fromMap,
      );
      if (prior != null) return prior;

      final orderRefs = orderIds.map((id) => _orders.doc(id)).toList();
      final orderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in orderRefs) {
        orderSnaps.add(await tx.get(ref));
      }

      final rows = <_PaymentOrderRow>[];
      final dueAmounts = <double>[];

      for (int i = 0; i < orderIds.length; i++) {
        final orderId = orderIds[i];
        final snap = orderSnaps[i];

        if (!snap.exists) {
          throw StateError('Order $orderId was not found.');
        }
        final data = _docDataMap(snap);
        final branchIds = _orderBranchIds(data);
        allBranchIds.addAll(branchIds);
        if (PosOrderLifecycle.isPaymentCaptured(data)) {
          rows.add(_PaymentOrderRow(
            ref: snap.reference,
            id: orderId,
            data: data,
            branchIds: branchIds,
            alreadyPaid: true,
            due: 0,
          ));
          continue;
        }
        if (PosOrderLifecycle.isCancelled(data)) {
          throw StateError('Order $orderId is already cancelled.');
        }
        final due = PosOrderLifecycle.outstandingAmount(data);
        if (due <= _currencyEpsilon) {
          throw StateError('Order $orderId has no outstanding balance.');
        }
        rows.add(_PaymentOrderRow(
          ref: snap.reference,
          id: orderId,
          data: data,
          branchIds: branchIds,
          alreadyPaid: false,
          due: due,
        ));
        dueAmounts.add(due);
      }

      if (dueAmounts.isEmpty) {
        final alreadyPaidIds = rows
            .where((row) => row.alreadyPaid)
            .map((row) => row.id)
            .toList(growable: false);
        final noopResult = PosPaymentFinalizeResult(
          finalizedOrderIds: const <String>[],
          alreadyPaidOrderIds: alreadyPaidIds,
          alreadyHandled: true,
        );
        _writeOperation(
          tx,
          opRef,
          type: 'payment_finalize',
          status: 'synced',
          branchIds: allBranchIds.toList(growable: false),
          orderIds: orderIds,
          actor: actor,
          payload: {
            'payment': payment.toMap(),
            'paymentMode': mode,
            'keepOpenOrderIds': keepOpenOrderIds,
            if (registerSessionId != null && registerSessionId.trim().isNotEmpty)
              'registerSessionId': registerSessionId.trim(),
          },
          result: noopResult.toMap(),
          isExistingOperation: opSnap.exists,
        );
        return noopResult;
      }

      final allocations = allocatePaymentAcrossAmounts(
        payment: payment,
        dueAmounts: dueAmounts,
      );
      var allocationIndex = 0;
      final finalized = <String>[];
      final alreadyPaid = <String>[];

      for (final row in rows) {
        if (row.alreadyPaid) {
          alreadyPaid.add(row.id);
          continue;
        }
        final allocation = allocations[allocationIndex++];
        final shouldFinalize = !keepOpen.contains(row.id) &&
            PosOrderLifecycle.shouldFinalizeOnPayment(row.data);
        tx.update(
          row.ref,
          _paymentUpdate(
            data: row.data,
            payment: allocation,
            paymentMode: mode,
            shouldFinalize: shouldFinalize,
            operationId: operationId,
            actor: actor,
            offline: false,
            registerSessionId: registerSessionId,
          ),
        );
        tx.set(
          _outboxRef(row.id),
          _inventoryOutboxPayload(
            orderId: row.id,
            branchIds: row.branchIds,
            action: 'deduct',
            operationId: operationId,
            actor: actor,
          ),
          SetOptions(merge: true),
        );
        finalized.add(row.id);
      }

      final result = PosPaymentFinalizeResult(
        finalizedOrderIds: finalized,
        alreadyPaidOrderIds: alreadyPaid,
      );
      _writeOperation(
        tx,
        opRef,
        type: 'payment_finalize',
        status: 'synced',
        branchIds: allBranchIds.toList(growable: false),
        orderIds: orderIds,
        actor: actor,
        payload: {
          'payment': payment.toMap(),
          'paymentMode': mode,
          'keepOpenOrderIds': keepOpenOrderIds,
          if (registerSessionId != null && registerSessionId.trim().isNotEmpty)
            'registerSessionId': registerSessionId.trim(),
        },
        result: result.toMap(),
        isExistingOperation: opSnap.exists,
      );
      return result;
    }).then((result) async {
      unawaited(_reconcileTablesForOrders(orderIds, actor: actor));
      unawaited(Future.microtask(() => _triggerInventoryDeductionForFinalizedOrders(
        orderIds: result.finalizedOrderIds,
        branchIds: allBranchIds.toList(growable: false),
        recordedBy: actor.name.isNotEmpty ? actor.name : actor.id,
      )));
      return result;
    });
  }

  Future<PosPaymentFinalizeResult> _finalizePaymentOffline({
    required List<String> orderIds,
    required PosPayment payment,
    required List<String> keepOpenOrderIds,
    required String operationId,
    required PosMutationActor actor,
    String? paymentMode,
    String? registerSessionId,
  }) async {
    final opRef = _operations.doc(operationId);
    final prior = await _readLocalOperationResult(
      opRef,
      PosPaymentFinalizeResult.fromMap,
    );
    if (prior != null) return prior;

    final rows = <_PaymentOrderRow>[];
    final dueAmounts = <double>[];
    final branchIds = <String>{};
    for (final orderId in orderIds) {
      final ref = _orders.doc(orderId);
      final snap = await ref.get(const GetOptions(source: Source.cache));
      if (!snap.exists) {
        throw StateError(
          'Order $orderId is not available offline. Open the order once while online, then retry.',
        );
      }
      final data = snap.data() ?? <String, dynamic>{};
      if (PosOrderLifecycle.isCancelled(data)) {
        throw StateError('Order $orderId is already cancelled.');
      }
      branchIds.addAll(_orderBranchIds(data));
      if (PosOrderLifecycle.isPaymentCaptured(data)) {
        rows.add(_PaymentOrderRow(
          ref: ref,
          id: orderId,
          data: data,
          branchIds: _orderBranchIds(data),
          alreadyPaid: true,
          due: 0,
        ));
        continue;
      }
      final due = PosOrderLifecycle.outstandingAmount(data);
      if (due <= _currencyEpsilon) {
        throw StateError('Order $orderId has no outstanding balance.');
      }
      rows.add(_PaymentOrderRow(
        ref: ref,
        id: orderId,
        data: data,
        branchIds: _orderBranchIds(data),
        alreadyPaid: false,
        due: due,
      ));
      dueAmounts.add(due);
    }

    if (dueAmounts.isEmpty) {
      return PosPaymentFinalizeResult(
        finalizedOrderIds: const <String>[],
        alreadyPaidOrderIds: rows
            .where((row) => row.alreadyPaid)
            .map((row) => row.id)
            .toList(growable: false),
        alreadyHandled: true,
        offlineQueued: false,
      );
    }

    final allocations =
        allocatePaymentAcrossAmounts(payment: payment, dueAmounts: dueAmounts);
    final keepOpen = keepOpenOrderIds.toSet();
    final mode = paymentMode ?? payment.paymentMode;
    final batch = _db.batch();
    var allocationIndex = 0;
    final finalized = <String>[];
    final alreadyPaid = <String>[];

    for (final row in rows) {
      if (row.alreadyPaid) {
        alreadyPaid.add(row.id);
        continue;
      }
      final allocation = allocations[allocationIndex++];
      final shouldFinalize = !keepOpen.contains(row.id) &&
          PosOrderLifecycle.shouldFinalizeOnPayment(row.data);
      batch.update(
        row.ref,
        _paymentUpdate(
          data: row.data,
          payment: allocation,
          paymentMode: mode,
          shouldFinalize: shouldFinalize,
          operationId: operationId,
          actor: actor,
          offline: true,
          registerSessionId: registerSessionId,
        ),
      );
      batch.set(
        _outboxRef(row.id),
        _inventoryOutboxPayload(
          orderId: row.id,
          branchIds: row.branchIds,
          action: 'deduct',
          operationId: operationId,
          actor: actor,
        ),
        SetOptions(merge: true),
      );
      finalized.add(row.id);
    }

    final result = PosPaymentFinalizeResult(
      finalizedOrderIds: finalized,
      alreadyPaidOrderIds: alreadyPaid,
      offlineQueued: true,
    );
    batch.set(
      opRef,
      _operationPayload(
        operationId: operationId,
        type: 'payment_finalize',
        status: 'pending',
        branchIds: branchIds.toList(growable: false),
        orderIds: orderIds,
        actor: actor,
        payload: {
          'payment': payment.toMap(),
          'paymentMode': mode,
          'keepOpenOrderIds': keepOpenOrderIds,
          if (registerSessionId != null && registerSessionId.trim().isNotEmpty)
            'registerSessionId': registerSessionId.trim(),
        },
        result: result.toMap(),
        offlineQueued: true,
      ),
      SetOptions(merge: true),
    );
    await _enqueueOfflineWrite(
      batch.commit(),
      label: 'payment_offline:$operationId',
    );
    _triggerInventoryDeductionForFinalizedOrders(
      orderIds: result.finalizedOrderIds,
      branchIds: branchIds.toList(growable: false),
      recordedBy: actor.name.isNotEmpty ? actor.name : actor.id,
    );
    return result;
  }

  void _triggerInventoryDeductionForFinalizedOrders({
    required List<String> orderIds,
    required List<String> branchIds,
    required String recordedBy,
  }) {
    for (final orderId in orderIds) {
      if (orderId.isEmpty) continue;
      unawaited(() async {
        try {
          final callable =
              _cloudFunctions.httpsCallable('posProcessInventoryOutboxNow');
          final res = await callable.call(<String, dynamic>{'orderId': orderId});
          final data = res.data;
          final status = data is Map ? data['status']?.toString() : null;
          if (status == 'completed' ||
              status == 'already_deducted' ||
              status == 'already_applied' ||
              status == 'already_completed' ||
              status == 'skipped_feature_disabled' ||
              status == 'already_skipped_feature_disabled') {
            return;
          }
        } on FirebaseFunctionsException catch (fe) {
          // Only fall back to client deduction when server callable is not yet deployed.
          if (fe.code != 'not-found' && fe.code != 'unimplemented') {
            AppLogger.error(
              'POS: Server inventory outbox processing reported error (sweep will retry)',
              error: fe,
              context: {'orderId': orderId, 'code': fe.code},
            );
            return;
          }
        } catch (e, st) {
          // If client cannot reach function, outbox doc queued in payment tx will be
          // picked up by Firestore trigger / scheduled sweep; only run client path if
          // order is still unmarked and online.
          AppLogger.error(
            'POS: Server inventory outbox callable failed unexpectedly; checking fallback',
            error: e,
            stackTrace: st,
            context: {'orderId': orderId},
          );
        }

        try {
          final snap = await _orders.doc(orderId).get();
          if (!snap.exists) return;
          final data = snap.data();
          if (data == null || data['inventoryDeducted'] == true) return;
          final bIds = data['branchIds'] is List
              ? List<String>.from(data['branchIds'] as List)
              : branchIds;
          await InventoryService().deductForOrder(
            orderId: orderId,
            branchIds: bIds,
            recordedBy: recordedBy,
          );
        } catch (e) {
          AppLogger.error(
            'POS: Inventory deduction failed on payment finalization',
            error: e,
            context: {'orderId': orderId},
          );
        }
      }());
    }
  }

  Future<Map<String, dynamic>> transitionOrder({
    required String orderId,
    required String action,
    required String operationId,
    required PosMutationActor actor,
    String? reason,
    bool isAutoAccepted = false,
    bool requestCancellationOnly = false,
    Map<String, dynamic>? extraUpdates,
    bool releaseAssignedRiderOnCompletion = false,
    Map<String, dynamic>? cachedOrderData,
    bool preferOffline = false,
  }) async {
    final cleanOrderId = _cleanId(orderId);
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireOrderAction(
      orderId: cleanOrderId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'update this kitchen order',
    );

    final ref = _orders.doc(cleanOrderId);
    final opRef = _operations.doc(cleanOperationId);
    Map<String, dynamic> result;

    // Offline-first fast path: never stall waiting on a Firestore transaction
    // when the device is offline, caller already hit a timeout, or this order
    // was created offline and has not yet synced to the server.
    final isUnsyncedOfflineOrder = cachedOrderData != null &&
        (cachedOrderData['offlineSyncStatus'] == 'pending_upload' ||
            (cachedOrderData['offlineCreated'] == true &&
                cachedOrderData['offlineSyncStatus'] != 'synced'));
    final online =
        (preferOffline || isUnsyncedOfflineOrder) ? false : await _hasInternet();
    if (!online) {
      result = await _transitionOrderOffline(
        ref: ref,
        opRef: opRef,
        action: action,
        actor: actor,
        reason: reason,
        isAutoAccepted: isAutoAccepted,
        requestCancellationOnly: requestCancellationOnly,
        cleanOperationId: cleanOperationId,
        cleanOrderId: cleanOrderId,
        extraUpdates: extraUpdates,
        cachedOrderData: cachedOrderData,
      );
      return result;
    }

    try {
      result = await _runSafeTransaction<Map<String, dynamic>>((tx) async {
        final opSnap = await tx.get(opRef);
        if (opSnap.exists) {
          final prior = _resultFromOperation<Map<String, dynamic>>(
            opSnap,
            (res) => Map<String, dynamic>.from(res),
          );
          if (prior != null && prior.isNotEmpty) {
            return {
              ...prior,
              'idempotentReplay': true,
            };
          }
        }
        final snap = await tx.get(ref);
        if (!snap.exists) throw StateError('Order not found.');
        final data = _docDataMap(snap);

        if (action == '__kds_approve_cancellation__' ||
            action == '__kds_reject_cancellation__' ||
            action == 'force_cancel') {
          if (!actor.isManager && !actor.isSuperAdmin) {
            throw StateError(
              'Manager authorization is required for action $action on order $cleanOrderId.',
            );
          }
        }
        if (action == '__kds_cancel_order__' ||
            action == '__kds_reject_pending__' ||
            action == 'cancelled' ||
            action == 'force_cancel') {
          if (PosOrderLifecycle.isPaymentCaptured(data)) {
            if (!actor.isManager && !actor.isSuperAdmin) {
              throw StateError('Cannot cancel order $cleanOrderId because payment has already been captured. Manager authorization is required.');
            }
          }
        }

        final currentStage = PosOrderLifecycle.stageFromData(data);
        if (currentStage == PosOrderLifecycle.stageCancelled &&
            action != 'dismiss_cancelled' &&
            action != 'acknowledge_cancelled') {
          throw StateError('Order $cleanOrderId is already cancelled.');
        }

        final isRecallTransition = _isKdsRecallTransition(
          data,
          action,
          extraUpdates: extraUpdates,
        );
        final currentStatusLower =
            (data['status']?.toString() ?? '').trim().toLowerCase();
        final currentOrderStageLower =
            (data['orderStatus']?.toString() ?? '').trim().toLowerCase();
        if (isRecallTransition &&
            (currentStatusLower == AppConstants.statusRefunded ||
                currentOrderStageLower == AppConstants.statusRefunded)) {
          throw StateError('Cannot recall a refunded order.');
        }

        if (data['pricingIntegrityFailed'] == true ||
            data['fraudFlag'] == true ||
            data['requiresReview'] == true) {
          final next = action.toLowerCase();
          if (next != 'cancelled' &&
              next != 'rejected' &&
              next != '__kds_reject_pending__' &&
              next != '__kds_cancel_order__' &&
              next != '__kds_approve_cancellation__' &&
              next != 'force_cancel') {
            throw StateError('Pricing Integrity Check Failed: Review required before processing this order.');
          }
        }

        final riderId = (data['riderId'] ?? '').toString().trim();
        final normalizedAction = AppConstants.normalizeStatus(action);
        final shouldReleaseDriverInTx = riderId.isNotEmpty &&
            extraUpdates?['riderId'] == null &&
            (isRecallTransition ||
                (releaseAssignedRiderOnCompletion &&
                    (normalizedAction == AppConstants.statusDelivered ||
                        normalizedAction == 'completed' ||
                        normalizedAction == AppConstants.statusCancelled ||
                        action == '__kds_cancel_order__' ||
                        action == 'force_cancel')));
        DocumentReference<Map<String, dynamic>>? driverRef;
        DocumentSnapshot<Map<String, dynamic>>? driverDoc;
        if (shouldReleaseDriverInTx) {
          driverRef = _orders.firestore
              .collection(AppConstants.collectionStaff)
              .doc(riderId);
          driverDoc = await tx.get(driverRef);
        }

        final update = _kdsTransitionUpdate(
          data: data,
          action: action,
          actor: actor,
          reason: reason,
          isAutoAccepted: isAutoAccepted,
          requestCancellationOnly: requestCancellationOnly,
        );
        if (extraUpdates != null && extraUpdates.isNotEmpty) {
          update.addAll(extraUpdates);
        }
        update['lastKdsOperationId'] = cleanOperationId;
        update['lastOrderOperationId'] = cleanOperationId;
        update['orderOperationId'] = cleanOperationId;
        update['lastPaymentOperationId'] = cleanOperationId;
        update['posOrder'] = true;
        update['posOperationIds'] = FieldValue.arrayUnion([cleanOperationId]);

        if (driverRef != null && driverDoc != null && driverDoc.exists) {
          final driverData = driverDoc.data() ?? <String, dynamic>{};
          final currentOrderId = driverData['currentOrderId']?.toString();
          final assignedOrderId = driverData['assignedOrderId']?.toString();
          if (currentOrderId == null ||
              currentOrderId == cleanOrderId ||
              assignedOrderId == cleanOrderId) {
            tx.update(driverRef, {
              'status': 'online',
              'driverStatus': 'online',
              'isAvailable': true,
              'assignedOrderId': '',
              'currentOrderId': FieldValue.delete(),
              'currentOfferOrderId': FieldValue.delete(),
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }
        }

        tx.update(ref, update);
        final nextStatusStr =
            (update['status'] ?? update['orderStatus'] ?? '').toString().toLowerCase();
        if (nextStatusStr == AppConstants.statusCancelled &&
            data['inventoryDeducted'] == true &&
            data['inventoryRestored'] != true) {
          tx.set(
            _outboxRef(cleanOrderId),
            _inventoryOutboxPayload(
              orderId: cleanOrderId,
              branchIds: _orderBranchIds(data, actor.branchIds),
              action: 'restore',
              operationId: cleanOperationId,
              actor: actor,
            ),
            SetOptions(merge: true),
          );
        }
        _writeOperation(
          tx,
          opRef,
          type: 'kds_transition',
          status: 'synced',
          branchIds: _orderBranchIds(data, actor.branchIds),
          orderIds: <String>[cleanOrderId],
          actor: actor,
          payload: {
            'action': action,
            if (reason != null) 'reason': reason,
            'isAutoAccepted': isAutoAccepted,
            'requestCancellationOnly': requestCancellationOnly,
            if (isRecallTransition) 'isRecall': true,
            if (isRecallTransition)
              'previousStatus': (data['status'] ?? '').toString(),
          },
          result: {
            'message': _kdsMessage(action, requestCancellationOnly),
            if (isRecallTransition) 'isRecall': true,
          },
          isExistingOperation: opSnap.exists,
        );
        return {
          'message': _kdsMessage(action, requestCancellationOnly),
          'data': data,
          'updatedStatus': update['status'],
          'updatedOrderStatus': update['orderStatus'],
          'isRecall': isRecallTransition,
        };
      }, timeout: const Duration(seconds: 8));
      ConnectionUtils.clearOfflineHint();
    } on TimeoutException catch (timeoutError, stackTrace) {
      // A transaction timeout strongly indicates dead/stalled connectivity on
      // web (where navigator.onLine stays true). Mark offline hint and queue
      // locally right away instead of chaining another 70s of server timeouts.
      ConnectionUtils.markOfflineHint();
      AppLogger.error(
          '⛔ KDS: transitionOrder timed out; queueing offline immediately.', error: timeoutError, stackTrace: stackTrace);
      result = await _transitionOrderOffline(
        ref: ref,
        opRef: opRef,
        action: action,
        actor: actor,
        reason: reason,
        isAutoAccepted: isAutoAccepted,
        requestCancellationOnly: requestCancellationOnly,
        cleanOperationId: cleanOperationId,
        cleanOrderId: cleanOrderId,
        extraUpdates: extraUpdates,
        cachedOrderData: cachedOrderData,
      );
      return result;
    } catch (transactionError, stackTrace) {
      // Business-logic errors (order cancelled, pricing review required, etc.)
      // must propagate to the UI unchanged — never silently fall back to a
      // direct write for these, as that would skip the validation layer.
      if (transactionError is StateError ||
          transactionError is ArgumentError ||
          !_isOfflineLike(transactionError)) {
        rethrow;
      }
      final errText = transactionError.toString().toLowerCase();
      final isDeadNetwork = errText.contains('unavailable') ||
          errText.contains('deadline-exceeded') ||
          errText.contains('offline') ||
          errText.contains('network');
      if (isDeadNetwork) {
        ConnectionUtils.markOfflineHint();
        AppLogger.error(
            '⛔ KDS: transitionOrder hit dead network; queueing offline immediately.', error: transactionError, stackTrace: stackTrace);
        result = await _transitionOrderOffline(
          ref: ref,
          opRef: opRef,
          action: action,
          actor: actor,
          reason: reason,
          isAutoAccepted: isAutoAccepted,
          requestCancellationOnly: requestCancellationOnly,
          cleanOperationId: cleanOperationId,
          cleanOrderId: cleanOrderId,
          extraUpdates: extraUpdates,
          cachedOrderData: cachedOrderData,
        );
        return result;
      }
      AppLogger.error(
          '⛔ KDS: transitionOrder transaction failed. Falling back to direct update.', error: transactionError, stackTrace: stackTrace);
      try {
        result = await _kdsDirectUpdateFallback(
          ref: ref,
          action: action,
          actor: actor,
          reason: reason,
          isAutoAccepted: isAutoAccepted,
          requestCancellationOnly: requestCancellationOnly,
          cleanOperationId: cleanOperationId,
          cleanOrderId: cleanOrderId,
          extraUpdates: extraUpdates,
          cachedOrderData: cachedOrderData,
        );
      } catch (fallbackError, fallbackStack) {
        if (fallbackError is StateError ||
            fallbackError is ArgumentError ||
            !_isOfflineLike(fallbackError)) {
          rethrow;
        }
        ConnectionUtils.markOfflineHint();
        AppLogger.error('⚠️ KDS: direct update fallback failed; queueing offline', error: fallbackError, stackTrace: fallbackStack);
        result = await _transitionOrderOffline(
          ref: ref,
          opRef: opRef,
          action: action,
          actor: actor,
          reason: reason,
          isAutoAccepted: isAutoAccepted,
          requestCancellationOnly: requestCancellationOnly,
          cleanOperationId: cleanOperationId,
          cleanOrderId: cleanOrderId,
          extraUpdates: extraUpdates,
          cachedOrderData: cachedOrderData,
        );
        return result;
      }
    }

    try {
      final isReplay = result['idempotentReplay'] == true;
      final data = isReplay ? null : result['data'] as Map<String, dynamic>?;
      if (data != null) {
        final orderType = data['Order_type']?.toString() ??
            data['orderType']?.toString() ??
            '';
        final isDineIn = AppConstants.isDineInOrder(orderType);
        final branchIds = _orderBranchIds(data);
        final branchId = branchIds.isNotEmpty ? branchIds.first : '';
        final tableId = data['tableId']?.toString().trim() ?? '';
        final updatedStatus = result['updatedStatus']?.toString() ?? '';
        if (updatedStatus == AppConstants.statusCancelled ||
            updatedStatus == PosOrderLifecycle.stageCancelled) {
          final qrSessionId = data['qrSessionId']?.toString().trim() ?? '';
          if (qrSessionId.isNotEmpty) {
            try {
              await _refreshQrSessionAfterOrderCancellation(
                qrSessionId: qrSessionId,
                cancelledOrderId: cleanOrderId,
                actor: actor,
              );
            } catch (sessionUpdateError, stackTrace) {
              AppLogger.error(
                'KDS: QR session revision bump skipped after cancellation',
                error: sessionUpdateError,
                stackTrace: stackTrace,
              );
            }
          }

          final bulkOrderId = data['bulkOrderId']?.toString().trim();
          if (bulkOrderId != null && bulkOrderId.isNotEmpty && branchId.isNotEmpty) {
            unawaited(
              BulkOrderService().handleLinkedPosOrderCancellation(
                branchId: branchId,
                bulkOrderId: bulkOrderId,
                posOrderId: cleanOrderId,
                actor: actor.name.isNotEmpty ? actor.name : actor.id,
                reason: reason,
                source: 'kds',
              ),
            );
          }

          // Release assigned rider if order was cancelled
          final riderId = data['riderId']?.toString().trim() ?? '';
          if (riderId.isNotEmpty) {
            try {
              final driverRef = _orders.firestore.collection(AppConstants.collectionStaff).doc(riderId);
              await driverRef.update({
                'assignedOrderId': '',
                'currentOrderId': FieldValue.delete(),
                'currentOfferOrderId': FieldValue.delete(),
                'isAvailable': true,
                'status': 'online',
                'driverStatus': 'online',
                'updatedAt': FieldValue.serverTimestamp(),
              });
            } catch (driverReleaseErr, driverReleaseStack) {
              AppLogger.error(
                'KDS: Driver release skipped after order cancellation',
                error: driverReleaseErr,
                stackTrace: driverReleaseStack,
                context: {'orderId': cleanOrderId, 'riderId': riderId},
              );
            }
          }
          unawaited(RiderAssignmentService.cancelAutoAssignment(cleanOrderId).catchError((_) {}));

          if (data['inventoryDeducted'] == true &&
              data['inventoryRestored'] != true) {
            unawaited(
              InventoryService()
                  .restoreForOrder(
                orderId: cleanOrderId,
                branchIds: branchIds,
                recordedBy: actor.id,
              )
                  .catchError((e) {
                AppLogger.error(
                  'POS: Background ingredient restoration failed on cancel',
                  error: e,
                  context: {'orderId': cleanOrderId},
                );
              }),
            );
          }
        }
        if (isDineIn &&
            branchId.isNotEmpty &&
            tableId.isNotEmpty &&
            data['tableForceCleared'] != true &&
            data['forceCleared'] != true) {
          final updatedOrderStatus = result['updatedOrderStatus']?.toString() ?? '';
          final isOrderFinished = updatedStatus == AppConstants.statusCancelled ||
              updatedStatus == PosOrderLifecycle.stageCancelled ||
              updatedStatus == PosOrderLifecycle.stageCompleted ||
              updatedStatus == 'completed' ||
              updatedStatus == AppConstants.statusPaid ||
              updatedOrderStatus == PosOrderLifecycle.stageCompleted ||
              updatedOrderStatus == 'completed' ||
              (updatedStatus == AppConstants.statusServed &&
                  PosOrderLifecycle.isPaymentCaptured(data));

          unawaited(reconcileTable(
            branchId: branchId,
            tableId: tableId,
            tableName: data['tableName']?.toString() ??
                data['tableNumber']?.toString(),
            actor: actor,
            reason: 'kds_transition_$action',
            excludeOrderIds: isOrderFinished ? [cleanOrderId] : null,
            recallOrderId: result['isRecall'] == true ? cleanOrderId : null,
          ));
        }
      }
    } catch (e, stackTrace) {
      AppLogger.error('KDS: Table reconcile skipped after transition', error: e, stackTrace: stackTrace);
    }

    return {
      'message': result['message'],
      'data': result['data'],
      'updatedStatus': result['updatedStatus'],
      'updatedOrderStatus': result['updatedOrderStatus'],
      if (result['isRecall'] != null) 'isRecall': result['isRecall'],
      if (result['idempotentReplay'] == true) 'idempotentReplay': true,
    };
  }

  Future<void> _refreshQrSessionAfterOrderCancellation({
    required String qrSessionId,
    required String cancelledOrderId,
    required PosMutationActor actor,
  }) async {
    final sessionRef = _db.collection('qr_sessions').doc(qrSessionId);
    final sessionSnap = await sessionRef.get().timeout(writeTimeout);
    if (!sessionSnap.exists) return;
    final session = sessionSnap.data() ?? <String, dynamic>{};
    final rawOrderIds = session['orderIds'];
    final orderIds = rawOrderIds is Iterable
        ? rawOrderIds
            .map((id) => id.toString().trim())
            .where((id) => id.isNotEmpty && id != cancelledOrderId)
            .take(50)
            .toList(growable: false)
        : const <String>[];
    var hasPayableOrder = false;
    if (orderIds.isNotEmpty) {
      final orderSnaps = await Future.wait(
        orderIds.map((id) => _orders.doc(id).get()),
      ).timeout(writeTimeout);
      for (final snap in orderSnaps) {
        if (!snap.exists) continue;
        final data = snap.data() ?? <String, dynamic>{};
        if (!PosOrderLifecycle.isCancelled(data) &&
            !PosOrderLifecycle.isPaymentCaptured(data) &&
            PosOrderLifecycle.outstandingAmount(data) > 0.001) {
          hasPayableOrder = true;
          break;
        }
      }
    }

    QuerySnapshot<Map<String, dynamic>>? billRequests;
    if (!hasPayableOrder) {
      billRequests = await _db
          .collection('qr_service_requests')
          .where('sessionId', isEqualTo: qrSessionId)
          .where('type', isEqualTo: 'request_bill')
          .where('status', whereIn: ['pending', 'acknowledged'])
          .limit(50)
          .get()
          .timeout(writeTimeout);
    }

    final batch = _db.batch();
    final sessionUpdate = <String, dynamic>{
      'lastOrderUpdateAt': FieldValue.serverTimestamp(),
      'lastActivityAt': FieldValue.serverTimestamp(),
      'qrSessionRevision': FieldValue.increment(1),
    };
    if (!hasPayableOrder) {
      sessionUpdate['status'] = 'ordering';
      sessionUpdate['billRequestedAt'] = FieldValue.delete();
    }
    batch.update(sessionRef, sessionUpdate);

    if (billRequests != null) {
      for (final request in billRequests.docs) {
        batch.update(request.reference, {
          'status': 'resolved',
          'resolvedAt': FieldValue.serverTimestamp(),
          'resolvedBy': actor.id,
          'resolvedByName': actor.name,
          'resolution': 'order_cancelled_no_payable_orders',
          'lastUpdatedAt': FieldValue.serverTimestamp(),
        });
      }
    }
    await batch.commit().timeout(writeTimeout);
  }

  static Map<String, dynamic> _applyKdsItemStageTransitionUpdates({
    required Map<String, dynamic> data,
    required List<Map<String, dynamic>> items,
    required int targetIndex,
    required bool completed,
    required String cleanOperationId,
    required String cleanOrderId,
    required PosMutationActor actor,
  }) {
    // IMPORTANT: Do NOT write null values inside array maps — Firestore Web
    // SDK rejects null inside array element maps in update() calls.
    // Omit kdsCompletedAt/kdsCompletedBy when marking as not-completed.
    final updatedItem = Map<String, dynamic>.from(items[targetIndex]);
    updatedItem['kdsCompleted'] = completed;
    updatedItem['completed'] = completed;
    if (completed) {
      updatedItem['kdsCompletedAt'] = Timestamp.fromDate(DateTime.now());
      updatedItem['kdsCompletedBy'] = actor.id;
    } else {
      updatedItem.remove('kdsCompletedAt');
      updatedItem.remove('kdsCompletedBy');
    }
    items[targetIndex] = updatedItem;

    final completedSync = _syncCompletedLists(items);
    final updates = <String, dynamic>{
      'items': items,
      'completedItems': completedSync['completedItems'],
      'completedItemLineIds': completedSync['completedItemLineIds'],
      'lastUpdated': FieldValue.serverTimestamp(),
      'lastKdsItemOperationId': cleanOperationId,
      'lastOrderOperationId': cleanOperationId,
      'orderOperationId': cleanOperationId,
      'lastPaymentOperationId': cleanOperationId,
      'posOrder': true,
      'posOperationIds': FieldValue.arrayUnion([cleanOperationId]),
    };

    final nonCancelledItems =
        items.where((it) => !PosOrderLifecycle.isItemCancelled(it)).toList();
    final allCompleted = nonCancelledItems.isNotEmpty &&
        nonCancelledItems.every((it) =>
            it['kdsCompleted'] == true || it['completed'] == true);
    final currentStatus = (data['status']?.toString() ?? '').toLowerCase();
    final currentOrderStage =
        (data['orderStatus']?.toString() ?? '').toLowerCase();
    final isInKitchen = currentStatus == AppConstants.statusPreparing ||
        currentOrderStage == AppConstants.statusPreparing ||
        currentStatus == AppConstants.statusPending ||
        currentOrderStage == AppConstants.statusPending;
    final isPreparedStage = currentStatus == AppConstants.statusPrepared ||
        currentOrderStage == AppConstants.statusPrepared ||
        currentStatus == 'ready' ||
        currentOrderStage == 'ready';

    Map<String, dynamic>? dineInReconcileInfo;
    if (allCompleted && isInKitchen) {
      final now = FieldValue.serverTimestamp();
      final itemTimestamp = Timestamp.fromDate(DateTime.now());
      updates['status'] = AppConstants.statusPrepared;
      updates['orderStatus'] = AppConstants.statusPrepared;
      updates['preparedAt'] = now;
      updates['timestamps.${AppConstants.statusPrepared}'] = now;
      updates['kitchenDecisionStatus'] = 'prepared';

      // Prime items for expo / serving stage (preserve previously served items on add-ons):
      final int prevCount = _intValue(data['previousItemCount'], fallback: 0);
      final bool hasAddOns = data['hasActiveAddOns'] == true && prevCount > 0;
      final resetItems = <Map<String, dynamic>>[];
      for (int i = 0; i < items.length; i++) {
        final copy = Map<String, dynamic>.from(items[i]);
        if (hasAddOns && i < prevCount) {
          copy['kdsCompleted'] = true;
          copy['completed'] = true;
        } else {
          copy['kdsCompleted'] = false;
          copy['completed'] = false;
          copy.remove('kdsCompletedAt');
          copy.remove('kdsCompletedBy');
        }
        copy['kdsPreparedAt'] = itemTimestamp;
        resetItems.add(copy);
      }
      updates['items'] = resetItems;
      final syncCompleted = _syncCompletedLists(resetItems);
      updates['completedItems'] = syncCompleted['completedItems'];
      updates['completedItemLineIds'] = syncCompleted['completedItemLineIds'];
    } else if (allCompleted && isPreparedStage) {
      final now = FieldValue.serverTimestamp();
      final orderType = PosOrderLifecycle.orderTypeFromData(data);
      final isDineIn = AppConstants.isDineInOrder(orderType);
      final isDelivery = AppConstants.isDeliveryOrder(orderType);

      if (isDineIn) {
        updates['status'] = AppConstants.statusServed;
        updates['orderStatus'] =
            PosOrderLifecycle.normalizeOrderStage(AppConstants.statusServed);
        updates['servedAt'] = now;
        updates['timestamps.${AppConstants.statusServed}'] = now;
        final shouldAutoComplete =
            PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          data,
          AppConstants.statusServed,
        );
        if (shouldAutoComplete) {
          updates['status'] = AppConstants.statusPaid;
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
          updates['completedAt'] = now;
        }
        updates['hasActiveAddOns'] = false;
        dineInReconcileInfo = (data['tableForceCleared'] == true ||
                data['forceCleared'] == true)
            ? null
            : {
                'branchId': _orderBranchIds(data).firstOrNull ?? '',
                'tableId': data['tableId']?.toString().trim() ?? '',
                'tableName': data['tableName']?.toString() ??
                    data['tableNumber']?.toString(),
                'isFinished': shouldAutoComplete,
              };
      } else if (isDelivery) {
        // Delivery orders remain in prepared until rider handoff/pickup; preserve
        // add-on indicators while still awaiting rider handoff.
        updates['status'] = AppConstants.statusPrepared;
        updates['orderStatus'] = AppConstants.statusPrepared;
        updates['kitchenDecisionStatus'] = 'prepared';
        updates['preparedAt'] = data['preparedAt'] ?? now;
        updates['timestamps.kds_handed_over'] = now;
      } else {
        updates['orderStatus'] = AppConstants.statusServed;
        updates['timestamps.kds_handed_over'] = now;
        updates['servedAt'] = now;
        if (PosOrderLifecycle.isPaymentCaptured(data)) {
          final term = PosOrderLifecycle.terminalStatusForOrderType(orderType);
          updates['status'] = term;
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
          updates['completedAt'] = now;
        } else {
          updates['status'] = AppConstants.statusServed;
        }
        updates['hasActiveAddOns'] = false;
      }
    } else if (!allCompleted &&
        (currentStatus == AppConstants.statusPending ||
            currentOrderStage == AppConstants.statusPending)) {
      if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
        throw StateError(
          'Kiosk order must remain pending until the cashier completes payment.',
        );
      }
      // Partially bumped an item on a pending order -> move to preparing
      final now = FieldValue.serverTimestamp();
      updates['status'] = AppConstants.statusPreparing;
      updates['orderStatus'] = AppConstants.statusPreparing;
      updates['kitchenDecisionStatus'] = 'preparing';
      updates['timestamps.${AppConstants.statusPreparing}'] = now;
    }

    return {
      'updates': updates,
      'dineInReconcileInfo': dineInReconcileInfo,
      'updatedStatus': updates['status'],
      'updatedOrderStatus': updates['orderStatus'],
    };
  }

  Future<Map<String, dynamic>> updateKdsItemStatus({
    required String orderId,
    required int itemIndex,
    String? lineId,
    required bool completed,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final cleanOrderId = _cleanId(orderId);
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireKdsItem(
      orderId: cleanOrderId,
      itemIndex: itemIndex,
      operationId: cleanOperationId,
      actor: actor,
    );
    final ref = _orders.doc(cleanOrderId);
    final opRef = _operations.doc(cleanOperationId);
    Map<String, dynamic>? dineInReconcileInfo;
    Map<String, dynamic> originalData = <String, dynamic>{};
    String? updatedStatus;
    String? updatedOrderStatus;
    try {
      var idempotentReplay = false;
      await _runSafeTransaction<void>((tx) async {
        final opSnap = await tx.get(opRef);
        if (opSnap.exists) {
          final prior = _resultFromOperation<Map<String, dynamic>>(
            opSnap,
            (res) => Map<String, dynamic>.from(res),
          );
          if (prior != null && prior.isNotEmpty) {
            idempotentReplay = true;
            return;
          }
        }
        final snap = await tx.get(ref);
        if (!snap.exists) throw StateError('Order not found.');
        final data = _docDataMap(snap);
        originalData = Map<String, dynamic>.from(data);
        _requireNonTerminalForKdsItem(data, cleanOrderId);
        if (data['pricingIntegrityFailed'] == true ||
            data['fraudFlag'] == true ||
            data['requiresReview'] == true) {
          throw StateError(
            'Pricing Integrity Check Failed: Review required before processing this order.',
          );
        }
        final items = _mapList(data['items']);

        var targetIndex = itemIndex;
        if (lineId != null && lineId.trim().isNotEmpty) {
          final foundIndex = items.indexWhere((it) =>
              (it['lineId']?.toString() ??
                  it['itemLineId']?.toString() ??
                  it['orderLineId']?.toString() ??
                  it['cartLineId']?.toString() ??
                  '') ==
              lineId.trim());
          if (foundIndex == -1) {
            throw StateError('That item was already removed. Refresh KDS.');
          }
          targetIndex = foundIndex;
        } else if (targetIndex < 0 || targetIndex >= items.length) {
          throw StateError('That item was already removed. Refresh KDS.');
        }

        final computed = _applyKdsItemStageTransitionUpdates(
          data: data,
          items: items,
          targetIndex: targetIndex,
          completed: completed,
          cleanOperationId: cleanOperationId,
          cleanOrderId: cleanOrderId,
          actor: actor,
        );
        final updates = computed['updates'] as Map<String, dynamic>;
        dineInReconcileInfo =
            computed['dineInReconcileInfo'] as Map<String, dynamic>?;
        updatedStatus = computed['updatedStatus']?.toString();
        updatedOrderStatus = computed['updatedOrderStatus']?.toString();

        tx.update(ref, updates);
        _writeOperation(
          tx,
          opRef,
          type: 'kds_item_status',
          status: 'synced',
          branchIds: _orderBranchIds(data, actor.branchIds),
          orderIds: <String>[cleanOrderId],
          actor: actor,
          payload: {
            'itemIndex': targetIndex,
            if (lineId != null) 'lineId': lineId,
            'completed': completed,
          },
          result: {'updated': true},
          isExistingOperation: opSnap.exists,
        );
      }, timeout: writeTimeout);

      if (idempotentReplay) {
        return {
          'data': originalData,
          'idempotentReplay': true,
        };
      }
      if (dineInReconcileInfo != null) {
        final bId = dineInReconcileInfo!['branchId']?.toString() ?? '';
        final tId = dineInReconcileInfo!['tableId']?.toString() ?? '';
        if (bId.isNotEmpty && tId.isNotEmpty) {
          final isFinished = dineInReconcileInfo!['isFinished'] == true;
          unawaited(reconcileTable(
            branchId: bId,
            tableId: tId,
            tableName: dineInReconcileInfo!['tableName']?.toString(),
            actor: actor,
            reason: 'kds_item_status_served',
            excludeOrderIds: isFinished ? [cleanOrderId] : null,
          ));
        }
      }
      return {
        'data': originalData,
        'updatedStatus': updatedStatus,
        'updatedOrderStatus': updatedOrderStatus,
      };
    } catch (e, stackTrace) {
      if (e is StateError ||
          (e is FirebaseException && e.code == 'permission-denied')) {
        rethrow;
      }
      AppLogger.error(
          'KDS: updateKdsItemStatus transaction failed. Falling back to direct update.',
          error: e,
          stackTrace: stackTrace);
      return await _kdsItemDirectUpdateFallback(
        ref: ref,
        itemIndex: itemIndex,
        lineId: lineId,
        completed: completed,
        cleanOperationId: cleanOperationId,
        cleanOrderId: cleanOrderId,
        actor: actor,
      );
    }
  }

  Future<Map<String, dynamic>> _kdsItemDirectUpdateFallback({
    required DocumentReference<Map<String, dynamic>> ref,
    required int itemIndex,
    required String? lineId,
    required bool completed,
    required String cleanOperationId,
    required String cleanOrderId,
    required PosMutationActor actor,
  }) async {
    DocumentSnapshot<Map<String, dynamic>> snap;
    try {
      snap = await ref.get().timeout(writeTimeout);
    } catch (e) {
      throw StateError(
        'Unable to reach server to update item status. Please retry.',
      );
    }
    if (!snap.exists) throw StateError('Order not found.');
    final data = snap.data() ?? <String, dynamic>{};
    _requireNonTerminalForKdsItem(data, cleanOrderId);
    if (data['pricingIntegrityFailed'] == true ||
        data['fraudFlag'] == true ||
        data['requiresReview'] == true) {
      throw StateError(
        'Pricing Integrity Check Failed: Review required before processing this order.',
      );
    }
    final items = _mapList(data['items']);

    var targetIndex = itemIndex;
    if (lineId != null && lineId.trim().isNotEmpty) {
      final foundIndex = items.indexWhere((it) =>
          (it['lineId']?.toString() ??
              it['itemLineId']?.toString() ??
              it['orderLineId']?.toString() ??
              it['cartLineId']?.toString() ??
              '') ==
          lineId.trim());
      if (foundIndex == -1) {
        throw StateError('That item was already removed. Refresh KDS.');
      }
      targetIndex = foundIndex;
    } else if (targetIndex < 0 || targetIndex >= items.length) {
      throw StateError('That item was already removed. Refresh KDS.');
    }

    final computed = _applyKdsItemStageTransitionUpdates(
      data: data,
      items: items,
      targetIndex: targetIndex,
      completed: completed,
      cleanOperationId: cleanOperationId,
      cleanOrderId: cleanOrderId,
      actor: actor,
    );
    final updates = computed['updates'] as Map<String, dynamic>;
    final dineInReconcileInfo =
        computed['dineInReconcileInfo'] as Map<String, dynamic>?;

    try {
      await _operations
          .doc(cleanOperationId)
          .set(
            _operationPayload(
              operationId: cleanOperationId,
              type: 'kds_item_status_fallback',
              status: 'synced',
              branchIds: _orderBranchIds(data, actor.branchIds),
              orderIds: <String>[cleanOrderId],
              actor: actor,
              payload: {
                'itemIndex': targetIndex,
                if (lineId != null) 'lineId': lineId,
                'completed': completed,
                'fallback': true,
              },
              result: {'updated': true},
            ),
            SetOptions(merge: true),
          )
          .timeout(const Duration(seconds: 10));
    } catch (auditError, stackTrace) {
      AppLogger.error('KDS: item fallback pre-write operation failed',
          error: auditError, stackTrace: stackTrace);
    }

    await ref.update(updates).timeout(writeTimeout);

    if (dineInReconcileInfo != null) {
      final bId = dineInReconcileInfo['branchId']?.toString() ?? '';
      final tId = dineInReconcileInfo['tableId']?.toString() ?? '';
      if (bId.isNotEmpty && tId.isNotEmpty) {
        final isFinished = dineInReconcileInfo['isFinished'] == true;
        unawaited(reconcileTable(
          branchId: bId,
          tableId: tId,
          tableName: dineInReconcileInfo['tableName']?.toString(),
          actor: actor,
          reason: 'kds_item_fallback_bump_served',
          excludeOrderIds: isFinished ? [cleanOrderId] : null,
        ));
      }
    }
    return {
      'data': Map<String, dynamic>.from(data),
      'updatedStatus': computed['updatedStatus']?.toString(),
      'updatedOrderStatus': computed['updatedOrderStatus']?.toString(),
    };
  }

  Future<void> updateOrderAssignmentStatus({
    required String orderId,
    required String branchId,
    required PosMutationActor actor,
    String assignmentStatus = 'needs_assignment',
  }) async {
    final cleanOrderId = _cleanId(orderId);
    final cleanBranchId = _cleanId(branchId);
    final operationId =
        _operationDocId('posassign_${cleanOrderId}_${DateTime.now().microsecondsSinceEpoch}');
    PosDirectWriteGuard.requireOrderAction(
      orderId: cleanOrderId,
      operationId: operationId,
      actor: actor,
      action: 'update assignment status',
    );
    final ref = _orders.doc(cleanOrderId);
    final opRef = _operations.doc(operationId);
    await _runSafeTransaction<void>((tx) async {
      final opSnap = await tx.get(opRef);
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final data = _docDataMap(snap);
      final branchIds = _orderBranchIds(
        data,
        cleanBranchId.isNotEmpty ? <String>[cleanBranchId] : actor.branchIds,
      );
      tx.update(ref, {
        'assignmentStatus': assignmentStatus,
        'lastAssignmentUpdate': FieldValue.serverTimestamp(),
        'lastKdsOperationId': operationId,
        'lastOrderOperationId': operationId,
        'posOperationIds': FieldValue.arrayUnion([operationId]),
        'lastUpdated': FieldValue.serverTimestamp(),
      });
      _writeOperation(
        tx,
        opRef,
        type: 'order_assignment_status',
        status: 'synced',
        branchIds: branchIds,
        orderIds: <String>[cleanOrderId],
        actor: actor,
        payload: {'assignmentStatus': assignmentStatus},
        result: const {'updated': true},
        isExistingOperation: opSnap.exists,
      );
    }, timeout: writeTimeout);
  }

  /// Validates KDS transition business rules consistently across online
  /// transactions, direct fallbacks, and offline-queued transitions.
  /// Returns `isRecallTransition`.
  @visibleForTesting
  static bool validateKdsTransition({
    required Map<String, dynamic> data,
    required String action,
    required PosMutationActor actor,
    required String cleanOrderId,
    Map<String, dynamic>? extraUpdates,
  }) {
    if (action == '__kds_approve_cancellation__' ||
        action == '__kds_reject_cancellation__' ||
        action == 'force_cancel') {
      if (!actor.isManager && !actor.isSuperAdmin) {
        throw StateError(
          'Manager authorization is required for action $action on order $cleanOrderId.',
        );
      }
    }
    if (action == '__kds_cancel_order__' ||
        action == '__kds_reject_pending__' ||
        action == 'cancelled' ||
        action == 'force_cancel') {
      if (PosOrderLifecycle.isPaymentCaptured(data)) {
        if (!actor.isManager && !actor.isSuperAdmin) {
          throw StateError(
            'Cannot cancel order $cleanOrderId because payment has already been captured. Manager authorization is required.',
          );
        }
      }
    }

    final currentStage = PosOrderLifecycle.stageFromData(data);
    if (currentStage == PosOrderLifecycle.stageCancelled &&
        action != 'dismiss_cancelled' &&
        action != 'acknowledge_cancelled') {
      throw StateError('Order $cleanOrderId is already cancelled.');
    }

    final isRecallTransition = _isKdsRecallTransition(
      data,
      action,
      extraUpdates: extraUpdates,
    );
    final currentStatusLower =
        (data['status']?.toString() ?? '').trim().toLowerCase();
    final currentOrderStageLower =
        (data['orderStatus']?.toString() ?? '').trim().toLowerCase();
    if (isRecallTransition &&
        (currentStatusLower == AppConstants.statusRefunded ||
            currentOrderStageLower == AppConstants.statusRefunded)) {
      throw StateError('Cannot recall a refunded order.');
    }

    if (data['pricingIntegrityFailed'] == true ||
        data['fraudFlag'] == true ||
        data['requiresReview'] == true) {
      final next = action.toLowerCase();
      if (next != 'cancelled' &&
          next != 'rejected' &&
          next != '__kds_reject_pending__' &&
          next != '__kds_cancel_order__' &&
          next != '__kds_approve_cancellation__' &&
          next != 'force_cancel') {
        throw StateError(
          'Pricing Integrity Check Failed: Review required before processing this order.',
        );
      }
    }

    return isRecallTransition;
  }

  /// Races a Firestore persistence write against a short enqueue window so
  /// offline Web writes (which update local cache synchronously but await
  /// server ACK indefinitely while offline) return promptly instead of timing
  /// out, while immediate rejections (e.g. permission-denied) still throw.
  @visibleForTesting
  static Future<void> enqueueOfflineWriteForTesting(
    Future<void> writeFuture, {
    required String label,
    Duration enqueueWindow = const Duration(milliseconds: 350),
  }) =>
      _enqueueOfflineWrite(writeFuture, label: label, enqueueWindow: enqueueWindow);

  static Future<void> _enqueueOfflineWrite(
    Future<void> writeFuture, {
    required String label,
    Duration enqueueWindow = const Duration(milliseconds: 900),
  }) async {
    final completed = Completer<void>();
    var timedOut = false;

    writeFuture.then((_) {
      if (!completed.isCompleted) completed.complete();
    }).catchError((Object error, StackTrace stack) {
      if (!completed.isCompleted) {
        completed.completeError(error, stack);
      } else if (timedOut) {
        AppLogger.warning(
          'Offline write $label deferred/failed during background sync: $error',
        );
      }
    });

    await Future.any<void>([
      completed.future,
      Future<void>.delayed(enqueueWindow).then((_) {
        timedOut = true;
      }),
    ]);
  }

  /// Offline-first KDS/POS status transition: reads cached order state,
  /// enforces all transition rules, queues `pos_client_operations` with
  /// `syncStatus: 'pending'` plus the order update into local persistence,
  /// and returns immediately with `offlineQueued: true`.
  Future<Map<String, dynamic>> _transitionOrderOffline({
    required DocumentReference<Map<String, dynamic>> ref,
    required DocumentReference<Map<String, dynamic>> opRef,
    required String action,
    required PosMutationActor actor,
    required String? reason,
    required bool isAutoAccepted,
    required bool requestCancellationOnly,
    required String cleanOperationId,
    required String cleanOrderId,
    Map<String, dynamic>? extraUpdates,
    Map<String, dynamic>? cachedOrderData,
  }) async {
    Map<String, dynamic>? data;
    try {
      final cachedSnap = await ref
          .get(const GetOptions(source: Source.cache))
          .timeout(const Duration(seconds: 2));
      if (cachedSnap.exists) {
        data = cachedSnap.data();
      }
    } catch (_) {
      // Cache miss or slow IndexedDB — fall back to snapshot data supplied by the caller.
    }
    if ((data == null || data.isEmpty) &&
        cachedOrderData != null &&
        cachedOrderData.isNotEmpty) {
      data = Map<String, dynamic>.from(cachedOrderData);
    }
    if (data == null || data.isEmpty) {
      throw StateError(
        'Order details are not cached on this device yet. Reconnect to load and update this order.',
      );
    }

    final isRecallTransition = validateKdsTransition(
      data: data,
      action: action,
      actor: actor,
      cleanOrderId: cleanOrderId,
      extraUpdates: extraUpdates,
    );

    final update = _kdsTransitionUpdate(
      data: data,
      action: action,
      actor: actor,
      reason: reason,
      isAutoAccepted: isAutoAccepted,
      requestCancellationOnly: requestCancellationOnly,
    );
    if (extraUpdates != null && extraUpdates.isNotEmpty) {
      update.addAll(extraUpdates);
    }
    update['offlineUpdated'] = true;
    update['offlineSyncStatus'] = 'pending_upload';
    update['lastKdsOperationId'] = cleanOperationId;
    update['lastOrderOperationId'] = cleanOperationId;
    update['orderOperationId'] = cleanOperationId;
    update['lastPaymentOperationId'] = cleanOperationId;
    update['posOrder'] = true;
    update['posOperationIds'] = FieldValue.arrayUnion([cleanOperationId]);

    final opWrite = opRef.set(
      _operationPayload(
        operationId: cleanOperationId,
        type: 'kds_transition',
        status: 'pending',
        branchIds: _orderBranchIds(data, actor.branchIds),
        orderIds: <String>[cleanOrderId],
        actor: actor,
        payload: {
          'action': action,
          if (reason != null) 'reason': reason,
          'isAutoAccepted': isAutoAccepted,
          'requestCancellationOnly': requestCancellationOnly,
          if (isRecallTransition) 'isRecall': true,
          if (isRecallTransition)
            'previousStatus': (data['status'] ?? '').toString(),
          'offlineTransition': true,
        },
        result: {
          'message': _kdsMessage(action, requestCancellationOnly),
          if (isRecallTransition) 'isRecall': true,
          'offlineQueued': true,
        },
        offlineQueued: true,
      ),
      SetOptions(merge: true),
    );
    await _enqueueOfflineWrite(opWrite, label: 'kds_op:$cleanOperationId');

    // Use update() (not WriteBatch.update()) so FieldValue.delete() stays safe on Web SDK.
    final orderWrite = ref.update(update);
    await _enqueueOfflineWrite(orderWrite, label: 'kds_order:$cleanOrderId');

    return {
      'message': _kdsMessage(action, requestCancellationOnly),
      'data': data,
      'updatedStatus': update['status'],
      'updatedOrderStatus': update['orderStatus'],
      'isRecall': isRecallTransition,
      'offlineQueued': true,
    };
  }

  /// Direct-update fallback for KDS transitions when a transaction fails or
  /// times out. Uses DocumentReference.update() (not WriteBatch) because
  /// Firestore Web SDK correctly handles FieldValue.delete() in update() but
  /// may reject it in WriteBatch.update() for certain field path patterns.
  Future<Map<String, dynamic>> _kdsDirectUpdateFallback({
    required DocumentReference<Map<String, dynamic>> ref,
    required String action,
    required PosMutationActor actor,
    required String? reason,
    required bool isAutoAccepted,
    required bool requestCancellationOnly,
    required String cleanOperationId,
    required String cleanOrderId,
    Map<String, dynamic>? extraUpdates,
    Map<String, dynamic>? cachedOrderData,
  }) async {
    DocumentSnapshot<Map<String, dynamic>>? snap;
    try {
      snap = await ref.get().timeout(const Duration(seconds: 6));
    } catch (readErr) {
      if (!_isOfflineLike(readErr)) rethrow;
      try {
        snap = await ref
            .get(const GetOptions(source: Source.cache))
            .timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    Map<String, dynamic>? data;
    if (snap != null && snap.exists) {
      data = snap.data() ?? <String, dynamic>{};
    } else if (snap == null &&
        cachedOrderData != null &&
        cachedOrderData.isNotEmpty) {
      data = Map<String, dynamic>.from(cachedOrderData);
    } else {
      throw StateError('Order not found.');
    }

    final isRecallTransition = validateKdsTransition(
      data: data,
      action: action,
      actor: actor,
      cleanOrderId: cleanOrderId,
      extraUpdates: extraUpdates,
    );
    final update = _kdsTransitionUpdate(
      data: data,
      action: action,
      actor: actor,
      reason: reason,
      isAutoAccepted: isAutoAccepted,
      requestCancellationOnly: requestCancellationOnly,
    );
    if (extraUpdates != null && extraUpdates.isNotEmpty) {
      update.addAll(extraUpdates);
    }
    update['lastKdsOperationId'] = cleanOperationId;
    update['lastOrderOperationId'] = cleanOperationId;
    update['orderOperationId'] = cleanOperationId;
    update['lastPaymentOperationId'] = cleanOperationId;
    update['posOrder'] = true;
    update['posOperationIds'] = FieldValue.arrayUnion([cleanOperationId]);

    // Pre-write the operation document to satisfy firestore.rules existsAfter checks
    try {
      await _operations
          .doc(cleanOperationId)
          .set(
            _operationPayload(
              operationId: cleanOperationId,
              type: 'kds_transition_fallback',
              status: 'synced',
              branchIds: _orderBranchIds(data, actor.branchIds),
              orderIds: <String>[cleanOrderId],
              actor: actor,
              payload: {
                'action': action,
                if (reason != null) 'reason': reason,
                'isAutoAccepted': isAutoAccepted,
                'requestCancellationOnly': requestCancellationOnly,
                if (isRecallTransition) 'isRecall': true,
                if (isRecallTransition)
                  'previousStatus': (data['status'] ?? '').toString(),
                'fallback': true,
              },
              result: {
                'message': _kdsMessage(action, requestCancellationOnly),
                if (isRecallTransition) 'isRecall': true,
              },
            ),
            SetOptions(merge: true),
          )
          .timeout(const Duration(seconds: 10));
    } catch (auditError, stackTrace) {
      AppLogger.error('KDS: fallback pre-write operation failed', error: auditError, stackTrace: stackTrace);
    }

    // Use direct update() — safe with FieldValue.delete() on Flutter Web.
    await ref.update(update).timeout(writeTimeout);

    if (isRecallTransition) {
      final riderId = (data['riderId'] ?? '').toString().trim();
      if (riderId.isNotEmpty) {
        try {
          final driverRef = _orders.firestore
              .collection(AppConstants.collectionStaff)
              .doc(riderId);
          final driverDoc = await driverRef.get().timeout(writeTimeout);
          if (driverDoc.exists) {
            final driverData = driverDoc.data() ?? <String, dynamic>{};
            final currentOrderId = driverData['currentOrderId']?.toString();
            final assignedOrderId = driverData['assignedOrderId']?.toString();
            if (currentOrderId == null ||
                currentOrderId == cleanOrderId ||
                assignedOrderId == cleanOrderId) {
              await driverRef.update({
                'status': 'online',
                'driverStatus': 'online',
                'isAvailable': true,
                'assignedOrderId': '',
                'currentOrderId': FieldValue.delete(),
                'currentOfferOrderId': FieldValue.delete(),
                'updatedAt': FieldValue.serverTimestamp(),
              }).timeout(writeTimeout);
            }
          }
        } catch (driverReleaseErr, driverReleaseStack) {
          AppLogger.error(
            'KDS: Driver release skipped after fallback recall',
            error: driverReleaseErr,
            stackTrace: driverReleaseStack,
            context: {'orderId': cleanOrderId, 'riderId': riderId},
          );
        }
      }
    }

    return {
      'message': _kdsMessage(action, requestCancellationOnly),
      'data': data,
      'updatedStatus': update['status'],
      'updatedOrderStatus': update['orderStatus'],
      'isRecall': isRecallTransition,
    };
  }

  Future<Map<String, dynamic>> removeOrderItem({
    required String orderId,
    required int itemIndex,
    required String operationId,
    required PosMutationActor actor,
    String? reason,
  }) async {
    final cleanOrderId = _cleanId(orderId);
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireOrderAction(
      orderId: cleanOrderId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'remove this order item',
    );
    final ref = _orders.doc(cleanOrderId);
    final opRef = _operations.doc(cleanOperationId);
    Map<String, dynamic>? itemToRestore;
    List<String> orderBranches = const [];

    final result = await _runSafeTransaction<Map<String, dynamic>>((tx) async {
      final opSnap = await tx.get(opRef);
      if (opSnap.exists) {
        final prior = _resultFromOperation<Map<String, dynamic>>(
          opSnap,
          (data) => data,
        );
        if (prior != null) return prior;
      }
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Order not found.');
      final data = _docDataMap(snap);
      if (PosOrderLifecycle.isPaymentCaptured(data)) {
        throw StateError('Paid orders cannot be edited from POS.');
      }
      if (PosOrderLifecycle.isCancelled(data) ||
          PosOrderLifecycle.isCompleted(data)) {
        throw StateError('Closed orders cannot be edited from POS.');
      }
      final items = _mapList(data['items']);
      if (itemIndex < 0 || itemIndex >= items.length) {
        throw StateError('That item was already removed. Refresh POS.');
      }
      final removed = items.removeAt(itemIndex);
      if (items.isEmpty) {
        throw StateError(
          'Use the cancellation flow instead of removing the final item.',
        );
      }
      if (data['inventoryDeducted'] == true) {
        itemToRestore = Map<String, dynamic>.from(removed);
        orderBranches = _orderBranchIds(data);
      }
      final discountPercent = _money(data['discountPercent']);
      final couponDiscount = _money(data['couponDiscount']);
      final promoDiscount = _money(data['promoDiscount']);
      final rawBreakdown = data['discountBreakdown'];
      final discountBreakdown = rawBreakdown is Map
          ? Map<String, dynamic>.from(rawBreakdown)
          : null;
      final explicitDiscount = discountPercent > 0
          ? 0.0
          : DiscountEngine.resolveOrderDiscount(data);
      final prevSubtotal = _money(data['subtotal']);
      final prevTaxAmount = _money(data['taxAmount'] ?? data['tax']);
      final prevExclusiveTax = _money(data['exclusiveTaxAmount']);
      final prevInclusiveTax = _money(data['inclusiveTaxAmount']);
      var totals = _totalsFromItems(
        items,
        discountPercent: discountPercent,
        explicitDiscount: explicitDiscount,
        couponDiscount: couponDiscount,
        promoDiscount: promoDiscount,
        discountBreakdown: discountBreakdown,
        deliveryFee: _money(data['deliveryFee']),
      );
      if (!totals.containsKey('taxAmount') &&
          prevTaxAmount > 0 &&
          prevSubtotal > 0) {
        final nextSubtotal = _money(totals['subtotal']);
        final ratio = (nextSubtotal / prevSubtotal).clamp(0.0, 1.0);
        final scaledExclusive = prevExclusiveTax > 0
            ? _roundMoney(prevExclusiveTax * ratio)
            : _roundMoney((prevTaxAmount - prevInclusiveTax).clamp(0, prevTaxAmount) * ratio);
        final scaledInclusive = prevInclusiveTax > 0
            ? _roundMoney(prevInclusiveTax * ratio)
            : 0.0;
        final scaledTotalTax = _roundMoney(scaledExclusive + scaledInclusive);
        totals = {
          ...totals,
          'exclusiveTaxAmount': scaledExclusive,
          'inclusiveTaxAmount': scaledInclusive,
          'taxAmount': scaledTotalTax,
          'tax': scaledTotalTax,
          'totalAmount': _roundMoney(_money(totals['totalAmount']) + scaledExclusive),
        };
      }
      final completedSync = _syncCompletedLists(items);

      final newTotal = _money(totals['totalAmount']);
      final paidAmount = _money(data['paidAmount']);
      final newBalanceDue =
          _roundMoney((newTotal - paidAmount).clamp(0, double.infinity));
      final isPaid = newBalanceDue <= 0.001 && newTotal > 0;

      final cancelledEntry = {
        ...removed,
        'isCancelled': true,
        'status': 'cancelled',
        'itemStatus': 'cancelled',
        'isVoided': true,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        'cancelledAt': DateTime.now().toIso8601String(),
        'cancelledBy': actor.name,
      };

      final existingPrevCount =
          _intValue(data['previousItemCount'], fallback: 0);
      final nextPrevCount = (existingPrevCount > 0 && itemIndex < existingPrevCount)
          ? (existingPrevCount - 1)
          : (existingPrevCount > items.length ? items.length : existingPrevCount);
      final nextHasActiveAddOns = data['hasActiveAddOns'] == true &&
          (nextPrevCount > 0 || items.any((it) => it['isAddOnItem'] == true));

      tx.update(ref, {
        'items': items,
        ...totals,
        if (!totals.containsKey('taxAmount') && data.containsKey('taxAmount')) ...{
          'taxAmount': 0.0,
          'tax': 0.0,
          'exclusiveTaxAmount': 0.0,
          'inclusiveTaxAmount': 0.0,
        },
        'balanceDue': newBalanceDue,
        if (isPaid && data['paymentStatus'] != 'paid') 'paymentStatus': 'paid',
        if (data.containsKey('previousItemCount'))
          'previousItemCount': nextPrevCount,
        if (data.containsKey('hasActiveAddOns'))
          'hasActiveAddOns': nextHasActiveAddOns,
        'cancelledItems': FieldValue.arrayUnion([cancelledEntry]),
        'completedItems': completedSync['completedItems'],
        'completedItemLineIds': completedSync['completedItemLineIds'],
        'lastUpdated': FieldValue.serverTimestamp(),
        'lastItemRemovalOperationId': cleanOperationId,
        'lastOrderOperationId': cleanOperationId,
        'posItemRemovalOperationIds': FieldValue.arrayUnion([cleanOperationId]),
      });
      final result = {
        'removed': true,
        'removedItem': _safePayload(removed),
        'currentTableOrderId': cleanOrderId,
      };
      _writeOperation(
        tx,
        opRef,
        type: 'order_item_remove',
        status: 'synced',
        branchIds: _orderBranchIds(data),
        orderIds: <String>[cleanOrderId],
        actor: actor,
        payload: {'itemIndex': itemIndex},
        result: result,
        isExistingOperation: opSnap.exists,
      );
      return result;
    }, timeout: writeTimeout);

    if (itemToRestore != null) {
      unawaited(
        InventoryService()
            .restoreSpecificItems(
          orderId: cleanOrderId,
          items: [itemToRestore!],
          branchIds: orderBranches,
          recordedBy: actor.id,
          reason: 'Dish cancelled from order',
        )
            .catchError((e) {
          AppLogger.error(
            'POS: Background ingredient restoration failed on dish cancel',
            error: e,
            context: {'orderId': cleanOrderId},
          );
        }),
      );
    }

    return result;
  }

  Future<void> reconcileTable({
    required String branchId,
    required String tableId,
    required PosMutationActor actor,
    String? operationId,
    String? tableName,
    String reason = 'pos_client_reconcile',
    List<String>? excludeOrderIds,
    String? recallOrderId,
  }) async {
    final cleanOperationId = _operationDocId(operationId ??
        'table_reconcile_${branchId}_${tableId}_${DateTime.now().microsecondsSinceEpoch}');
    PosDirectWriteGuard.requireTableAction(
      branchId: branchId,
      tableId: tableId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'refresh this table',
    );

    // 1. Pre-fetch candidates outside the transaction
    final activeCand = await _fetchActiveTableOrders(
      branchId: branchId,
      tableId: tableId,
      tableName: tableName,
      excludeOrderIds: excludeOrderIds,
    );
    final openQrSessionsCand = await _fetchOpenQrSessionsForTable(
      branchId: branchId,
      tableId: tableId,
    );
    final openQrRequestsCand = await _fetchOpenQrServiceRequestsForTableRaw(
      branchId: branchId,
      tableId: tableId,
    );

    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(branchId);
    final opRef = _operations.doc(cleanOperationId);
    String? occupiedResId;
    var hasActiveQrActivity = false;

    // 2. Run the transaction
    await _runSafeTransaction<void>((tx) async {
      final opSnap = await tx.get(opRef);
      if (opSnap.exists) {
        final prior = _resultFromOperation<Map<String, dynamic>>(
          opSnap,
          (data) => data,
        );
        if (prior != null) return;
      }

      final branchSnap = await tx.get(branchRef);
      final branchData = _docDataMap(branchSnap);
      final tablesRoot = _tableRootKey(branchData, tableId: tableId);
      final secondaryRoot = _secondaryTableRootKey(branchData, tablesRoot);

      // Look up target table across Tables, tables, and DineInTables roots
      dynamic targetRaw;
      for (final root in const ['Tables', 'tables', 'DineInTables']) {
        final rawRoot = branchData[root];
        if (rawRoot is Map && rawRoot.containsKey(tableId)) {
          targetRaw = rawRoot[tableId];
          break;
        }
      }

      final targetData =
          targetRaw is Map ? _safePayload(targetRaw) : <String, dynamic>{};
      occupiedResId = targetData['occupiedReservationId']?.toString().trim();

      final orderRefs = activeCand.map((d) => d.reference).toList();
      final snaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in orderRefs) {
        snaps.add(await tx.get(r));
      }
      final validOrderSnaps = snaps.where((s) {
        if (!s.exists) return false;
        final data = _docDataMap(s);
        if (data.isEmpty) return false;
        if (excludeOrderIds != null && excludeOrderIds.contains(s.id)) return false;
        return PosOrderLifecycle.isActiveDineInTableOccupant(
          data,
          tableId: tableId,
          tableName: tableName,
        );
      }).toList();

      final sessionSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final s in openQrSessionsCand) {
        sessionSnaps.add(await tx.get(s.reference));
      }
      final validSessionSnaps = sessionSnaps.where((s) {
        if (!s.exists) return false;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        return d['tableId']?.toString().trim() == tableId &&
            const {'open', 'ordering', 'waiting_payment'}.contains(status);
      }).toList();

      final requestSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in openQrRequestsCand) {
        requestSnaps.add(await tx.get(r.reference));
      }
      final validRequestSnaps = requestSnaps.where((s) {
        if (!s.exists) return false;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        return d['tableId']?.toString().trim() == tableId &&
            const {'pending', 'acknowledged', 'open', 'in_progress'}
                .contains(status);
      }).toList();

      final currentStatus = targetData['status']?.toString().trim().toLowerCase();
      final hasActiveDiningOrders = validOrderSnaps.isNotEmpty;
      final hasActiveQrSession = validSessionSnaps.isNotEmpty;
      final hasOpenQrRequest = validRequestSnaps.isNotEmpty;
      hasActiveQrActivity = hasActiveQrSession || hasOpenQrRequest;

      if (!hasActiveDiningOrders) {
        if (hasActiveQrSession || hasOpenQrRequest) {
          // Do NOT flip table to dirty or wipe QR metadata while a QR session
          // or service request is still open on this table.
          final activeSessionId = hasActiveQrSession
              ? validSessionSnaps.first.id
              : targetData['qrSessionId']?.toString().trim();
          final existingOccupiedSource =
              targetData['occupiedSource']?.toString().trim() ?? '';
          final nextOccupiedSource = existingOccupiedSource.isNotEmpty
              ? existingOccupiedSource
              : 'qr_session';
          final keepUpdates = <String, dynamic>{
            if (currentStatus == 'dirty') '$tablesRoot.$tableId.status': 'occupied',
            '$tablesRoot.$tableId.occupiedSource': nextOccupiedSource,
            '$tablesRoot.$tableId.currentOrderId': FieldValue.delete(),
            '$tablesRoot.$tableId.activeOrderIds': <String>[],
            if (hasActiveQrSession) '$tablesRoot.$tableId.qrSessionActive': true,
            if (activeSessionId != null && activeSessionId.isNotEmpty)
              '$tablesRoot.$tableId.qrSessionId': activeSessionId,
            '$tablesRoot.$tableId.dirtyAt': FieldValue.delete(),
            '$tablesRoot.$tableId.lastTableReconciledAt':
                FieldValue.serverTimestamp(),
            '$tablesRoot.$tableId.lastTableReconcileReason': reason,
            '$tablesRoot.$tableId.lastTableReconciledBy': actor.id,
            'lastPosTableOperationId': cleanOperationId,
            if (secondaryRoot != null) ...{
              if (currentStatus == 'dirty')
                '$secondaryRoot.$tableId.status': 'occupied',
              '$secondaryRoot.$tableId.occupiedSource': nextOccupiedSource,
              '$secondaryRoot.$tableId.currentOrderId': FieldValue.delete(),
              '$secondaryRoot.$tableId.activeOrderIds': <String>[],
              if (hasActiveQrSession)
                '$secondaryRoot.$tableId.qrSessionActive': true,
              if (activeSessionId != null && activeSessionId.isNotEmpty)
                '$secondaryRoot.$tableId.qrSessionId': activeSessionId,
              '$secondaryRoot.$tableId.dirtyAt': FieldValue.delete(),
            },
          };
          tx.update(branchRef, keepUpdates);
        } else {
          // Table has no active dining orders and no active QR activity. If it was
          // occupied, dirty, or previously held an order/session, transition/keep dirty for cleaning.
          final hadDiningActivity = currentStatus == 'occupied' ||
              currentStatus == 'dirty' ||
              currentStatus == 'seated' ||
              targetData['currentOrderId'] != null ||
              targetData['occupiedAt'] != null ||
              reason.startsWith('kds_transition') ||
              reason == 'payment_finalized';

          if (hadDiningActivity) {
            tx.update(
                branchRef,
                _tableDirtyUpdate(
                  tableRoot: tablesRoot,
                  secondaryRoot: secondaryRoot,
                  tableId: tableId,
                  actor: actor,
                  operationId: cleanOperationId,
                  reason: reason,
                ));
          }
        }
      } else {
        final existingCurrentOrderId =
            targetData['currentOrderId']?.toString().trim() ?? '';
        final preserveExistingCurrent = recallOrderId != null &&
            recallOrderId.isNotEmpty &&
            currentStatus == 'occupied' &&
            existingCurrentOrderId.isNotEmpty &&
            existingCurrentOrderId != recallOrderId &&
            validOrderSnaps.any((s) => s.id == existingCurrentOrderId);
        final currentId = preserveExistingCurrent
            ? existingCurrentOrderId
            : validOrderSnaps.first.id;
        final orderIdList = validOrderSnaps.map<String>((doc) => doc.id).toList();
        final nextSessionId = hasActiveQrSession
            ? validSessionSnaps.first.id
            : targetData['qrSessionId']?.toString().trim();
        final hasQrOrder = validOrderSnaps
            .any((s) => PosOrderLifecycle.isQrOrder(_docDataMap(s)));
        final existingSource =
            targetData['occupiedSource']?.toString().trim() ?? '';
        final nextOccupiedSource =
            (hasActiveQrSession || (hasQrOrder && existingSource == 'qr_session'))
                ? 'qr_session'
                : 'pos_order';
        tx.update(branchRef, {
          '$tablesRoot.$tableId.status': 'occupied',
          '$tablesRoot.$tableId.occupiedSource': nextOccupiedSource,
          '$tablesRoot.$tableId.currentOrderId': currentId,
          '$tablesRoot.$tableId.activeOrderIds': orderIdList,
          if (hasActiveQrSession) '$tablesRoot.$tableId.qrSessionActive': true,
          if (hasActiveQrSession && nextSessionId != null && nextSessionId.isNotEmpty)
            '$tablesRoot.$tableId.qrSessionId': nextSessionId,
          '$tablesRoot.$tableId.dirtyAt': FieldValue.delete(),
          '$tablesRoot.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
          '$tablesRoot.$tableId.lastTableReconcileReason': reason,
          '$tablesRoot.$tableId.lastTableReconciledBy': actor.id,
          'lastPosTableOperationId': cleanOperationId,
          if (secondaryRoot != null) ...{
            '$secondaryRoot.$tableId.status': 'occupied',
            '$secondaryRoot.$tableId.occupiedSource': nextOccupiedSource,
            '$secondaryRoot.$tableId.currentOrderId': currentId,
            '$secondaryRoot.$tableId.activeOrderIds': orderIdList,
            if (hasActiveQrSession)
              '$secondaryRoot.$tableId.qrSessionActive': true,
            if (hasActiveQrSession && nextSessionId != null && nextSessionId.isNotEmpty)
              '$secondaryRoot.$tableId.qrSessionId': nextSessionId,
            '$secondaryRoot.$tableId.dirtyAt': FieldValue.delete(),
          },
        });
      }

      _writeOperation(
        tx,
        opRef,
        type: 'table_reconcile',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: validOrderSnaps.map<String>((doc) => doc.id).toList(growable: false),
        actor: actor,
        payload: {
          'tableId': tableId,
          if (tableName != null) 'tableName': tableName,
          'reason': reason,
        },
        result: {
          'activeOrders': validOrderSnaps.length,
          'activeQrSessions': validSessionSnaps.length,
          'openQrRequests': validRequestSnaps.length,
          if (validOrderSnaps.isEmpty && !hasActiveQrActivity && occupiedResId != null)
            'completedReservationId': occupiedResId,
        },
        isExistingOperation: opSnap.exists,
      );
      if (opSnap.exists) {
        return; // Avoid re-invoking on already reconciled
      }
    }, timeout: writeTimeout);

    // Do NOT auto-complete seated reservations when moving guests between tables
    // or while QR sessions / requests remain active on this table.
    const moveOutReasons = {
      'table_shifted_out',
      'tables_merged_secondary_freed',
      'table_transfer_source',
    };
    if (!hasActiveQrActivity && !moveOutReasons.contains(reason)) {
      unawaited(
        ReservationService().completeSeatedReservationForTable(
          branchId: branchId,
          tableId: tableId,
          reservationId: occupiedResId,
          actor: actor.id,
          reason: 'Table reconciled: orders completed and cleared',
        ),
      );
    }
  }

  Future<List<String>> shiftTable({
    required String branchId,
    required String fromTableId,
    required String toTableId,
    required String toTableName,
    required PosMutationActor actor,
    String? operationId,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanFromTableId = _cleanId(fromTableId);
    final cleanToTableId = _cleanId(toTableId);

    if (cleanFromTableId == cleanToTableId) {
      throw ArgumentError('Source and destination tables must be different.');
    }

    final cleanOperationId = _operationDocId(operationId ??
        'shift_table_${cleanBranchId}_${cleanFromTableId}_${cleanToTableId}_${DateTime.now().microsecondsSinceEpoch}');
    PosDirectWriteGuard.requireTableAction(
      branchId: cleanBranchId,
      tableId: cleanToTableId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'shift orders to this table',
    );

    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(cleanBranchId);
    final opRef = _operations.doc(cleanOperationId);

    // Discover source table name so we can match loose legacy orders by tableName
    String? fromTableName;
    try {
      final branchSnapPreview = await branchRef.get().timeout(writeTimeout);
      final previewData = _docDataMap(branchSnapPreview);
      for (final root in const ['Tables', 'tables', 'DineInTables']) {
        final rawRoot = previewData[root];
        if (rawRoot is Map && rawRoot[cleanFromTableId] is Map) {
          final tMap = _safePayload(rawRoot[cleanFromTableId] as Map);
          final n = (tMap['name'] ?? tMap['tableName'])?.toString().trim();
          if (n != null && n.isNotEmpty) {
            fromTableName = n;
          }
          break;
        }
      }
    } catch (_) {}

    final activeOrders = await _fetchActiveTableOrders(
      branchId: cleanBranchId,
      tableId: cleanFromTableId,
      tableName: fromTableName,
    );
    final sourceSessionsCand = await _fetchOpenQrSessionsForTable(
      branchId: cleanBranchId,
      tableId: cleanFromTableId,
    );
    final sourceRequestsCand = await _fetchOpenQrServiceRequestsForTableRaw(
      branchId: cleanBranchId,
      tableId: cleanFromTableId,
    );

    // Pre-fetch destination conflict candidates even if target status == 'available'
    final targetOrdersCand = await _fetchActiveTableOrders(
      branchId: cleanBranchId,
      tableId: cleanToTableId,
      tableName: toTableName,
    );
    final targetSessionsCand = await _fetchOpenQrSessionsForTable(
      branchId: cleanBranchId,
      tableId: cleanToTableId,
    );
    final targetRequestsCand = await _fetchOpenQrServiceRequestsForTableRaw(
      branchId: cleanBranchId,
      tableId: cleanToTableId,
    );

    var idempotentReplay = false;

    final orderIds = await _runSafeTransaction<List<String>>((tx) async {
      final opSnap = await tx.get(opRef);
      if (opSnap.exists) {
        final prior = _resultFromOperation<List<String>>(
          opSnap,
          (data) => _stringList(data['orderIds']),
        );
        if (prior != null) {
          idempotentReplay = true;
          return prior;
        }
      }

      if (activeOrders.isEmpty &&
          sourceSessionsCand.isEmpty &&
          sourceRequestsCand.isEmpty) {
        throw StateError('No active orders found on source table to shift.');
      }

      final branchSnap = await tx.get(branchRef);
      final branchData = _docDataMap(branchSnap);
      final tablesRoot = _tableRootKey(branchData, tableId: cleanToTableId);
      final secondaryRoot = _secondaryTableRootKey(branchData, tablesRoot);
      final rawTables = branchData[tablesRoot];
      Map<String, dynamic> sourceTableData = <String, dynamic>{};
      if (rawTables is Map) {
        if (rawTables[cleanFromTableId] is Map) {
          sourceTableData = _safePayload(rawTables[cleanFromTableId] as Map);
        }
        if (rawTables[cleanToTableId] is Map) {
          final targetMap = _safePayload(rawTables[cleanToTableId] as Map);
          final targetStatus = (targetMap['status'] ?? 'available')
              .toString()
              .trim()
              .toLowerCase();
          if (targetStatus != 'available') {
            throw StateError(
              'Destination table is not available. Refresh the floor plan.',
            );
          }
          if (targetMap['qrSessionActive'] == true &&
              (targetMap['qrSessionId']?.toString().trim().isNotEmpty ??
                  false)) {
            throw StateError(
              'Destination table has an active QR session. Refresh the floor plan.',
            );
          }
        }
      }

      // Verify destination has no active orders, open QR sessions, or open requests inside tx
      for (final doc in targetOrdersCand) {
        final s = await tx.get(doc.reference);
        if (!s.exists) continue;
        final d = _docDataMap(s);
        if (PosOrderLifecycle.isActiveDineInTableOccupant(
          d,
          tableId: cleanToTableId,
          tableName: toTableName,
        )) {
          throw StateError(
            'Destination table already has an active order. Refresh the floor plan.',
          );
        }
      }
      for (final doc in targetSessionsCand) {
        final s = await tx.get(doc.reference);
        if (!s.exists) continue;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        if (const {'open', 'ordering', 'waiting_payment'}.contains(status)) {
          throw StateError(
            'Destination table already has an active QR session. Refresh the floor plan.',
          );
        }
      }
      for (final doc in targetRequestsCand) {
        final s = await tx.get(doc.reference);
        if (!s.exists) continue;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        if (const {'pending', 'acknowledged', 'open', 'in_progress'}
            .contains(status)) {
          throw StateError(
            'Destination table already has an open QR service request. Refresh the floor plan.',
          );
        }
      }

      // Re-read all source orders, QR sessions, and service requests sequentially inside tx
      final orderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final doc in activeOrders) {
        orderSnaps.add(await tx.get(doc.reference));
      }
      final sessionSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final doc in sourceSessionsCand) {
        sessionSnaps.add(await tx.get(doc.reference));
      }
      final requestSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final doc in sourceRequestsCand) {
        requestSnaps.add(await tx.get(doc.reference));
      }

      final validOrderSnaps = orderSnaps.where((snap) {
        if (!snap.exists) return false;
        final data = _docDataMap(snap);
        return PosOrderLifecycle.isActiveDineInTableOccupant(
          data,
          tableId: cleanFromTableId,
          tableName: fromTableName,
        );
      }).toList(growable: false);

      final validSessionSnaps = sessionSnaps.where((snap) {
        if (!snap.exists) return false;
        final data = _docDataMap(snap);
        final status = (data['status'] ?? '').toString().trim().toLowerCase();
        return data['tableId']?.toString().trim() == cleanFromTableId &&
            const {'open', 'ordering', 'waiting_payment'}.contains(status);
      }).toList(growable: false);

      final validRequestSnaps = requestSnaps.where((snap) {
        if (!snap.exists) return false;
        final data = _docDataMap(snap);
        final status = (data['status'] ?? '').toString().trim().toLowerCase();
        return data['tableId']?.toString().trim() == cleanFromTableId &&
            const {'pending', 'acknowledged', 'open', 'in_progress'}
                .contains(status);
      }).toList(growable: false);

      if (validOrderSnaps.isEmpty &&
          validSessionSnaps.isEmpty &&
          validRequestSnaps.isEmpty) {
        throw StateError('No active orders found on source table to shift.');
      }

      final shiftedIds = <String>[];
      for (final snap in validOrderSnaps) {
        final data = _docDataMap(snap);
        shiftedIds.add(snap.id);
        final prevTableName = (data['tableName'] ??
                data['tableNumber'] ??
                fromTableName ??
                '')
            .toString()
            .trim();
        tx.update(snap.reference, {
          'tableId': cleanToTableId,
          'tableName': toTableName,
          'tableNumber': toTableName,
          'previousTableId': cleanFromTableId,
          'previousTableName': prevTableName,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastTableShiftOperationId': cleanOperationId,
          'posOperationIds': FieldValue.arrayUnion([cleanOperationId]),
          'tableShiftHistory': FieldValue.arrayUnion([
            {
              'fromTableId': cleanFromTableId,
              if (prevTableName.isNotEmpty) 'fromTableName': prevTableName,
              'toTableId': cleanToTableId,
              'toTableName': toTableName,
              'shiftedAt': Timestamp.now(),
              'shiftedBy': actor.id,
            }
          ]),
        });
      }

      // Migrate QR sessions atomically inside the transaction
      for (final snap in validSessionSnaps) {
        tx.update(snap.reference, {
          'tableId': cleanToTableId,
          'tableName': toTableName,
          'tableNumber': toTableName,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastActivityAt': FieldValue.serverTimestamp(),
          'lastOrderUpdateAt': FieldValue.serverTimestamp(),
          'lastTableShiftOperationId': cleanOperationId,
          'qrSessionRevision': FieldValue.increment(1),
        });
      }

      // Migrate open QR service requests atomically inside the transaction
      for (final snap in validRequestSnaps) {
        tx.update(snap.reference, {
          'tableId': cleanToTableId,
          'tableName': toTableName,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastUpdatedAt': FieldValue.serverTimestamp(),
          'lastTableShiftOperationId': cleanOperationId,
        });
      }

      // Update source & destination table metadata atomically inside tx,
      // preserving qrSessionActive / qrSessionId / occupiedSource on target.
      final shiftedSessionId = validSessionSnaps.isNotEmpty
          ? validSessionSnaps.first.id
          : (sourceTableData['qrSessionActive'] == true
              ? sourceTableData['qrSessionId']?.toString().trim()
              : null);
      final hasQrSession =
          shiftedSessionId != null && shiftedSessionId.isNotEmpty;
      final currentOrderId = shiftedIds.isNotEmpty ? shiftedIds.first : null;
      final sourceOccupiedSource =
          sourceTableData['occupiedSource']?.toString().trim() ?? '';
      final targetOccupiedSource = sourceOccupiedSource.isNotEmpty
          ? sourceOccupiedSource
          : (hasQrSession ? 'qr_session' : 'pos_order');

      final tableUpdates = <String, Object?>{
        // Source -> dirty, cleared of active refs & QR metadata
        '$tablesRoot.$cleanFromTableId.status': 'dirty',
        '$tablesRoot.$cleanFromTableId.currentOrderId': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.activeOrderIds': <String>[],
        '$tablesRoot.$cleanFromTableId.occupiedSource': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.occupiedAt': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.occupiedBy': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.guestCount': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.reservationId': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.occupiedReservationId':
            FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.seatingHoldId': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.seatingHoldExpiresAt':
            FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.qrSessionActive': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.qrSessionId': FieldValue.delete(),
        '$tablesRoot.$cleanFromTableId.dirtyAt': FieldValue.serverTimestamp(),
        '$tablesRoot.$cleanFromTableId.lastTableReconciledAt':
            FieldValue.serverTimestamp(),
        '$tablesRoot.$cleanFromTableId.lastTableReconcileReason':
            'table_shifted_out',
        '$tablesRoot.$cleanFromTableId.lastTableReconciledBy': actor.id,
        // Target -> occupied with carried-over refs & QR metadata
        '$tablesRoot.$cleanToTableId.status': 'occupied',
        '$tablesRoot.$cleanToTableId.occupiedSource': targetOccupiedSource,
        '$tablesRoot.$cleanToTableId.tableName': toTableName,
        '$tablesRoot.$cleanToTableId.dirtyAt': FieldValue.delete(),
        '$tablesRoot.$cleanToTableId.activeOrderIds': shiftedIds,
        if (currentOrderId != null)
          '$tablesRoot.$cleanToTableId.currentOrderId': currentOrderId
        else
          '$tablesRoot.$cleanToTableId.currentOrderId': FieldValue.delete(),
        if (hasQrSession) ...{
          '$tablesRoot.$cleanToTableId.qrSessionActive': true,
          '$tablesRoot.$cleanToTableId.qrSessionId': shiftedSessionId,
        },
        if (sourceTableData['occupiedAt'] != null)
          '$tablesRoot.$cleanToTableId.occupiedAt':
              sourceTableData['occupiedAt'],
        if (sourceTableData['occupiedBy'] != null)
          '$tablesRoot.$cleanToTableId.occupiedBy':
              sourceTableData['occupiedBy'],
        if (sourceTableData['guestCount'] != null)
          '$tablesRoot.$cleanToTableId.guestCount':
              sourceTableData['guestCount'],
        if (sourceTableData['reservationId'] != null)
          '$tablesRoot.$cleanToTableId.reservationId':
              sourceTableData['reservationId'],
        if (sourceTableData['occupiedReservationId'] != null)
          '$tablesRoot.$cleanToTableId.occupiedReservationId':
              sourceTableData['occupiedReservationId'],
        if (sourceTableData['seatingHoldId'] != null)
          '$tablesRoot.$cleanToTableId.seatingHoldId':
              sourceTableData['seatingHoldId'],
        '$tablesRoot.$cleanToTableId.lastTableReconciledAt':
            FieldValue.serverTimestamp(),
        '$tablesRoot.$cleanToTableId.lastTableReconcileReason':
            'table_shifted_in',
        '$tablesRoot.$cleanToTableId.lastTableReconciledBy': actor.id,
        'lastPosTableOperationId': cleanOperationId,
      };
      if (secondaryRoot != null) {
        tableUpdates.addAll({
          '$secondaryRoot.$cleanFromTableId.status': 'dirty',
          '$secondaryRoot.$cleanFromTableId.currentOrderId': FieldValue.delete(),
          '$secondaryRoot.$cleanFromTableId.activeOrderIds': <String>[],
          '$secondaryRoot.$cleanFromTableId.occupiedSource': FieldValue.delete(),
          '$secondaryRoot.$cleanFromTableId.qrSessionActive': FieldValue.delete(),
          '$secondaryRoot.$cleanFromTableId.qrSessionId': FieldValue.delete(),
          '$secondaryRoot.$cleanFromTableId.dirtyAt':
              FieldValue.serverTimestamp(),
          '$secondaryRoot.$cleanToTableId.status': 'occupied',
          '$secondaryRoot.$cleanToTableId.occupiedSource': targetOccupiedSource,
          '$secondaryRoot.$cleanToTableId.activeOrderIds': shiftedIds,
          if (currentOrderId != null)
            '$secondaryRoot.$cleanToTableId.currentOrderId': currentOrderId
          else
            '$secondaryRoot.$cleanToTableId.currentOrderId': FieldValue.delete(),
          if (hasQrSession) ...{
            '$secondaryRoot.$cleanToTableId.qrSessionActive': true,
            '$secondaryRoot.$cleanToTableId.qrSessionId': shiftedSessionId,
          },
          '$secondaryRoot.$cleanToTableId.dirtyAt': FieldValue.delete(),
        });
      }
      tx.update(branchRef, tableUpdates);

      _writeOperation(
        tx,
        opRef,
        type: 'table_shift',
        status: 'synced',
        branchIds: <String>[cleanBranchId],
        orderIds: shiftedIds,
        actor: actor,
        payload: {
          'fromTableId': cleanFromTableId,
          if (fromTableName != null) 'fromTableName': fromTableName,
          'toTableId': cleanToTableId,
          'toTableName': toTableName,
        },
        result: {
          'orderIds': shiftedIds,
          'sessionsShifted': validSessionSnaps.length,
          'requestsShifted': validRequestSnaps.length,
        },
        isExistingOperation: opSnap.exists,
      );

      return shiftedIds;
    }, timeout: writeTimeout);

    if (idempotentReplay) {
      return orderIds;
    }

    return orderIds;
  }

  Future<List<String>> mergeTables({
    required String branchId,
    required String primaryTableId,
    required String primaryTableName,
    required List<String> secondaryTableIds,
    required PosMutationActor actor,
    String? operationId,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanPrimaryTableId = _cleanId(primaryTableId);
    final cleanSecondaryIds = secondaryTableIds
        .map(_cleanId)
        .where((id) => id != cleanPrimaryTableId && id.isNotEmpty)
        .toSet()
        .toList();

    if (cleanSecondaryIds.isEmpty) {
      throw ArgumentError('At least one secondary table is required to merge.');
    }

    final cleanOperationId = _operationDocId(operationId ??
        'merge_tables_${cleanBranchId}_${cleanPrimaryTableId}_${DateTime.now().microsecondsSinceEpoch}');
    PosDirectWriteGuard.requireTableAction(
      branchId: cleanBranchId,
      tableId: cleanPrimaryTableId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'merge tables',
    );

    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(cleanBranchId);
    final branchSnap = await branchRef.get().timeout(writeTimeout);
    final branchData = _docDataMap(branchSnap);
    final tablesRoot = _tableRootKey(branchData, tableId: cleanPrimaryTableId);
    final rawTables = branchData[tablesRoot];
    final tablesMap = rawTables is Map ? _safePayload(rawTables) : <String, dynamic>{};

    if (!tablesMap.containsKey(cleanPrimaryTableId)) {
      throw StateError('Primary table was not found. Refresh the floor plan.');
    }

    final pendingUpdates =
        <MapEntry<DocumentReference<Map<String, dynamic>>, Map<String, Object?>>>[];
    final allMergedOrderIds = <String>[];

    for (final secId in cleanSecondaryIds) {
      if (!tablesMap.containsKey(secId)) {
        throw StateError('Secondary table $secId was not found. Refresh the floor plan.');
      }
      final secData = tablesMap[secId] is Map
          ? _safePayload(tablesMap[secId] as Map)
          : <String, dynamic>{};
      final secName =
          (secData['name'] ?? secData['tableName'])?.toString().trim();

      final activeOrders = await _fetchActiveTableOrders(
        branchId: cleanBranchId,
        tableId: secId,
        tableName: secName,
      );
      for (final doc in activeOrders) {
        final orderData = doc.data();
        final prevTableName = (orderData['tableName'] ??
                orderData['tableNumber'] ??
                secName ??
                '')
            .toString()
            .trim();
        allMergedOrderIds.add(doc.id);
        pendingUpdates.add(MapEntry(doc.reference, {
          'tableId': cleanPrimaryTableId,
          'tableName': primaryTableName,
          'tableNumber': primaryTableName,
          'previousTableId': secId,
          'previousTableName': prevTableName,
          'mergedFromTableId': secId,
          'lastUpdated': FieldValue.serverTimestamp(),
          'posOperationIds': FieldValue.arrayUnion([cleanOperationId]),
          'tableMergeHistory': FieldValue.arrayUnion([
            {
              'originalTableId': secId,
              if (prevTableName.isNotEmpty) 'originalTableName': prevTableName,
              'mergedIntoTableId': cleanPrimaryTableId,
              'mergedIntoTableName': primaryTableName,
              'mergedAt': Timestamp.now(),
              'mergedBy': actor.id,
            }
          ]),
        }));
      }

      // Migrate active QR sessions from secondary table to primary merged table
      final secSessions = await _fetchOpenQrSessionsForTable(
        branchId: cleanBranchId,
        tableId: secId,
      );
      for (final doc in secSessions) {
        pendingUpdates.add(MapEntry(doc.reference, {
          'tableId': cleanPrimaryTableId,
          'tableName': primaryTableName,
          'tableNumber': primaryTableName,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastActivityAt': FieldValue.serverTimestamp(),
          'lastOrderUpdateAt': FieldValue.serverTimestamp(),
          'qrSessionRevision': FieldValue.increment(1),
        }));
      }

      // Migrate open QR service requests from secondary table to primary merged table
      final secRequests = await _fetchOpenQrServiceRequestsForTableRaw(
        branchId: cleanBranchId,
        tableId: secId,
      );
      for (final doc in secRequests) {
        pendingUpdates.add(MapEntry(doc.reference, {
          'tableId': cleanPrimaryTableId,
          'tableName': primaryTableName,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastUpdatedAt': FieldValue.serverTimestamp(),
        }));
      }
    }

    // Commit chunked safely below Firestore's 500-write batch limit
    const maxBatchWrites = 400;
    for (var i = 0; i < pendingUpdates.length; i += maxBatchWrites) {
      final end = (i + maxBatchWrites) < pendingUpdates.length
          ? (i + maxBatchWrites)
          : pendingUpdates.length;
      final chunk = pendingUpdates.sublist(i, end);
      final batch = _db.batch();
      for (final entry in chunk) {
        batch.update(entry.key, entry.value);
      }
      await batch.commit().timeout(writeTimeout);
    }

    final reconcileFutures = <Future<void>>[
      reconcileTable(
        branchId: cleanBranchId,
        tableId: cleanPrimaryTableId,
        tableName: primaryTableName,
        actor: actor,
        reason: 'tables_merged_primary',
      ),
    ];

    for (final secId in cleanSecondaryIds) {
      reconcileFutures.add(
        reconcileTable(
          branchId: cleanBranchId,
          tableId: secId,
          actor: actor,
          reason: 'tables_merged_secondary_freed',
        ),
      );
    }

    await Future.wait(reconcileFutures);
    return allMergedOrderIds;
  }

  Future<Map<String, dynamic>> seatTable({
    required String branchId,
    required String tableId,
    required String tableName,
    required int guestCount,
    required String operationId,
    required PosMutationActor actor,
    bool allowReservedOverride = false,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanTableId = _cleanId(tableId);
    final holdId = _operationDocId(operationId);
    PosDirectWriteGuard.requireTableAction(
      branchId: cleanBranchId,
      tableId: cleanTableId,
      operationId: holdId,
      actor: actor,
      action: 'seat guests',
    );
    final expiresAt = Timestamp.fromDate(
        TimeUtils.nowQatar().add(const Duration(minutes: 15)));
    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(cleanBranchId);
    final opRef = _operations.doc(holdId);

    final result = await _db.runTransaction<Map<String, dynamic>>((tx) async {
      final opSnap = await tx.get(opRef);
      if (opSnap.exists) {
        final prior = _resultFromOperation<Map<String, dynamic>>(
          opSnap,
          (data) => data,
        );
        if (prior != null) return prior;
      }

      final branchSnap = await tx.get(branchRef);
      final tablesRoot =
          _tableRootKey(branchSnap.data(), tableId: cleanTableId);
      final rawTables = branchSnap.data()?[tablesRoot];
      final tables = rawTables is Map ? Map<String, dynamic>.from(rawTables) : {};
      final targetRaw = tables[cleanTableId];
      if (targetRaw == null) {
        throw StateError('Table was not found. Refresh the floor plan.');
      }
      final targetData = targetRaw is Map
          ? Map<String, dynamic>.from(targetRaw)
          : <String, dynamic>{};
      final status = (targetData['status'] ?? 'available').toString().toLowerCase();
      // Idempotent re-seat: if the same holdId already owns this table (e.g.
      // from a previous attempt that partially succeeded), allow it through so
      // the client just refreshes the hold expiry rather than throwing.
      final existingHoldId = targetData['seatingHoldId']?.toString().trim() ?? '';
      final bool isSameHold = holdId.isNotEmpty && existingHoldId == holdId;
      final bool canSeat = status == 'available' ||
          (allowReservedOverride && status == 'reserved') ||
          (status == 'occupied' && isSameHold);
      if (!canSeat) {
        throw StateError('Table is no longer available. It may have just been seated by someone else.');
      }

      // Impending reservation collision guard: if table is marked available but has
      // a scheduled reservationTime within the next 45 minutes, block accidental walk-in
      // seating unless allowReservedOverride is explicitly passed.
      final resTimeRaw = targetData['reservationTime'];
      DateTime? resDateTime;
      if (resTimeRaw is Timestamp) {
        resDateTime = resTimeRaw.toDate();
      } else if (resTimeRaw is DateTime) {
        resDateTime = resTimeRaw;
      }
      if (status == 'available' &&
          resDateTime != null &&
          !allowReservedOverride) {
        final now = TimeUtils.nowQatar();
        if (resDateTime.isAfter(now) &&
            resDateTime.difference(now).inMinutes <= 45) {
          final resCustomer =
              targetData['reservationCustomer']?.toString() ?? 'Guest';
          final mins = resDateTime.difference(now).inMinutes;
          throw StateError(
            'Table has an impending reservation in $mins minutes for $resCustomer. Override required to seat walk-in.',
          );
        }
      }

      final updates = <String, Object?>{
        '$tablesRoot.$cleanTableId.status': 'occupied',
        '$tablesRoot.$cleanTableId.occupiedSource': 'seating_hold',
        '$tablesRoot.$cleanTableId.seatingHoldId': holdId,
        '$tablesRoot.$cleanTableId.seatingHoldBy': actor.id,
        '$tablesRoot.$cleanTableId.seatingHoldByUid': actor.uid,
        '$tablesRoot.$cleanTableId.seatingHoldAt': FieldValue.serverTimestamp(),
        '$tablesRoot.$cleanTableId.seatingHoldExpiresAt': expiresAt,
        '$tablesRoot.$cleanTableId.guestCount': guestCount.clamp(1, 999).toInt(),
        '$tablesRoot.$cleanTableId.tableName': tableName,
        'lastPosTableOperationId': holdId,
      };

      if (status == 'reserved') {
        updates['$tablesRoot.$cleanTableId.reservationId'] = FieldValue.delete();
        updates['$tablesRoot.$cleanTableId.reservationCustomer'] = FieldValue.delete();
        updates['$tablesRoot.$cleanTableId.reservationTime'] = FieldValue.delete();
      }
      updates['$tablesRoot.$cleanTableId.occupiedReservationId'] = FieldValue.delete();

      tx.update(branchRef, updates);

      final txResult = {
        'seatingHoldId': holdId,
        'seatingHoldExpiresAt': expiresAt.millisecondsSinceEpoch,
        'tableName': tableName,
      };

      _writeOperation(
        tx,
        opRef,
        type: 'table_seat',
        status: 'synced',
        branchIds: <String>[cleanBranchId],
        orderIds: const <String>[],
        actor: actor,
        payload: {
          'tableId': cleanTableId,
          'tableName': tableName,
          'guestCount': guestCount,
          if (allowReservedOverride) 'allowReservedOverride': true,
        },
        result: txResult,
        isExistingOperation: opSnap.exists,
      );

      return txResult;
    }, timeout: writeTimeout);

    return result;
  }

  Future<void> markTableClean({
    required String branchId,
    required String tableId,
    required PosMutationActor actor,
    String? operationId,
  }) async {
    final cleanOperationId = _operationDocId(operationId ??
        'table_clean_${branchId}_${tableId}_${DateTime.now().microsecondsSinceEpoch}');
    PosDirectWriteGuard.requireTableAction(
      branchId: branchId,
      tableId: tableId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'mark this table clean',
    );
    
    // 1. Pre-fetch candidates outside the transaction
    final active = await _fetchActiveTableOrders(
      branchId: branchId,
      tableId: tableId,
    );
    final activeQrSessions = await _fetchActiveQrSessionsForTable(
      branchId: branchId,
      tableId: tableId,
    );
    final openQrRequests = await _fetchOpenQrServiceRequestsForTable(
      branchId: branchId,
      tableId: tableId,
    );

    if (active.isNotEmpty ||
        activeQrSessions.isNotEmpty ||
        openQrRequests.isNotEmpty) {
      final currentOrderId = active.isNotEmpty ? active.first.id : null;
      final sessionId =
          activeQrSessions.isNotEmpty ? activeQrSessions.first.id : null;
      final branchRef =
          _db.collection(AppConstants.collectionBranch).doc(branchId);
      final branchSnap = await branchRef.get().timeout(writeTimeout);
      final branchData = _docDataMap(branchSnap);
      final tablesRoot = _tableRootKey(branchData, tableId: tableId);
      final secondaryRoot = _secondaryTableRootKey(branchData, tablesRoot);

      final repairUpdate = <String, Object?>{
        '$tablesRoot.$tableId.status': 'occupied',
        '$tablesRoot.$tableId.occupiedSource':
            currentOrderId != null ? 'pos_order' : 'qr_session',
        if (currentOrderId != null)
          '$tablesRoot.$tableId.currentOrderId': currentOrderId
        else
          '$tablesRoot.$tableId.currentOrderId': FieldValue.delete(),
        '$tablesRoot.$tableId.activeOrderIds':
            active.map<String>((doc) => doc.id).toList(growable: false),
        if (sessionId != null) '$tablesRoot.$tableId.qrSessionActive': true,
        if (sessionId != null) '$tablesRoot.$tableId.qrSessionId': sessionId,
        '$tablesRoot.$tableId.lastTableReconciledAt':
            FieldValue.serverTimestamp(),
        '$tablesRoot.$tableId.lastTableReconcileReason':
            'mark_clean_blocked_active_tickets',
        '$tablesRoot.$tableId.lastTableReconciledBy': actor.id,
        '$tablesRoot.$tableId.dirtyAt': FieldValue.delete(),
        'lastPosTableOperationId': cleanOperationId,
      };
      if (secondaryRoot != null) {
        repairUpdate.addAll({
          '$secondaryRoot.$tableId.status': 'occupied',
          '$secondaryRoot.$tableId.occupiedSource':
              currentOrderId != null ? 'pos_order' : 'qr_session',
          if (currentOrderId != null)
            '$secondaryRoot.$tableId.currentOrderId': currentOrderId
          else
            '$secondaryRoot.$tableId.currentOrderId': FieldValue.delete(),
          '$secondaryRoot.$tableId.activeOrderIds':
              active.map<String>((doc) => doc.id).toList(growable: false),
          if (sessionId != null) '$secondaryRoot.$tableId.qrSessionActive': true,
          if (sessionId != null) '$secondaryRoot.$tableId.qrSessionId': sessionId,
          '$secondaryRoot.$tableId.dirtyAt': FieldValue.delete(),
        });
      }

      final repairBatch = _db.batch();
      repairBatch.update(branchRef, repairUpdate);
      repairBatch.set(
        _operations.doc(cleanOperationId),
        _operationPayload(
          operationId: cleanOperationId,
          type: 'table_mark_clean_blocked',
          status: 'blocked',
          branchIds: <String>[branchId],
          orderIds: active.map<String>((doc) => doc.id).toList(growable: false),
          actor: actor,
          payload: {'tableId': tableId},
          result: {
            'cleaned': false,
            'reason': 'active_tickets_remain',
            'activeOrders': active.length,
            'activeQrSessions': activeQrSessions.length,
            'openQrServiceRequests': openQrRequests.length,
          },
        ),
        SetOptions(merge: true),
      );
      await repairBatch.commit().timeout(writeTimeout);
      throw StateError(
        'This table still has active tickets or QR requests. Serve, collect payment, resolve requests, or use Force Clear with manager approval before marking it clean.',
      );
    }

    // Pre-fetch non-blocking QR cleanup candidates outside transaction
    final cleanupSessions = await _db.collection('qr_sessions')
        .where('branchIds', arrayContains: branchId)
        .where('tableId', isEqualTo: tableId)
        .limit(25)
        .get();
        
    final cleanupRequests = await _db.collection('qr_service_requests')
        .where('branchIds', arrayContains: branchId)
        .where('tableId', isEqualTo: tableId)
        .limit(25)
        .get();

    final branchRef = _db.collection(AppConstants.collectionBranch).doc(branchId);
    final opRef = _operations.doc(cleanOperationId);

    // 2. Run the transaction
    await _runSafeTransaction<void>((tx) async {
      final opSnap = await tx.get(opRef);
      if (opSnap.exists) {
        final prior = _resultFromOperation<Map<String, dynamic>>(
          opSnap,
          (data) => data,
        );
        if (prior != null) return; // Already processed
      }

      // Read branch doc to lock it
      final branchSnap = await tx.get(branchRef);
      final branchData = _docDataMap(branchSnap);
      final tablesRoot = _tableRootKey(branchData, tableId: tableId);
      final secondaryRoot = _secondaryTableRootKey(branchData, tablesRoot);
      final rawTables = branchData[tablesRoot];
      final tables = rawTables is Map ? Map<String, dynamic>.from(rawTables) : {};
      final targetRaw = tables[tableId];
      if (targetRaw == null) {
        throw StateError('Table was not found. Refresh the floor plan.');
      }

      // Read cleanup documents sequentially to lock them (Firestore Web SDK requirement)
      final sessionRefs = cleanupSessions.docs.map((d) => d.reference).toList();
      final requestRefs = cleanupRequests.docs.map((d) => d.reference).toList();

      final sessionSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in sessionRefs) {
        sessionSnaps.add(await tx.get(r));
      }
      final requestSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in requestRefs) {
        requestSnaps.add(await tx.get(r));
      }

      // Sweep table metadata clean
      tx.update(branchRef, {
        '$tablesRoot.$tableId.status': 'available',
        '$tablesRoot.$tableId.occupiedSource': FieldValue.delete(),
        '$tablesRoot.$tableId.occupiedReservationId': FieldValue.delete(),
        '$tablesRoot.$tableId.occupiedAt': FieldValue.delete(),
        '$tablesRoot.$tableId.occupiedBy': FieldValue.delete(),
        '$tablesRoot.$tableId.guestCount': FieldValue.delete(),
        '$tablesRoot.$tableId.reservationId': FieldValue.delete(),
        '$tablesRoot.$tableId.reservationCustomer': FieldValue.delete(),
        '$tablesRoot.$tableId.reservationTime': FieldValue.delete(),
        '$tablesRoot.$tableId.currentOrderId': FieldValue.delete(),
        '$tablesRoot.$tableId.activeOrderIds': <String>[],
        '$tablesRoot.$tableId.dirtyAt': FieldValue.delete(),
        '$tablesRoot.$tableId.cleanedAt': FieldValue.serverTimestamp(),
        '$tablesRoot.$tableId.cleanedBy': actor.id,
        'lastPosTableOperationId': cleanOperationId,
        // Seating hold robust reset
        '$tablesRoot.$tableId.seatingHoldId': FieldValue.delete(),
        '$tablesRoot.$tableId.seatingHoldBy': FieldValue.delete(),
        '$tablesRoot.$tableId.seatingHoldByUid': FieldValue.delete(),
        '$tablesRoot.$tableId.seatingHoldAt': FieldValue.delete(),
        '$tablesRoot.$tableId.seatingHoldExpiresAt': FieldValue.delete(),
        // QR session robust reset
        '$tablesRoot.$tableId.qrSessionActive': FieldValue.delete(),
        '$tablesRoot.$tableId.qrSessionId': FieldValue.delete(),
        '$tablesRoot.$tableId.qrSessionExpiresAt': FieldValue.delete(),
        if (secondaryRoot != null) ...{
          '$secondaryRoot.$tableId.status': 'available',
          '$secondaryRoot.$tableId.dirtyAt': FieldValue.delete(),
          '$secondaryRoot.$tableId.cleanedAt': FieldValue.serverTimestamp(),
          '$secondaryRoot.$tableId.currentOrderId': FieldValue.delete(),
          '$secondaryRoot.$tableId.activeOrderIds': <String>[],
          '$secondaryRoot.$tableId.occupiedAt': FieldValue.delete(),
          '$secondaryRoot.$tableId.occupiedSource': FieldValue.delete(),
          '$secondaryRoot.$tableId.qrSessionActive': FieldValue.delete(),
          '$secondaryRoot.$tableId.qrSessionId': FieldValue.delete(),
          '$secondaryRoot.$tableId.qrSessionExpiresAt': FieldValue.delete(),
        },
      });

      // Cleanup non-blocking open & inactive sessions (even without qrSessionActive: false)
      for (final snap in sessionSnaps) {
        if (!snap.exists) continue;
        final data = _docDataMap(snap);
        if (data.isEmpty) continue;
        final status = (data['status'] ?? '').toString().trim().toLowerCase();
        if (status == 'closed' || status == 'expired') continue;
        tx.update(snap.reference, {
          'status': 'closed',
          'closedAt': FieldValue.serverTimestamp(),
          'closeReason': 'table_cleaned_no_active_qr_orders',
          'closedReason': 'table_cleaned_no_active_qr_orders',
          'lastActivityAt': FieldValue.serverTimestamp(),
          'lastOrderUpdateAt': FieldValue.serverTimestamp(),
          'qrSessionRevision': FieldValue.increment(1),
        });
      }

      // Resolve any remaining non-blocking open service requests
      for (final snap in requestSnaps) {
        if (!snap.exists) continue;
        final data = _docDataMap(snap);
        if (data.isEmpty) continue;
        final status = (data['status'] ?? '').toString().trim().toLowerCase();
        if (!const {'pending', 'acknowledged', 'open', 'in_progress'}
            .contains(status)) {
          continue;
        }
        tx.update(snap.reference, {
          'status': 'resolved',
          'resolvedAt': FieldValue.serverTimestamp(),
          'resolvedBy': actor.id,
          'resolvedByName': actor.name,
          'resolution': 'table_cleaned_no_active_qr_orders',
          'lastUpdatedAt': FieldValue.serverTimestamp(),
        });
      }

      _writeOperation(
        tx,
        opRef,
        type: 'table_clean',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: const <String>[],
        actor: actor,
        payload: {'tableId': tableId},
        result: {
          'cleaned': true,
          'sessionsCleaned': sessionSnaps.length,
          'requestsCleaned': requestSnaps.length,
        },
        isExistingOperation: opSnap.exists,
      );
    }, timeout: writeTimeout);

    // Ensure any lingering seated reservation associated with this table is completed
    unawaited(
      ReservationService().completeSeatedReservationForTable(
        branchId: branchId,
        tableId: tableId,
        actor: actor.id,
        reason: 'Table marked clean and available',
      ),
    );

    // Re-sync active reservation holds now that table is clean and available
    unawaited(
      ReservationService().syncReservationHoldsForBranch(branchId),
    );
  }

  Future<Map<String, dynamic>> transferTable({
    required String branchId,
    required String sourceTableId,
    required String sourceTableName,
    required String targetTableId,
    required String targetTableName,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanSourceTableId = _cleanId(sourceTableId);
    final cleanTargetTableId = _cleanId(targetTableId);
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireTableTransfer(
      branchId: cleanBranchId,
      sourceTableId: cleanSourceTableId,
      targetTableId: cleanTargetTableId,
      operationId: cleanOperationId,
      actor: actor,
    );
    
    // 1. Pre-fetch candidates outside the transaction to discover IDs
    final sourceSessionsCand = await _fetchOpenQrSessionsForTable(
      branchId: cleanBranchId,
      tableId: cleanSourceTableId,
    );
    final sourceRequestsCand = await _fetchOpenQrServiceRequestsForTableRaw(
      branchId: cleanBranchId,
      tableId: cleanSourceTableId,
    );
    final sourceOrdersCand = await _fetchActiveTableOrders(
      branchId: cleanBranchId,
      tableId: cleanSourceTableId,
      tableName: sourceTableName,
    );

    if (sourceOrdersCand.isEmpty &&
        sourceSessionsCand.isEmpty &&
        sourceRequestsCand.isEmpty) {
      throw StateError(
          'No active orders or QR session found on the source table.');
    }

    // Pre-fetch destination conflict candidates even if target status == 'available'
    final targetOrdersCand = await _fetchActiveTableOrders(
      branchId: cleanBranchId,
      tableId: cleanTargetTableId,
      tableName: targetTableName,
    );
    final targetSessionsCand = await _fetchOpenQrSessionsForTable(
      branchId: cleanBranchId,
      tableId: cleanTargetTableId,
    );
    final targetRequestsCand = await _fetchOpenQrServiceRequestsForTableRaw(
      branchId: cleanBranchId,
      tableId: cleanTargetTableId,
    );

    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(cleanBranchId);
    final opRef = _operations.doc(cleanOperationId);

    // 2. Run the transaction
    final result = await _runSafeTransaction<Map<String, dynamic>>((tx) async {
      // Re-read branch state to lock it
      final branchSnap = await tx.get(branchRef);
      final opSnap = await tx.get(opRef);

      if (opSnap.exists) {
        final prior = _resultFromOperation<Map<String, dynamic>>(
          opSnap,
          (data) => data,
        );
        if (prior != null) return prior;
      }

      final branchData = _docDataMap(branchSnap);
      final tablesRoot =
          _tableRootKey(branchData, tableId: cleanTargetTableId);
      final rawTables = branchData[tablesRoot];
      final tables = rawTables is Map ? Map<String, dynamic>.from(rawTables) : {};
      final sourceRaw = tables[cleanSourceTableId];
      final sourceData = sourceRaw is Map
          ? _safePayload(sourceRaw)
          : <String, dynamic>{};
      final targetRaw = tables[cleanTargetTableId];
      if (targetRaw == null) {
        throw StateError('Target table was not found. Refresh the floor plan.');
      }
      final targetData = targetRaw is Map
          ? _safePayload(targetRaw)
          : <String, dynamic>{};
      final targetStatus =
          (targetData['status'] ?? 'available').toString().toLowerCase();
      if (targetStatus != 'available') {
        throw StateError(
            'Target table is not available. Refresh the floor plan.');
      }
      if (targetData['qrSessionActive'] == true &&
          (targetData['qrSessionId']?.toString().trim().isNotEmpty ?? false)) {
        throw StateError(
            'Target table has an active QR session. Refresh the floor plan.');
      }

      // Verify destination has no active orders, QR sessions, or open requests inside tx
      for (final doc in targetOrdersCand) {
        final s = await tx.get(doc.reference);
        if (!s.exists) continue;
        final d = _docDataMap(s);
        if (PosOrderLifecycle.isActiveDineInTableOccupant(
          d,
          tableId: cleanTargetTableId,
          tableName: targetTableName,
        )) {
          throw StateError(
            'Target table already has an active order. Refresh the floor plan.',
          );
        }
      }
      for (final doc in targetSessionsCand) {
        final s = await tx.get(doc.reference);
        if (!s.exists) continue;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        if (const {'open', 'ordering', 'waiting_payment'}.contains(status)) {
          throw StateError(
            'Target table already has an active QR session. Refresh the floor plan.',
          );
        }
      }
      for (final doc in targetRequestsCand) {
        final s = await tx.get(doc.reference);
        if (!s.exists) continue;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        if (const {'pending', 'acknowledged', 'open', 'in_progress'}
            .contains(status)) {
          throw StateError(
            'Target table already has an open QR service request. Refresh the floor plan.',
          );
        }
      }

      // Re-read all discovered documents sequentially to lock them in the transaction (Firestore Web SDK requirement)
      final orderRefs = sourceOrdersCand.map((d) => d.reference).toList();
      final sessionRefs = sourceSessionsCand.map((d) => d.reference).toList();
      final requestRefs = sourceRequestsCand.map((d) => d.reference).toList();

      final orderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in orderRefs) {
        orderSnaps.add(await tx.get(r));
      }
      final sessionSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in sessionRefs) {
        sessionSnaps.add(await tx.get(r));
      }
      final requestSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final r in requestRefs) {
        requestSnaps.add(await tx.get(r));
      }

      // Verify they are still active and belong to source table (by tableId OR tableName)
      final validOrderSnaps = orderSnaps.where((s) {
        if (!s.exists) return false;
        final d = _docDataMap(s);
        return PosOrderLifecycle.isActiveDineInTableOccupant(
          d,
          tableId: cleanSourceTableId,
          tableName: sourceTableName,
        );
      }).toList();
      final validSessionSnaps = sessionSnaps.where((s) {
        if (!s.exists) return false;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        return d['tableId'] == cleanSourceTableId &&
            const {'open', 'ordering', 'waiting_payment'}.contains(status);
      }).toList();
      final validRequestSnaps = requestSnaps.where((s) {
        if (!s.exists) return false;
        final d = _docDataMap(s);
        final status = (d['status'] ?? '').toString().trim().toLowerCase();
        return d['tableId'] == cleanSourceTableId &&
            const {'pending', 'acknowledged', 'open', 'in_progress'}
                .contains(status);
      }).toList();

      if (validOrderSnaps.isEmpty &&
          validSessionSnaps.isEmpty &&
          validRequestSnaps.isEmpty) {
        throw StateError(
            'No active orders or QR session found on the source table.');
      }

      for (final snap in validOrderSnaps) {
        final orderDocData = _docDataMap(snap);
        final prevTableName = (orderDocData['tableName'] ??
                orderDocData['tableNumber'] ??
                sourceTableName)
            .toString()
            .trim();
        tx.update(snap.reference, {
          'tableId': cleanTargetTableId,
          'tableName': targetTableName,
          'tableNumber': targetTableName,
          'previousTableId': cleanSourceTableId,
          if (prevTableName.isNotEmpty) 'previousTableName': prevTableName,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastTableTransferOperationId': cleanOperationId,
          'tableShiftHistory': FieldValue.arrayUnion([
            {
              'fromTableId': cleanSourceTableId,
              if (prevTableName.isNotEmpty) 'fromTableName': prevTableName,
              'toTableId': cleanTargetTableId,
              'toTableName': targetTableName,
              'shiftedAt': Timestamp.now(),
              'shiftedBy': actor.id,
            }
          ]),
        });
      }
      for (final snap in validSessionSnaps) {
        tx.update(snap.reference, {
          'tableId': cleanTargetTableId,
          'tableName': targetTableName,
          'tableNumber': targetTableName,
          'lastTableTransferAt': FieldValue.serverTimestamp(),
          'lastTableTransferOperationId': cleanOperationId,
          'lastActivityAt': FieldValue.serverTimestamp(),
          'lastOrderUpdateAt': FieldValue.serverTimestamp(),
          'qrSessionRevision': FieldValue.increment(1),
        });
      }
      for (final snap in validRequestSnaps) {
        tx.update(snap.reference, {
          'tableId': cleanTargetTableId,
          'tableName': targetTableName,
          'lastUpdatedAt': FieldValue.serverTimestamp(),
          'lastTableTransferAt': FieldValue.serverTimestamp(),
          'lastTableTransferOperationId': cleanOperationId,
        });
      }

      final sessionId = validSessionSnaps.isNotEmpty
          ? validSessionSnaps.first.id
          : (sourceData['qrSessionActive'] == true
              ? sourceData['qrSessionId']?.toString().trim()
              : null);
      final hasQrSession = sessionId != null && sessionId.isNotEmpty;
      final activeOrderIds =
          validOrderSnaps.map<String>((doc) => doc.id).toList();
      final currentOrderId =
          activeOrderIds.isNotEmpty ? activeOrderIds.first : null;
      final sourceOccupiedSource =
          sourceData['occupiedSource']?.toString().trim() ?? '';
      final targetSource = sourceOccupiedSource.isNotEmpty
          ? sourceOccupiedSource
          : (hasQrSession ? 'qr_session' : 'pos_order');

      final secondaryRoot = _secondaryTableRootKey(branchData, tablesRoot);

      tx.update(branchRef, {
        '$tablesRoot.$cleanSourceTableId.status': 'dirty',
        '$tablesRoot.$cleanSourceTableId.currentOrderId': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.activeOrderIds': <String>[],
        '$tablesRoot.$cleanSourceTableId.occupiedSource': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.occupiedAt': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.occupiedBy': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.guestCount': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.reservationId': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.occupiedReservationId':
            FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.seatingHoldId': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.seatingHoldExpiresAt':
            FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.dirtyAt': FieldValue.serverTimestamp(),
        '$tablesRoot.$cleanSourceTableId.lastTableReconcileReason':
            'table_transfer_source',
        '$tablesRoot.$cleanSourceTableId.qrSessionActive': FieldValue.delete(),
        '$tablesRoot.$cleanSourceTableId.qrSessionId': FieldValue.delete(),
        '$tablesRoot.$cleanTargetTableId.status': 'occupied',
        '$tablesRoot.$cleanTargetTableId.occupiedSource': targetSource,
        '$tablesRoot.$cleanTargetTableId.dirtyAt': FieldValue.delete(),
        if (currentOrderId != null)
          '$tablesRoot.$cleanTargetTableId.currentOrderId': currentOrderId,
        if (currentOrderId == null)
          '$tablesRoot.$cleanTargetTableId.currentOrderId': FieldValue.delete(),
        '$tablesRoot.$cleanTargetTableId.activeOrderIds': activeOrderIds,
        if (hasQrSession)
          '$tablesRoot.$cleanTargetTableId.qrSessionActive': true,
        if (hasQrSession)
          '$tablesRoot.$cleanTargetTableId.qrSessionId': sessionId,
        if (sourceData['occupiedAt'] != null)
          '$tablesRoot.$cleanTargetTableId.occupiedAt':
              sourceData['occupiedAt'],
        if (sourceData['occupiedBy'] != null)
          '$tablesRoot.$cleanTargetTableId.occupiedBy':
              sourceData['occupiedBy'],
        if (sourceData['guestCount'] != null)
          '$tablesRoot.$cleanTargetTableId.guestCount':
              sourceData['guestCount'],
        if (sourceData['reservationId'] != null)
          '$tablesRoot.$cleanTargetTableId.reservationId':
              sourceData['reservationId'],
        if (sourceData['occupiedReservationId'] != null)
          '$tablesRoot.$cleanTargetTableId.occupiedReservationId':
              sourceData['occupiedReservationId'],
        if (sourceData['seatingHoldId'] != null)
          '$tablesRoot.$cleanTargetTableId.seatingHoldId':
              sourceData['seatingHoldId'],
        '$tablesRoot.$cleanTargetTableId.tableName': targetTableName,
        '$tablesRoot.$cleanTargetTableId.lastTableReconciledAt':
            FieldValue.serverTimestamp(),
        '$tablesRoot.$cleanTargetTableId.lastTableReconcileReason':
            'table_transfer_target',
        '$tablesRoot.$cleanTargetTableId.lastTableReconciledBy': actor.id,
        if (secondaryRoot != null) ...{
          '$secondaryRoot.$cleanSourceTableId.status': 'dirty',
          '$secondaryRoot.$cleanSourceTableId.currentOrderId':
              FieldValue.delete(),
          '$secondaryRoot.$cleanSourceTableId.activeOrderIds': <String>[],
          '$secondaryRoot.$cleanSourceTableId.occupiedSource':
              FieldValue.delete(),
          '$secondaryRoot.$cleanSourceTableId.qrSessionActive':
              FieldValue.delete(),
          '$secondaryRoot.$cleanSourceTableId.qrSessionId': FieldValue.delete(),
          '$secondaryRoot.$cleanSourceTableId.dirtyAt':
              FieldValue.serverTimestamp(),
          '$secondaryRoot.$cleanTargetTableId.status': 'occupied',
          '$secondaryRoot.$cleanTargetTableId.occupiedSource': targetSource,
          '$secondaryRoot.$cleanTargetTableId.dirtyAt': FieldValue.delete(),
          if (currentOrderId != null)
            '$secondaryRoot.$cleanTargetTableId.currentOrderId': currentOrderId,
          if (currentOrderId == null)
            '$secondaryRoot.$cleanTargetTableId.currentOrderId':
                FieldValue.delete(),
          '$secondaryRoot.$cleanTargetTableId.activeOrderIds': activeOrderIds,
          if (hasQrSession)
            '$secondaryRoot.$cleanTargetTableId.qrSessionActive': true,
          if (hasQrSession)
            '$secondaryRoot.$cleanTargetTableId.qrSessionId': sessionId,
          if (sourceData['occupiedAt'] != null)
            '$secondaryRoot.$cleanTargetTableId.occupiedAt':
                sourceData['occupiedAt'],
          if (sourceData['occupiedBy'] != null)
            '$secondaryRoot.$cleanTargetTableId.occupiedBy':
                sourceData['occupiedBy'],
          if (sourceData['guestCount'] != null)
            '$secondaryRoot.$cleanTargetTableId.guestCount':
                sourceData['guestCount'],
          if (sourceData['reservationId'] != null)
            '$secondaryRoot.$cleanTargetTableId.reservationId':
                sourceData['reservationId'],
          if (sourceData['occupiedReservationId'] != null)
            '$secondaryRoot.$cleanTargetTableId.occupiedReservationId':
                sourceData['occupiedReservationId'],
          if (sourceData['seatingHoldId'] != null)
            '$secondaryRoot.$cleanTargetTableId.seatingHoldId':
                sourceData['seatingHoldId'],
        },
        'lastPosTableOperationId': cleanOperationId,
      });

      final txResult = {
        'transferredOrders': validOrderSnaps.length,
        'transferredSessions': validSessionSnaps.length,
        'transferredServiceRequests': validRequestSnaps.length,
        'message': 'Transferred to $targetTableName',
      };

      _writeOperation(
        tx,
        opRef,
        type: 'table_transfer',
        status: 'synced',
        branchIds: <String>[cleanBranchId],
        orderIds: validOrderSnaps.map<String>((doc) => doc.id).toList(),
        actor: actor,
        payload: {
          'sourceTableId': cleanSourceTableId,
          'targetTableId': cleanTargetTableId,
        },
        result: txResult,
        isExistingOperation: opSnap.exists,
      );

      return txResult;
    }, timeout: writeTimeout);

    return result;
  }

  Future<Map<String, int>> forceClearTable({
    required String branchId,
    required String tableId,
    String? tableName,
    required String reason,
    required String managerPin,
    required String operationId,
    required PosMutationActor actor,
    String prepaidInFlightResolution = 'prompt',
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanTableId = _cleanId(tableId);
    final cleanTableName = tableName?.trim();
    final cleanPin = managerPin.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(cleanPin)) {
      throw const PosTableActionException(
        reason: 'force_clear_pin_invalid_format',
        message: 'Enter a valid 4-8 digit Manager PIN.',
      );
    }
    final cleanOperationId = _operationDocId(operationId);

    PosDirectWriteGuard.requireTableAction(
      branchId: cleanBranchId,
      tableId: cleanTableId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'force clear this table',
    );

    if (!await _hasInternet()) {
      throw const PosTableActionException(
        reason: 'offline_pin_verification_unavailable',
        message:
            'Force Clear requires an internet connection. Reconnect and try again.',
      );
    }

    try {
      final response = await _cloudFunctions
          .httpsCallable('posForceClearTable')
          .call(<String, dynamic>{
        'branchId': cleanBranchId,
        'tableId': cleanTableId,
        if (cleanTableName != null && cleanTableName.isNotEmpty)
          'tableName': cleanTableName,
        'reason': reason,
        'pin': cleanPin,
        'operationId': cleanOperationId,
        'prepaidInFlightResolution': prepaidInFlightResolution,
      }).timeout(writeTimeout);

      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data as Map)
          : const <String, dynamic>{};

      return <String, int>{
        'ordersClosed': (data['ordersClosed'] as num?)?.toInt() ?? 0,
        'paidOrdersCompleted':
            (data['paidOrdersCompleted'] as num?)?.toInt() ?? 0,
        'paidOrdersReleasedToKitchen':
            (data['paidOrdersReleasedToKitchen'] as num?)?.toInt() ?? 0,
        'unpaidOrdersCancelled':
            (data['unpaidOrdersCancelled'] as num?)?.toInt() ?? 0,
        'qrSessionsClosed': (data['qrSessionsClosed'] as num?)?.toInt() ?? 0,
        'serviceRequestsResolved':
            (data['serviceRequestsResolved'] as num?)?.toInt() ?? 0,
      };
    } on PosTableActionException {
      rethrow;
    } on FirebaseFunctionsException catch (fe) {
      final details = fe.details is Map
          ? Map<String, dynamic>.from(fe.details as Map)
          : null;
      final reasonCode =
          details?['reason']?.toString().trim().isNotEmpty == true
              ? details!['reason'].toString().trim()
              : (fe.code == 'permission-denied'
                  ? 'force_clear_pin_permission_denied'
                  : 'force_clear_failed');
      throw PosTableActionException(
        reason: reasonCode,
        code: fe.code,
        operationId: cleanOperationId,
        details: details,
        message: fe.message ?? 'Force Clear failed (${fe.code}).',
      );
    }
  }

  Future<void> setForceClearPin({
    required String branchId,
    required String pin,
    required PosMutationActor actor,
  }) async {
    PosDirectWriteGuard.requireBranch(
      branchId: branchId,
      action: 'set the Force Clear PIN',
    );
    PosDirectWriteGuard.requireActor(
      actor: actor,
      action: 'set the Force Clear PIN',
    );
    if (!actor.isManager && !actor.isSuperAdmin) {
      throw const PosTableActionException(
        reason: 'force_clear_manager_required',
        message: 'Only managers and admins can set the Force Clear PIN.',
      );
    }
    final cleanPin = pin.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(cleanPin)) {
      throw const PosTableActionException(
        reason: 'force_clear_pin_invalid_format',
        message: 'Force Clear PIN must be 4-8 digits.',
      );
    }
    if (!await _hasInternet()) {
      throw const PosTableActionException(
        reason: 'offline_pin_verification_unavailable',
        message:
            'Setting the Force Clear PIN requires an active internet connection.',
      );
    }
    try {
      await _cloudFunctions
          .httpsCallable('posSetForceClearPin')
          .call(<String, dynamic>{
        'branchId': _cleanId(branchId),
        'pin': cleanPin,
      });
    } on FirebaseFunctionsException catch (fe) {
      final details = fe.details;
      final reason = details is Map && details['reason'] != null
          ? details['reason'].toString()
          : 'force_clear_pin_save_failed';
      throw PosTableActionException(
        reason: reason,
        code: fe.code,
        message: fe.message ?? 'Could not save Force Clear PIN.',
      );
    }
  }

  Future<ManagerPinApproval> verifyManagerPin({
    required String branchId,
    String tableId = 'pos_override',
    required String managerPin,
    required PosMutationActor actor,
  }) async {
    final cleanTableId = _cleanId(tableId);
    final data = await _verifyForceClearPin(
      branchId: branchId,
      tableId: cleanTableId.isEmpty ? 'pos_override' : cleanTableId,
      managerPin: managerPin,
      actor: actor,
    );
    return ManagerPinApproval.fromMap(data);
  }

  Future<Map<String, dynamic>> _verifyForceClearPin({
    required String branchId,
    required String tableId,
    required String managerPin,
    required PosMutationActor actor,
    String? operationId,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanTableId = _cleanId(tableId);
    final cleanPin = managerPin.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(cleanPin)) {
      throw const PosTableActionException(
        reason: 'force_clear_pin_invalid_format',
        message: 'Enter a valid 4-8 digit Manager PIN.',
      );
    }
    if (!await _hasInternet()) {
      throw const PosTableActionException(
        reason: 'offline_pin_verification_unavailable',
        message:
            'Force Clear PIN verification requires an internet connection. Reconnect and try again.',
      );
    }

    try {
      final response = await _cloudFunctions
          .httpsCallable('verifyForceClearPin')
          .call(<String, dynamic>{
        'branchId': cleanBranchId,
        'tableId': cleanTableId.isEmpty ? 'pos_override' : cleanTableId,
        'pin': cleanPin,
          if (operationId != null && operationId.trim().isNotEmpty)
            'operationId': _operationDocId(operationId),
      }).timeout(writeTimeout);

      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data as Map)
          : const <String, dynamic>{};
      final expectedOperationId = operationId == null || operationId.trim().isEmpty
          ? null
          : _operationDocId(operationId);
      if (expectedOperationId != null &&
          data['operationId']?.toString() != expectedOperationId) {
        throw const PosTableActionException(
          reason: 'force_clear_authorization_missing',
          message:
              'Force Clear authorization could not be verified. Refresh POS and try again.',
        );
      }
      if (data['success'] != true) {
        final reason =
            data['reason']?.toString() ?? 'force_clear_pin_incorrect';
        final msg = data['message']?.toString() ??
            'Invalid Manager PIN.';
        throw PosTableActionException(
          reason: reason,
          message: msg,
        );
      }
      return data;
    } on PosTableActionException {
      rethrow;
    } on FirebaseFunctionsException catch (fe) {
      final details = fe.details;
      final reason = details is Map && details['reason'] != null
          ? details['reason'].toString()
          : (fe.code == 'permission-denied'
              ? 'force_clear_pin_permission_denied'
              : 'force_clear_pin_service_error');
      throw PosTableActionException(
        reason: reason,
        code: fe.code,
        message: fe.message ??
            'Force Clear PIN verification failed (${fe.code}).',
      );
    }
  }

  Future<Map<String, dynamic>> openRegister({
    required String branchId,
    required String openedBy,
    required double openingBalance,
    String? notes,
    String? openingPackNo,
    Map<String, dynamic>? openingDenominations,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireRegisterAction(
      branchId: branchId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'open the cash register',
    );
    if (openedBy.trim().isEmpty) {
      throw StateError('Cashier identity is required to open a register.');
    }
    if (openingBalance < 0) {
      throw StateError('Opening balance cannot be negative.');
    }
    final today = _todayString();
    final sessionId =
        '${_operationDocId(branchId)}_${today}_${DateTime.now().microsecondsSinceEpoch}';
    final sessionRef = _db.collection('pos_registers').doc(sessionId);
    final lockRef = _db.collection('pos_register_locks').doc(branchId.trim());
    final opRef = _operations.doc(_operationDocId(operationId));

    final online = await _hasInternet();
    if (!online) {
      final payload = _registerOpenPayload(
        id: sessionId,
        branchId: branchId,
        openedBy: openedBy,
        openingBalance: openingBalance,
        notes: notes,
        openingPackNo: openingPackNo,
        openingDenominations: openingDenominations,
        operationId: operationId,
        offline: true,
      );
      final batch = _db.batch();
      batch.set(sessionRef, payload, SetOptions(merge: true));
      batch.set(
        opRef,
        _operationPayload(
          operationId: cleanOperationId,
          type: 'register_open',
          status: 'pending',
          branchIds: <String>[branchId],
          orderIds: const <String>[],
          actor: actor,
          payload: payload,
          result: {
            'session': {'id': sessionId, ...payload}
          },
          offlineQueued: true,
        ),
        SetOptions(merge: true),
      );
      await batch.commit();
      return {'id': sessionId, ...payload};
    }

    if (online) {
      final openCheckSnap = await _db
          .collection('pos_registers')
          .where('branchId', isEqualTo: branchId)
          .where('closedAt', isNull: true)
          .limit(5)
          .get(const GetOptions(source: Source.server))
          .timeout(writeTimeout);
      for (final doc in openCheckSnap.docs) {
        final d = _docDataMap(doc);
        final docDate = d['businessDate']?.toString().trim() ??
            d['date']?.toString().trim() ??
            '';
        if (docDate == today) {
          throw StateError('A register is already open for this branch today.');
        }
        throw StateError(
          'A previous register session is still open. Force-close it before opening today\'s register.',
        );
      }
    }

    return _runSafeTransaction<Map<String, dynamic>>((tx) async {
      // Strict read-before-write order with deterministic branch lock
      // preventing two terminals from opening simultaneous registers (TOCTOU fix).
      final opSnap = await tx.get(opRef);
      if (opSnap.exists) {
        final prior = _resultFromOperation<Map<String, dynamic>>(
          opSnap,
          (data) => data,
        );
        if (prior != null && prior['session'] is Map) {
          return _safePayload(prior['session'] as Map);
        }
      }
      final lockSnap = await tx.get(lockRef);
      final lockedSessionId =
          lockSnap.exists ? (_docDataMap(lockSnap)['activeSessionId']?.toString().trim() ?? '') : '';
      if (lockedSessionId.isNotEmpty) {
        final activeSnap =
            await tx.get(_db.collection('pos_registers').doc(lockedSessionId));
        if (activeSnap.exists && _docDataMap(activeSnap)['closedAt'] == null) {
          final activeDate = _docDataMap(activeSnap)['businessDate']?.toString().trim() ??
              _docDataMap(activeSnap)['date']?.toString().trim() ??
              '';
          if (activeDate == today) {
            throw StateError('A register is already open for this branch today.');
          }
          throw StateError(
            'A previous register session is still open. Force-close it before opening today\'s register.',
          );
        }
      }
      final snap = await tx.get(sessionRef);
      if (snap.exists && _docDataMap(snap)['closedAt'] == null) {
        throw StateError('A register is already open for this branch today.');
      }
      final payload = _registerOpenPayload(
        id: sessionId,
        branchId: branchId,
        openedBy: openedBy,
        openingBalance: openingBalance,
        notes: notes,
        openingPackNo: openingPackNo,
        openingDenominations: openingDenominations,
        operationId: operationId,
        offline: false,
      );
      tx.set(sessionRef, payload, SetOptions(merge: true));
      tx.set(lockRef, {
        'branchId': branchId.trim(),
        'activeSessionId': sessionId,
        'businessDate': today,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      _writeOperation(
        tx,
        opRef,
        type: 'register_open',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: const <String>[],
        actor: actor,
        payload: payload,
        result: {
          'session': {'id': sessionId, ...payload}
        },
        isExistingOperation: opSnap.exists,
      );
      return {'id': sessionId, ...payload};
    }, timeout: writeTimeout);
  }

  Future<String?> closeRegister({
    required String sessionId,
    required double closingBalance,
    required double expectedBalance,
    required String closedBy,
    String? notes,
    String? closingPackNo,
    Map<String, dynamic>? closingDenominations,
    String? zReportNumber,
    String? modApprovedBy,
    String? modApprovedUid,
    required Map<String, dynamic> metrics,
    double? initialBlindCount,
    int recountCount = 0,
    List<Map<String, dynamic>> recountHistory = const [],
    bool isForceClosed = false,
    String? overriddenBy,
    int activeOrdersAtClose = 0,
    int sessionDurationMinutes = 0,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireOperationId(
      operationId: cleanOperationId,
      action: 'close the cash register',
    );
    PosDirectWriteGuard.requireActor(
      actor: actor,
      action: 'close the cash register',
    );
    final ref = _db.collection('pos_registers').doc(sessionId);
    final opRef = _operations.doc(cleanOperationId);
    final todayCompact = _todayString().replaceAll('-', '');
    return _runSafeTransaction<String?>((tx) async {
      final opSnap = await tx.get(opRef);
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Register session not found.');
      final data = _docDataMap(snap);
      if (data['closedAt'] != null) {
        throw StateError('This register was already closed. Refresh POS.');
      }
      var branchIds = _stringList(data['branchIds']);
      if (branchIds.isEmpty) {
        final legacyBranch = data['branchId']?.toString().trim() ?? '';
        if (legacyBranch.isNotEmpty) {
          branchIds = <String>[legacyBranch];
        } else if (actor.branchIds.isNotEmpty) {
          branchIds = actor.branchIds;
        }
      }
      final primaryBranchId = branchIds.isNotEmpty ? branchIds.first.trim() : '';
      final lockRef = primaryBranchId.isNotEmpty
          ? _db.collection('pos_register_locks').doc(primaryBranchId)
          : null;
      final lockSnap = lockRef != null ? await tx.get(lockRef) : null;

      // Atomic sequential Z-Report counter inside the close transaction
      // so concurrent closes can never produce duplicate Z-Report numbers.
      String resolvedZNo = zReportNumber?.trim() ?? '';
      DocumentReference<Map<String, dynamic>>? zCounterRef;
      int nextZSeq = 1;
      if (resolvedZNo.isEmpty && primaryBranchId.isNotEmpty) {
        final bizCompact = (data['businessDate'] ?? data['date'] ?? _todayString())
            .toString()
            .replaceAll('-', '');
        final dateTag = bizCompact.length == 8 ? bizCompact : todayCompact;
        zCounterRef =
            _db.collection('Counters').doc('zreport_${primaryBranchId}_$dateTag');
        final zCounterSnap = await tx.get(zCounterRef);
        final currentSeq =
            zCounterSnap.exists ? _intValue(_docDataMap(zCounterSnap)['count']) : 0;
        nextZSeq = currentSeq + 1;
        resolvedZNo = 'Z-$dateTag-${nextZSeq.toString().padLeft(2, '0')}';
      }

      if (zCounterRef != null) {
        tx.set(
          zCounterRef,
          {
            'count': nextZSeq,
            'branchId': primaryBranchId,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }

      final update = <String, dynamic>{
        if (!_hasNonEmptyStringList(data['branchIds']) && branchIds.isNotEmpty)
          'branchIds': branchIds,
        if ((data['branchId']?.toString().trim() ?? '').isEmpty &&
            branchIds.isNotEmpty)
          'branchId': branchIds.first,
        'closedAt': FieldValue.serverTimestamp(),
        'closingBalance': _roundMoney(closingBalance),
        'expectedBalance': _roundMoney(expectedBalance),
        'variance': _roundMoney(closingBalance - expectedBalance),
        'closedBy': closedBy.trim().isNotEmpty ? closedBy.trim() : actor.id,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        if (closingPackNo != null && closingPackNo.trim().isNotEmpty)
          'closingPackNo': closingPackNo.trim(),
        if (closingDenominations != null && closingDenominations.isNotEmpty)
          'closingDenominations': closingDenominations,
        if (resolvedZNo.isNotEmpty) 'zReportNumber': resolvedZNo,
        if (modApprovedBy != null && modApprovedBy.trim().isNotEmpty)
          'modApprovedBy': modApprovedBy.trim(),
        if (modApprovedUid != null && modApprovedUid.trim().isNotEmpty)
          'modApprovedUid': modApprovedUid.trim(),
        if (initialBlindCount != null)
          'initialBlindCount': _roundMoney(initialBlindCount),
        if (recountCount > 0) 'recountCount': recountCount,
        if (recountHistory.isNotEmpty) 'recountHistory': recountHistory,
        'isForceClosed': isForceClosed,
        if (overriddenBy != null && overriddenBy.trim().isNotEmpty)
          'overriddenBy': overriddenBy.trim(),
        'activeOrdersAtClose': activeOrdersAtClose,
        'sessionDurationMinutes': sessionDurationMinutes,
        ...metrics,
        'lastRegisterOperationId': cleanOperationId,
        'offlineUpdated': false,
        'offlineSyncStatus': 'synced',
      };
      tx.update(ref, update);
      if (lockRef != null &&
          lockSnap != null &&
          lockSnap.exists &&
          _docDataMap(lockSnap)['activeSessionId']?.toString().trim() ==
              sessionId) {
        tx.set(
          lockRef,
          {
            'branchId': primaryBranchId,
            'activeSessionId': null,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }
      _writeOperation(
        tx,
        opRef,
        type: 'register_close',
        status: 'synced',
        branchIds: branchIds,
        orderIds: const <String>[],
        actor: actor,
        payload: update,
        result: {
          'sessionId': sessionId,
          if (resolvedZNo.isNotEmpty) 'zReportNumber': resolvedZNo,
        },
        isExistingOperation: opSnap.exists,
      );
      return resolvedZNo.isNotEmpty ? resolvedZNo : null;
    }, timeout: writeTimeout);
  }

  Future<void> forceCloseRegister({
    required String sessionId,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
    double? expectedBalance,
    Map<String, dynamic>? metrics,
  }) async {
    final cleanOperationId = _operationDocId(operationId);
    PosDirectWriteGuard.requireRegisterAction(
      branchId: branchId,
      operationId: cleanOperationId,
      actor: actor,
      action: 'repair the cash register',
    );
    final opRef = _operations.doc(cleanOperationId);
    final online = await _hasInternet();

    if (!online) {
      final now = DateTime.now();
      final update = {
        'closedAt': Timestamp.fromDate(now),
        'closedBy': actor.id,
        'isForceClosed': true,
        'overriddenBy': actor.id,
        'forceClosedReason': 'stale_register_repair',
        if (expectedBalance != null)
          'expectedBalance': _roundMoney(expectedBalance),
        if (metrics != null && metrics.isNotEmpty) ...metrics,
        'lastRegisterOperationId': cleanOperationId,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
      };
      final batch = _db.batch();
      batch.set(
        _db.collection('pos_registers').doc(sessionId),
        update,
        SetOptions(merge: true),
      );
      batch.set(
        opRef,
        _operationPayload(
          operationId: cleanOperationId,
          type: 'register_force_close',
          status: 'pending',
          branchIds: <String>[branchId],
          orderIds: const <String>[],
          actor: actor,
          payload: {'sessionId': sessionId},
          result: {'sessionId': sessionId},
          offlineQueued: true,
        ),
        SetOptions(merge: true),
      );
      await batch.commit();
    } else {
      await _runSafeTransaction<void>((tx) async {
        final opSnap = await tx.get(opRef);
        final ref = _db.collection('pos_registers').doc(sessionId);
        final snap = await tx.get(ref);
        if (!snap.exists) {
          throw StateError('Register session not found. Refresh POS and try again.');
        }
        final data = _docDataMap(snap);
        if (data['closedAt'] != null) {
          return; // Idempotency check: already closed
        }
        final existingBranchIds = _stringList(data['branchIds']);
        final effectiveBranchIds = existingBranchIds.isNotEmpty
            ? existingBranchIds
            : <String>[branchId];
        final effectiveBranch = effectiveBranchIds.first.trim();
        final lockRef = _db.collection('pos_register_locks').doc(effectiveBranch);
        final lockSnap = await tx.get(lockRef);

        final bizCompact = (data['businessDate'] ?? data['date'] ?? _todayString())
            .toString()
            .replaceAll('-', '');
        final dateTag =
            bizCompact.length == 8 ? bizCompact : _todayString().replaceAll('-', '');
        final zCounterRef =
            _db.collection('Counters').doc('zreport_${effectiveBranch}_$dateTag');
        final zCounterSnap = await tx.get(zCounterRef);
        final nextSeq =
            (zCounterSnap.exists ? _intValue(_docDataMap(zCounterSnap)['count']) : 0) +
                1;
        final zReportNumber = 'Z-$dateTag-${nextSeq.toString().padLeft(2, '0')}';

        tx.set(
          zCounterRef,
          {
            'count': nextSeq,
            'branchId': effectiveBranch,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        final existingBranchId = data['branchId']?.toString().trim() ?? '';
        final update = <String, dynamic>{
          if (!_hasNonEmptyStringList(data['branchIds']))
            'branchIds': effectiveBranchIds,
          if (existingBranchId.isEmpty) 'branchId': branchId,
          'closedAt': FieldValue.serverTimestamp(),
          'closedBy': actor.id,
          'zReportNumber': zReportNumber,
          'isForceClosed': true,
          'overriddenBy': actor.id,
          'forceClosedReason': 'stale_register_repair',
          if (expectedBalance != null)
            'expectedBalance': _roundMoney(expectedBalance),
          if (metrics != null && metrics.isNotEmpty) ...metrics,
          'lastRegisterOperationId': cleanOperationId,
          'offlineUpdated': false,
          'offlineSyncStatus': 'synced',
        };
        tx.update(ref, update);
        if (lockSnap.exists &&
            _docDataMap(lockSnap)['activeSessionId']?.toString().trim() ==
                sessionId) {
          tx.set(
            lockRef,
            {
              'branchId': effectiveBranch,
              'activeSessionId': null,
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true),
          );
        }
        _writeOperation(
          tx,
          opRef,
          type: 'register_force_close',
          status: 'synced',
          branchIds: effectiveBranchIds,
          orderIds: const <String>[],
          actor: actor,
          payload: {'sessionId': sessionId},
          result: {'sessionId': sessionId, 'zReportNumber': zReportNumber},
          isExistingOperation: opSnap.exists,
        );
      }, timeout: writeTimeout);
    }
  }

  static List<PosPayment> _flattenLeafPayments(PosPayment payment) {
    if (payment.splits.isEmpty) return <PosPayment>[payment];
    final leaves = <PosPayment>[];
    for (final split in payment.splits) {
      leaves.addAll(_flattenLeafPayments(split));
    }
    return leaves;
  }

  static List<int> _proRateIntTotal(int total, List<double> weights) {
    if (weights.isEmpty || total <= 0) {
      return List<int>.filled(weights.length, 0);
    }
    final minorWeights =
        weights.map((w) => PosMoney.fromDouble(w).minorUnits).toList();
    final totalWeight = minorWeights.fold<int>(0, (acc, w) => acc + w);
    if (totalWeight <= 0) {
      final result = List<int>.filled(weights.length, 0);
      result[0] = total;
      return result;
    }
    final result = <int>[];
    final remainders = <MapEntry<int, int>>[];
    var assigned = 0;
    for (var i = 0; i < minorWeights.length; i++) {
      final numVal = total * minorWeights[i];
      final base = numVal ~/ totalWeight;
      final rem = numVal % totalWeight;
      result.add(base);
      remainders.add(MapEntry(i, rem));
      assigned += base;
    }
    remainders.sort((a, b) => b.value.compareTo(a.value));
    var leftover = total - assigned;
    var idx = 0;
    while (leftover > 0 && idx < remainders.length) {
      result[remainders[idx].key] += 1;
      leftover--;
      idx++;
    }
    return result;
  }

  static List<PosPayment> allocatePaymentAcrossAmounts({
    required PosPayment payment,
    required List<double> dueAmounts,
  }) {
    final dues = dueAmounts
        .map((amount) => _roundMoney(amount < 0 ? 0 : amount))
        .toList(growable: false);
    final totalDue = _roundMoney(
      dues.fold<double>(0, (runningTotal, amount) => runningTotal + amount),
    );
    if (payment.appliedAmount > totalDue + 0.01) {
      throw StateError(
        'Collected payment exceeds the current bill balance due.',
      );
    }
    if (dues.isEmpty) return const <PosPayment>[];
    if (dues.length == 1) return <PosPayment>[payment];

    final sourceParts = _flattenLeafPayments(payment);
    final allocations = List<List<_PaymentSlice>>.generate(
      dues.length,
      (_) => <_PaymentSlice>[],
    );
    final remainingDues = List<double>.from(dues);
    var currentOrderIndex = 0;
    int? lastTouchedIndex;

    for (final part in sourceParts) {
      var remainingApplied = _roundMoney(part.appliedAmount);
      int? lastForPart;
      final partSliceRefs = <(int orderIdx, int listIdx, double applied)>[];

      while (remainingApplied > _currencyEpsilon &&
          currentOrderIndex < remainingDues.length) {
        final due = remainingDues[currentOrderIndex];
        if (due <= _currencyEpsilon) {
          currentOrderIndex++;
          continue;
        }
        final applied =
            _roundMoney(remainingApplied < due ? remainingApplied : due);
        final list = allocations[currentOrderIndex];
        list.add(_PaymentSlice(
          method: part.method,
          label: part.label,
          amount: applied,
          change: 0,
          appliedAmount: applied,
          timestamp: part.timestamp,
          walletHoldId: part.walletHoldId,
          walletAccountId: part.walletAccountId,
          walletPoints: part.walletPoints,
          walletValueMinor: part.walletValueMinor,
          walletRateVersion: part.walletRateVersion,
        ));
        partSliceRefs.add((currentOrderIndex, list.length - 1, applied));
        remainingDues[currentOrderIndex] = _roundMoney(due - applied);
        remainingApplied = _roundMoney(remainingApplied - applied);
        lastForPart = currentOrderIndex;
        lastTouchedIndex = currentOrderIndex;
        if (remainingDues[currentOrderIndex] <= _currencyEpsilon) {
          currentOrderIndex++;
        }
      }

      if (partSliceRefs.length > 1 &&
          (part.walletPoints != null || part.walletValueMinor != null)) {
        final weights = partSliceRefs.map((r) => r.$3).toList();
        final pointsShares = part.walletPoints != null
            ? _proRateIntTotal(part.walletPoints!, weights)
            : null;
        final valueShares = part.walletValueMinor != null
            ? _proRateIntTotal(part.walletValueMinor!, weights)
            : null;
        for (var i = 0; i < partSliceRefs.length; i++) {
          final ref = partSliceRefs[i];
          final existing = allocations[ref.$1][ref.$2];
          allocations[ref.$1][ref.$2] = existing.copyWith(
            walletPoints: pointsShares?[i],
            walletValueMinor: valueShares?[i],
          );
        }
      }

      final change = _roundMoney(part.change);
      if (change > _currencyEpsilon) {
        final target = lastForPart ?? lastTouchedIndex ?? dues.length - 1;
        final targetParts = allocations[target];
        if (targetParts.isNotEmpty && lastForPart == target) {
          final existing = targetParts.removeLast();
          targetParts.add(existing.copyWith(
            amount: _roundMoney(existing.amount + change),
            change: _roundMoney(existing.change + change),
          ));
        } else {
          targetParts.add(_PaymentSlice(
            method: part.method,
            label: part.label,
            amount: change,
            change: change,
            appliedAmount: 0,
            timestamp: part.timestamp,
          ));
        }
      }
    }

    final totalAllocated = _roundMoney(
      allocations.fold<double>(
        0,
        (acc, list) => acc + list.fold<double>(0, (s, p) => s + p.appliedAmount),
      ),
    );
    if ((totalAllocated - payment.appliedAmount).abs() > 0.01) {
      throw StateError('The split payment could not be allocated.');
    }

    return allocations.map((parts) {
      final payments = parts.map((part) => part.toPayment()).toList();
      final amount = _roundMoney(
        payments.fold<double>(
            0, (runningTotal, part) => runningTotal + part.amount),
      );
      final change = _roundMoney(
        payments.fold<double>(
            0, (runningTotal, part) => runningTotal + part.change),
      );
      final appliedAmount = _roundMoney(
        payments.fold<double>(
            0, (runningTotal, part) => runningTotal + part.appliedAmount),
      );
      if (payments.length == 1) {
        return PosPayment(
          method: payments.first.method,
          label: payments.first.label,
          amount: amount,
          change: change,
          appliedAmount: appliedAmount,
          timestamp: payments.first.timestamp,
          walletHoldId: payments.first.walletHoldId,
          walletAccountId: payments.first.walletAccountId,
          walletPoints: payments.first.walletPoints,
          walletValueMinor: payments.first.walletValueMinor,
          walletRateVersion: payments.first.walletRateVersion,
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

  static Map<String, dynamic> operationPayloadForTesting({
    required String operationId,
    required String type,
    required String status,
    required List<String> branchIds,
    required List<String> orderIds,
    required PosMutationActor actor,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> result,
  }) {
    return _operationPayload(
      operationId: operationId,
      type: type,
      status: status,
      branchIds: branchIds,
      orderIds: orderIds,
      actor: actor,
      payload: payload,
      result: result,
    );
  }

  static Map<String, dynamic> _operationPayload({
    required String operationId,
    required String type,
    required String status,
    required List<String> branchIds,
    required List<String> orderIds,
    required PosMutationActor actor,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> result,
    bool offlineQueued = false,
    String? conflictReason,
    Timestamp? clientCreatedAt,
    bool isExistingOperation = false,
  }) {
    final now = clientCreatedAt ?? Timestamp.fromDate(DateTime.now());
    return {
      'operationId': _operationDocId(operationId),
      'type': type,
      'syncStatus': status,
      'status': status,
      'branchIds': _normalizeIds(branchIds),
      'orderIds': _normalizeIds(orderIds),
      'actor': actor.toMap(),
      'actorId': actor.id,
      'actorUid': actor.uid,
      'deviceId': actor.uid.isNotEmpty ? actor.uid : actor.id,
      'payload': _safePayload(payload),
      'result': _safePayload(result),
      'attempts': 0,
      'offlineQueued': offlineQueued,
      if (conflictReason != null && conflictReason.trim().isNotEmpty)
        'conflictReason': conflictReason.trim(),
      if (!isExistingOperation) 'createdAt': FieldValue.serverTimestamp(),
      if (!isExistingOperation) 'clientCreatedAt': now,
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  static String _clampOrderString(dynamic value, int maxLength) {
    final text = value?.toString() ?? '';
    return text.length <= maxLength ? text : text.substring(0, maxLength);
  }

  static Map<String, dynamic> _canonicalOrderPayload(
    Map<String, dynamic> source, {
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
    required int? orderNumber,
    required bool offline,
  }) {
    final payload = Map<String, dynamic>.from(source);
    final items = _mapList(payload['items']);
    final now = TimeUtils.nowQatar();
    final timestamp =
        offline ? Timestamp.fromDate(now) : FieldValue.serverTimestamp();
    if (payload['customerName'] is String) {
      payload['customerName'] = _clampOrderString(payload['customerName'], 100);
    }
    if (payload['notes'] is String) {
      payload['notes'] = _clampOrderString(payload['notes'], 1000);
    }
    if (payload['specialInstructions'] is String) {
      payload['specialInstructions'] =
          _clampOrderString(payload['specialInstructions'], 1000);
    }
    if (payload['address'] is String) {
      payload['address'] = _clampOrderString(payload['address'], 1000);
    }
    if (payload['fullAddress'] is String) {
      payload['fullAddress'] = _clampOrderString(payload['fullAddress'], 1000);
    }
    if (payload['customerAddress'] is String) {
      payload['customerAddress'] =
          _clampOrderString(payload['customerAddress'], 1000);
    }
    if (payload['deliveryAddress'] is String) {
      payload['deliveryAddress'] =
          _clampOrderString(payload['deliveryAddress'], 500);
    }
    if (payload.containsKey('dineInServiceMode')) {
      final rawMode = payload['dineInServiceMode']
              ?.toString()
              .trim()
              .toLowerCase() ??
          '';
      if (rawMode == 'counter' || rawMode == 'counter_service') {
        payload['dineInServiceMode'] = 'counter';
      } else if (rawMode == 'table' || rawMode == 'table_service') {
        payload['dineInServiceMode'] = 'table';
      } else {
        payload.remove('dineInServiceMode');
      }
    }
    if (payload.containsKey('pagerNumber')) {
      final rawPager = _clampOrderString(payload['pagerNumber'], 20).trim();
      if (rawPager.isEmpty) {
        payload.remove('pagerNumber');
      } else {
        payload['pagerNumber'] = rawPager;
      }
    }
    payload.addAll({
      'branchIds': <String>[branchId],
      'branchId': branchId,
      'source': payload['source'] ?? AppConstants.orderSourcePos,
      'orderSource': payload['orderSource'] ?? payload['source'] ?? AppConstants.orderSourcePos,
      'posOrder': true,
      'items': items,
      ..._totalsFromItems(
        items,
        discountPercent: _money(payload['discountPercent']),
        explicitDiscount: _money(payload['discountPercent']) > 0
            ? 0.0
            : DiscountEngine.resolveOrderDiscount(payload),
        couponDiscount: _money(payload['couponDiscount']),
        promoDiscount: _money(payload['promoDiscount']),
        discountBreakdown: payload['discountBreakdown'] is Map
            ? Map<String, dynamic>.from(payload['discountBreakdown'] as Map)
            : null,
        deliveryFee: _money(payload['deliveryFee']),
        explicitExclusiveTax: payload.containsKey('exclusiveTaxAmount')
            ? _money(payload['exclusiveTaxAmount'])
            : null,
      ),
      'timestamp': payload['timestamp'] ?? timestamp,
      'createdAt': payload['createdAt'] ?? timestamp,
      'lastUpdated': timestamp,
      'createdBy': payload['createdBy'] ?? actor.id,
      'createdByUid': actor.uid,
      'orderOperationId': operationId,
      'lastOrderOperationId': operationId,
      'posOperationIds': <String>[operationId],
      'paymentStatus':
          payload['paymentStatus'] ?? PosOrderLifecycle.paymentUnpaid,
      'orderStatus':
          payload['orderStatus'] ?? PosOrderLifecycle.stageFromData(payload),
      'inventoryDeducted': payload['inventoryDeducted'] ?? false,
      'inventoryRestored': payload['inventoryRestored'] ?? false,
      'inventoryDeductionStatus':
          payload['inventoryDeductionStatus'] ?? 'pending',
      'offlineUpdated': offline,
      'offlineSyncStatus': offline ? 'pending_upload' : 'synced',
      'requiresOrderNumberReconciliation': offline || orderNumber == null,
      if (PosOrderLifecycle.isKioskOrder(payload) ||
          payload['kioskUnpaid'] == true)
        'autoAcceptEnabled': false,
    });
    if (PosOrderLifecycle.isUnpaidKioskOrder(payload)) {
      payload.remove('autoAcceptDeadline');
      payload['kitchenDecisionStatus'] = 'awaiting_payment';
    }
    if (orderNumber != null && orderNumber > 0) {
      payload['orderNumber'] = orderNumber;
      payload['dailyOrderNumber'] = orderNumber.toString();
    } else {
      final local = 'OFF-${now.millisecondsSinceEpoch % 1000000}';
      payload['offlineDeviceOrderNumber'] = local;
      payload['dailyOrderNumber'] = local;
    }
    return payload;
  }

  static Map<String, dynamic> _paymentUpdate({
    required Map<String, dynamic> data,
    required PosPayment payment,
    required String paymentMode,
    required bool shouldFinalize,
    required String operationId,
    required PosMutationActor actor,
    required bool offline,
    String? registerSessionId,
  }) {
    final cleanRegSessionId = registerSessionId?.trim() ?? '';
    final parts = payment.toPaymentPartMaps();
    final methods = parts
        .map((part) => part['method']?.toString().trim().toLowerCase() ?? '')
        .where((method) => method.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final existingPaid = PosOrderLifecycle.paidAmountFromData(data);
    final nextPaid = _roundMoney(existingPaid + payment.appliedAmount);
    final total = PosOrderLifecycle.totalAmountFromData(data);
    final rawRemaining = (total - nextPaid).clamp(0.0, double.infinity);
    final isFullyPaid = rawRemaining <= _currencyEpsilon + 1e-6;
    final remainingDue = isFullyPaid ? 0.0 : _roundMoney(rawRemaining);
    final effectivePaid =
        isFullyPaid && total > nextPaid ? _roundMoney(total) : nextPaid;
    final walletHoldIds = payment.walletHoldIds;
    final existingPaymentsRaw = data['payments'];
    final existingPayments = existingPaymentsRaw is Iterable
        ? existingPaymentsRaw
            .whereType<Map>()
            .map((e) => _safePayload(e))
            .toList()
        : <Map<String, dynamic>>[];
    final combinedPayments = <Map<String, dynamic>>[
      ...existingPayments,
      ..._paymentRecords(
        payment,
        paymentMode,
        operationId: operationId,
        registerSessionId: cleanRegSessionId.isNotEmpty ? cleanRegSessionId : null,
      ),
    ];
    final combinedMethods = <String>{
      ...existingPayments
          .map((p) => p['method']?.toString().trim().toLowerCase() ?? '')
          .where((m) => m.isNotEmpty),
      ...methods,
    }.toList(growable: false);
    final existingOrderRegId = data['registerSessionId']?.toString().trim() ?? '';
    final update = <String, dynamic>{
      'paymentMethod': payment.isSplit || combinedMethods.length > 1
          ? 'split'
          : (combinedMethods.firstOrNull ?? 'cash'),
      'paymentMode': paymentMode,
      'paymentMethods': combinedMethods.isEmpty ? <String>['cash'] : combinedMethods,
      'paymentAmount': _roundMoney(payment.amount),
      'paymentAppliedAmount': _roundMoney(payment.appliedAmount),
      'paymentChange': _roundMoney(payment.change),
      'paidAmount': effectivePaid,
      'amountPaid': effectivePaid,
      'collectedAmount': effectivePaid,
      'receivedAmount': effectivePaid,
      'balanceDue': remainingDue,
      'payments': combinedPayments,
      if (cleanRegSessionId.isNotEmpty)
        'paymentRegisterSessionIds': FieldValue.arrayUnion([cleanRegSessionId]),
      if (cleanRegSessionId.isNotEmpty && existingOrderRegId.isEmpty)
        'registerSessionId': cleanRegSessionId,
      'isPaid': isFullyPaid,
      'paymentStatus': isFullyPaid
          ? PosOrderLifecycle.paymentPaid
          : (nextPaid > 0
              ? PosOrderLifecycle.paymentPartial
              : PosOrderLifecycle.paymentUnpaid),
      'lastPaymentAt': FieldValue.serverTimestamp(),
      if (isFullyPaid) 'paidAt': FieldValue.serverTimestamp(),
      if (isFullyPaid) 'timestamps.paid': FieldValue.serverTimestamp(),
      'paymentFinalizedAt': FieldValue.serverTimestamp(),
      'paymentFinalizedBy': actor.id,
      'paymentFinalizedByUid': actor.uid,
      'lastPaymentOperationId': operationId,
      'paymentOperationIds': FieldValue.arrayUnion([operationId]),
      'lastUpdated': FieldValue.serverTimestamp(),
      'offlineUpdated': offline,
      'offlineSyncStatus': offline ? 'pending_upload' : 'synced',
      'inventoryDeductionStatus': data['inventoryDeductionStatus'] ?? 'pending',
      'inventoryDeductionState': 'queued',
      'inventoryOutboxQueued': true,
      if (payment.itemAssignments != null &&
          payment.itemAssignments!.isNotEmpty)
        'itemAssignments': payment.itemAssignments,
      if (offline) 'requiresOfflinePaymentReconciliation': true,
    };
    if (walletHoldIds.isNotEmpty) {
      update.addAll({
        'walletHoldIds': FieldValue.arrayUnion(walletHoldIds),
        'walletCaptureHoldIds': FieldValue.arrayUnion(walletHoldIds),
        'walletCaptureStatus':
            data['walletCaptureStatus'] == 'captured' ? 'captured' : 'pending',
        'walletCaptureRequestedAt': FieldValue.serverTimestamp(),
        'walletCapturePaymentOperationId': operationId,
        'walletCaptureLastError': FieldValue.delete(),
      });
    }
    final effectiveShouldFinalize = shouldFinalize && isFullyPaid;
    if (effectiveShouldFinalize) {
      final terminal = PosOrderLifecycle.terminalStatusForOrderType(
        data['Order_type']?.toString() ?? data['orderType']?.toString() ?? '',
      );
      update.addAll({
        if (isFullyPaid && data['kioskUnpaid'] == true)
          'kioskUnpaid': FieldValue.delete(),
        'status': terminal,
        'orderStatus': PosOrderLifecycle.stageCompleted,
        'completedAt': FieldValue.serverTimestamp(),
        if (terminal == AppConstants.statusCollected)
          'collectedAt': FieldValue.serverTimestamp(),
        'timestamps.$terminal': FieldValue.serverTimestamp(),
      });
    } else if (PosOrderLifecycle.shouldMoveKioskOrderToPreparingOnPayment(
      data,
      isFullyPaid: isFullyPaid,
      shouldFinalize: effectiveShouldFinalize,
    )) {
      // Kiosk pay-at-cashier flow: once fully paid at the cashier, release
      // the order to the kitchen immediately in `preparing`.
      update.addAll({
        'kioskUnpaid': FieldValue.delete(),
        'kdsActive': true,
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionAccepted,
        'acceptedAt': FieldValue.serverTimestamp(),
        'acceptedBy': actor.id,
        'isAutoAccepted': false,
        'timestamps.${AppConstants.statusPreparing}':
            FieldValue.serverTimestamp(),
      });
    } else if (isFullyPaid) {
      // If it was a kiosk order waiting for payment, remove the flag so it appears on KDS
      if (data['kioskUnpaid'] == true) {
        update['kioskUnpaid'] = FieldValue.delete();
      }
      if (PosOrderLifecycle.isKioskOrder(data) && data['kdsActive'] != true) {
        update['kdsActive'] = true;
      }
    } else if (data['kioskUnpaid'] == true ||
        PosOrderLifecycle.isKioskOrder(data)) {
      // Partial payment on a kiosk order must keep it held from KDS until fully settled.
      update['kioskUnpaid'] = true;
    }
    return update;
  }

  static List<Map<String, dynamic>> _paymentRecords(
    PosPayment payment,
    String mode, {
    String? operationId,
    String? registerSessionId,
  }) {
    final cleanRegSessionId = registerSessionId?.trim() ?? '';
    final cleanOpId = operationId?.trim() ?? '';
    final parts = payment.toPaymentPartMaps();
    final records = parts.asMap().entries.map((entry) {
      final idx = entry.key;
      final part = entry.value;
      final timestampMs = _intValue(
        part['timestampMs'],
        fallback: DateTime.now().millisecondsSinceEpoch,
      );
      return {
        if (cleanOpId.isNotEmpty) 'paymentId': '${cleanOpId}_$idx',
        'method': part['method'] ?? 'cash',
        if (part['label'] != null) 'label': part['label'],
        'amount': _money(part['amount']),
        'change': _money(part['change']),
        'appliedAmount': _money(part['appliedAmount']),
        'paymentMode': mode,
        if (cleanRegSessionId.isNotEmpty)
          'registerSessionId': cleanRegSessionId,
        'recordedAt': Timestamp.fromMillisecondsSinceEpoch(timestampMs),
        if (part['walletHoldId'] != null) 'walletHoldId': part['walletHoldId'],
        if (part['walletAccountId'] != null)
          'walletAccountId': part['walletAccountId'],
        if (part['walletPoints'] != null) 'walletPoints': part['walletPoints'],
        if (part['walletValueMinor'] != null)
          'walletValueMinor': part['walletValueMinor'],
        if (part['walletRateVersion'] != null)
          'walletRateVersion': part['walletRateVersion'],
      };
    }).toList(growable: false);
    if (payment.itemAssignments != null &&
        payment.itemAssignments!.isNotEmpty) {
      return records
          .map((record) => {
                ...record,
                'itemAssignments': payment.itemAssignments,
              })
          .toList(growable: false);
    }
    return records;
  }

  static Map<String, dynamic> _kdsTransitionUpdate({
    required Map<String, dynamic> data,
    required String action,
    required PosMutationActor actor,
    String? reason,
    bool isAutoAccepted = false,
    bool requestCancellationOnly = false,
  }) {
    final cleanReason = reason?.trim();
    final now = FieldValue.serverTimestamp();
    final itemTimestamp = Timestamp.fromDate(DateTime.now());
    final actionKey = action.trim().toLowerCase();
    if (!actor.isManager &&
        !actor.isSuperAdmin &&
        (actionKey == '__kds_approve_cancellation__' ||
            actionKey == '__kds_reject_cancellation__' ||
            actionKey == 'force_cancel')) {
      throw StateError('Manager authorization is required for $action');
    }
    if (requestCancellationOnly) {
      return {
        'cancellationRequestStatus': 'pending',
        'cancellationApprovalStatus': 'pending',
        'cancellationRequestReason': cleanReason ?? '',
        'cancellationRequestedBy': actor.id,
        'cancellationRequestedByUid': actor.uid,
        'cancellationRequestedAt': now,
        'cancellationRequest': {
          'status': 'pending',
          'reason': cleanReason ?? '',
          'requestedBy': actor.id,
          'requestedByUid': actor.uid,
          'requestedAt': Timestamp.fromDate(DateTime.now()),
        },
        'lastUpdated': now,
      };
    }
    switch (action) {
      case 'acknowledge_cancelled':
        return {
          'isAcknowledged': true,
          'lastUpdated': now,
        };
      case 'dismiss_cancelled':
        return {
          'isKdsDismissed': true,
          'status': AppConstants.statusCancelled,
          'orderStatus': PosOrderLifecycle.stageCancelled,
          'lastUpdated': now,
        };
      case '__kds_reject_pending__':
      case '__kds_cancel_order__':
      case '__kds_approve_cancellation__':
      case 'cancelled':
      case 'force_cancel':
        final wasPaid = PosOrderLifecycle.isPaymentCaptured(data);
        final wasPartial = PosOrderLifecycle.isPartiallyPaid(data);
        final paidForRefund = PosOrderLifecycle.paidAmountFromData(data);
        return {
          'status': AppConstants.statusCancelled,
          'orderStatus': PosOrderLifecycle.stageCancelled,
          if (wasPaid || wasPartial) 'paymentStatus': 'refunded',
          if ((wasPaid || wasPartial) && paidForRefund > 0)
            'refundedAmount': _roundMoney(paidForRefund),
          if (wasPartial) 'refundRequired': true,
          if (data['pricingIntegrityFailed'] == true)
            'pricingIntegrityFailed': FieldValue.delete(),
          if (data['requiresReview'] == true)
            'requiresReview': FieldValue.delete(),
          if (data['fraudFlag'] == true)
            'fraudFlag': FieldValue.delete(),
          'cancellationReason': cleanReason ?? 'Cancelled from POS',
          'cancelledAt': now,
          'cancelledBy': actor.id,
          'cancelledByUid': actor.uid,
          'cancellationApprovalStatus': action == '__kds_approve_cancellation__'
              ? 'approved'
              : FieldValue.delete(),
          'cancellationRequestStatus': action == '__kds_approve_cancellation__'
              ? 'approved'
              : FieldValue.delete(),
          'cancelledFromKitchen': action == '__kds_reject_pending__' || action == '__kds_cancel_order__',
          if (action == '__kds_reject_pending__' || action == '__kds_cancel_order__')
            'isKdsDismissed': true,
          'kitchenDecisionStatus': action == '__kds_reject_pending__'
              ? PosOrderLifecycle.kitchenDecisionRejected
              : FieldValue.delete(),
          'hasActiveAddOns': false,
          'lastUpdated': now,
        };
      case '__kds_reject_cancellation__':
        return {
          'cancellationRequestStatus': 'rejected',
          'cancellationApprovalStatus': 'rejected',
          'cancellationRejectedReason': cleanReason ?? '',
          'cancellationRejectedBy': actor.id,
          'cancellationRejectedAt': now,
          'lastUpdated': now,
        };
      default:
        if (PosOrderLifecycle.stageFromData(data) ==
                PosOrderLifecycle.stageCancelled &&
            action != 'dismiss_cancelled' &&
            action != 'acknowledge_cancelled') {
          throw StateError('Order is already cancelled.');
        }

        final normalized = AppConstants.normalizeStatus(action);

        // Hard safety gate: unpaid kiosk orders cannot enter kitchen prep or
        // fulfillment before full payment is collected at the cashier.
        final blocksUnpaidKiosk = normalized == AppConstants.statusPreparing ||
            normalized == AppConstants.statusPrepared ||
            normalized == AppConstants.statusServed ||
            normalized == AppConstants.statusCollected ||
            normalized == AppConstants.statusDelivered;
        if (blocksUnpaidKiosk && PosOrderLifecycle.isUnpaidKioskOrder(data)) {
          throw StateError(
            'Kiosk order must be fully paid at the cashier before it can enter preparation.',
          );
        }

        // INTERCEPT: If the kitchen taps "Served" on a Delivery order,
        // we only advance the internal kitchen progress (orderStatus) to 'served' 
        // to clear it from the KDS, but we leave the global 'status' intact so it 
        // doesn't break the dispatcher/driver workflow!
        final rawOrderType = (data['Order_type'] ?? data['orderType'] ?? '').toString();
        final isDelivery = AppConstants.isDeliveryOrder(rawOrderType);

        if (normalized == AppConstants.statusServed && isDelivery) {
          return <String, dynamic>{
            'orderStatus': AppConstants.statusServed,
            'lastUpdated': now,
            'timestamps.kds_handed_over': now,
          };
        }

        final update = <String, dynamic>{
          'status': normalized,
          'orderStatus': PosOrderLifecycle.normalizeOrderStage(normalized),
          'lastUpdated': now,
          'timestamps.$normalized': now,
          if (data['kioskUnpaid'] == true) 'kioskUnpaid': FieldValue.delete(),
        };
        if (normalized == AppConstants.statusPreparing) {
          update['kitchenDecisionStatus'] = isAutoAccepted
              ? PosOrderLifecycle.kitchenDecisionAutoAccepted
              : PosOrderLifecycle.kitchenDecisionAccepted;
          update['acceptedAt'] = now;
          update['acceptedBy'] = actor.id;
          update['isAutoAccepted'] = isAutoAccepted;

          // Check if this transition is a RECALL (i.e. moving back from served/prepared/ready/pickedUp/delivered/completed status)
          final prevStatusRaw = (data['status']?.toString() ?? '').trim();
          final prevStatus = prevStatusRaw.toLowerCase();
          final prevOrderStage =
              (data['orderStatus']?.toString() ?? '').trim().toLowerCase();
          final isRecall = _isKdsRecallTransition(data, action);

          if (isRecall) {
            if (prevStatus == AppConstants.statusRefunded ||
                prevOrderStage == AppConstants.statusRefunded) {
              throw StateError('Cannot recall a refunded order.');
            }
            final items = _mapList(data['items']);
            final resetItems = items.map((item) {
              final copy = Map<String, dynamic>.from(item);
              if (PosOrderLifecycle.isItemCancelled(copy)) return copy;
              copy['kdsCompleted'] = false;
              copy['completed'] = false;
              copy.remove('kdsCompletedAt');
              copy.remove('kdsCompletedBy');
              copy.remove('kdsPreparedAt');
              return copy;
            }).toList();
            update['items'] = resetItems;
            update['completedItems'] = <int>[];
            update['completedItemLineIds'] = <String>[];
            update['hasActiveAddOns'] = false;
            update['previousItemCount'] = 0;
            update['riderId'] = FieldValue.delete();
            update['autoAssignStarted'] = FieldValue.delete();
            update['servedAt'] = FieldValue.delete();
            update['timestamps.served'] = FieldValue.delete();
            update['completedAt'] = FieldValue.delete();
            update['preparedAt'] = FieldValue.delete();
            update['timestamps.prepared'] = FieldValue.delete();
            update['pickedUpAt'] = FieldValue.delete();
            update['timestamps.pickedUp'] = FieldValue.delete();
            update['timestamps.pickedup'] = FieldValue.delete();
            update['deliveredAt'] = FieldValue.delete();
            update['timestamps.delivered'] = FieldValue.delete();
            update['collectedAt'] = FieldValue.delete();
            update['timestamps.collected'] = FieldValue.delete();
            update['timestamps.kds_handed_over'] = FieldValue.delete();
            update['aggregatorHandoffStatus'] = FieldValue.delete();
            update['aggregatorHandedAt'] = FieldValue.delete();
            update['aggregatorDeliveredAt'] = FieldValue.delete();
            update['recalledAt'] = now;
            update['recalledBy'] = actor.id;
            update['isRecall'] = true;
            update['previousStatus'] = prevStatusRaw;
            if (isDelivery) {
              update['suppressAutoAssign'] = true;
            }
            update['statusHistory'] = FieldValue.arrayUnion([
              {
                'status': AppConstants.statusPreparing,
                'previousStatus': prevStatusRaw,
                'timestamp': itemTimestamp,
                'by': actor.id,
                'isRecall': true,
                if (cleanReason != null) 'reason': cleanReason,
              },
            ]);
          } else {
            final orderType = (data['Order_type'] ?? data['orderType'] ?? data['type'] ?? '').toString();
            final riderId = (data['riderId'] ?? '').toString();
            final bool hasAutoAssignStarted = data['autoAssignStarted'] != null;
            final usesAggregatorRider = data['usingAggregatorRider'] == true || 
                data['aggregatorRiderMode'] == 'aggregator' || 
                data['riderMode'] == 'aggregator';
            
            if (AppConstants.normalizeOrderType(orderType) == AppConstants.orderTypeDelivery && 
                riderId.isEmpty && 
                !usesAggregatorRider && 
                !hasAutoAssignStarted) {
              update['autoAssignStarted'] = now;
              update['lastAssignmentUpdate'] = now;
            }
          }
        }
        if (normalized == AppConstants.statusPrepared) {
          update['preparedAt'] = now;
          update['kitchenDecisionStatus'] = 'prepared';
          final prevStatus = data['status']?.toString();
          if (prevStatus != AppConstants.statusPrepared) {
            final items = _mapList(data['items']);
            final int prevCount = _intValue(data['previousItemCount'], fallback: 0);
            final bool hasAddOns = data['hasActiveAddOns'] == true && prevCount > 0;
            final resetItems = <Map<String, dynamic>>[];
            for (int i = 0; i < items.length; i++) {
              final copy = Map<String, dynamic>.from(items[i]);
              if (PosOrderLifecycle.isItemCancelled(copy)) {
                resetItems.add(copy);
                continue;
              }
              if (hasAddOns && i < prevCount) {
                // Preserve completed state for dishes from previous rounds!
                copy['kdsCompleted'] = true;
                copy['completed'] = true;
              } else {
                copy['kdsCompleted'] = false;
                copy['completed'] = false;
                copy.remove('kdsCompletedAt');
                copy.remove('kdsCompletedBy');
                copy['kdsPreparedAt'] = itemTimestamp;
              }
              resetItems.add(copy);
            }
            update['items'] = resetItems;
            final syncCompleted = _syncCompletedLists(resetItems);
            update['completedItems'] = syncCompleted['completedItems'];
            update['completedItemLineIds'] = syncCompleted['completedItemLineIds'];
          }
        }
        if (normalized == AppConstants.statusServed) {
          update['servedAt'] = now;
          final items = _mapList(data['items']);
          final servedItems = items.map((item) {
            final copy = Map<String, dynamic>.from(item);
            if (PosOrderLifecycle.isItemCancelled(copy)) return copy;
            copy['kdsCompleted'] = true;
            copy['completed'] = true;
            if (copy['kdsCompletedAt'] == null) {
              copy['kdsCompletedAt'] = itemTimestamp;
              copy['kdsCompletedBy'] = actor.id;
            }
            return copy;
          }).toList();
          final syncCompleted = _syncCompletedLists(servedItems);
          update['items'] = servedItems;
          update['completedItems'] = syncCompleted['completedItems'];
          update['completedItemLineIds'] = syncCompleted['completedItemLineIds'];
          if (PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
            data,
            normalized,
          )) {
            final targetOrderType = (data['Order_type'] ?? data['orderType'] ?? '').toString();
            update['status'] = PosOrderLifecycle.terminalStatusForOrderType(targetOrderType);
            update['orderStatus'] = PosOrderLifecycle.stageCompleted;
            update['completedAt'] = now;
          }
        }
        if (normalized == AppConstants.statusServed ||
            normalized == AppConstants.statusPickedUp ||
            normalized == AppConstants.statusPaid ||
            normalized == AppConstants.statusCollected) {
          update['hasActiveAddOns'] = false;
        }
        if (normalized == AppConstants.statusPickedUp) {
          update['pickedUpAt'] = now;
          final aggCharge = AggregatorService.calculateOrderCharge(data);
          final isAggRider = aggCharge.isThirdPartyRiderFlow ||
              data['usingAggregatorRider'] == true ||
              data['aggregatorRiderMode'] == 'aggregator' ||
              data['riderMode'] == 'aggregator';
          if (isAggRider) {
            update['aggregatorHandoffStatus'] = 'handed_to_aggregator';
            update['aggregatorHandedAt'] = now;
          }
        }
        if (normalized == AppConstants.statusPaid ||
            normalized == AppConstants.statusCollected ||
            normalized == AppConstants.statusDelivered) {
          update['completedAt'] = now;
        }
        if (normalized == AppConstants.statusCollected) {
          update['collectedAt'] = now;
        }
        if (normalized == AppConstants.statusDelivered) {
          update['deliveredAt'] = now;
        }
        if (normalized == AppConstants.statusPaid ||
            normalized == AppConstants.statusCollected) {
          if (data['isPaid'] != true) {
            update['isPaid'] = true;
            update['paymentStatus'] = PosOrderLifecycle.paymentPaid;
            update['paidAt'] = now;
          }
        }
        return update;
    }
  }

  static bool _isKdsRecallTransition(
    Map<String, dynamic> data,
    String action, {
    Map<String, dynamic>? extraUpdates,
  }) {
    if (extraUpdates?['isRecall'] == true) return true;
    final normalized = AppConstants.normalizeStatus(action);
    if (normalized != AppConstants.statusPreparing) return false;
    final prevStatus = (data['status']?.toString() ?? '').trim().toLowerCase();
    final prevOrderStage =
        (data['orderStatus']?.toString() ?? '').trim().toLowerCase();
    const recallable = <String>{
      'prepared',
      'served',
      'paid',
      'collected',
      'pickedup',
      'delivered',
      'ready',
      'ready_for_pickup',
      'completed',
    };
    return recallable.contains(prevStatus) ||
        recallable.contains(prevOrderStage);
  }

  static void _requireNonTerminalForKdsItem(
    Map<String, dynamic> data,
    String cleanOrderId,
  ) {
    if (PosOrderLifecycle.isCancelled(data)) {
      throw StateError('Order $cleanOrderId is already cancelled.');
    }
    final statusLower = (data['status']?.toString() ?? '').trim().toLowerCase();
    final stageLower =
        (data['orderStatus']?.toString() ?? '').trim().toLowerCase();
    if (PosOrderLifecycle.isCompleted(data) ||
        statusLower == AppConstants.statusServed ||
        statusLower == AppConstants.statusPickedUp.toLowerCase() ||
        statusLower == AppConstants.statusPickedUpLegacy ||
        statusLower == AppConstants.statusDelivered ||
        statusLower == AppConstants.statusRefunded ||
        stageLower == AppConstants.statusServed ||
        stageLower == AppConstants.statusPickedUp.toLowerCase() ||
        stageLower == AppConstants.statusPickedUpLegacy ||
        stageLower == AppConstants.statusDelivered ||
        stageLower == AppConstants.statusRefunded) {
      throw StateError(
        'Cannot update item status on order $cleanOrderId because it is already $statusLower.',
      );
    }
  }

  static String _kdsMessage(String action, bool requestOnly) {
    if (requestOnly) return 'Cancellation request sent for manager approval.';
    switch (action) {
      case 'acknowledge_cancelled':
        return 'Order cancellation acknowledged.';
      case 'dismiss_cancelled':
        return 'Cancelled order dismissed.';
      case '__kds_reject_pending__':
      case '__kds_cancel_order__':
      case '__kds_approve_cancellation__':
      case 'cancelled':
      case 'force_cancel':
        return 'Order cancelled successfully.';
      case '__kds_reject_cancellation__':
        return 'Cancellation request rejected.';
      default:
        return 'Order updated.';
    }
  }

  void _writeOperation(
    Transaction tx,
    DocumentReference<Map<String, dynamic>> opRef, {
    required String type,
    required String status,
    required List<String> branchIds,
    required List<String> orderIds,
    required PosMutationActor actor,
    required Map<String, dynamic> payload,
    required Map<String, dynamic> result,
    Timestamp? clientCreatedAt,
    bool isExistingOperation = false,
  }) {
    tx.set(
      opRef,
      _operationPayload(
        operationId: opRef.id,
        type: type,
        status: status,
        branchIds: branchIds,
        orderIds: orderIds,
        actor: actor,
        payload: payload,
        result: result,
        clientCreatedAt: clientCreatedAt,
        isExistingOperation: isExistingOperation,
      ),
      SetOptions(merge: true),
    );
    if (!isExistingOperation) {
      tx.set(
        _db.collection(auditCollection).doc('client_${opRef.id}'),
        {
          'operationId': opRef.id,
          'action': type,
          'source': 'client_firestore',
          'status': status,
          'branchIds': _normalizeIds(branchIds),
          'orderIds': _normalizeIds(orderIds),
          'actorId': actor.id,
          'actorUid': actor.uid,
          'createdAt': FieldValue.serverTimestamp(),
          'metadata': _safePayload(payload),
        },
        SetOptions(merge: true),
      );
    }
  }

  void _occupyTableIfNeeded({
    required Transaction tx,
    required DocumentReference<Map<String, dynamic>> branchRef,
    required String tableRoot,
    required String branchId,
    required String orderId,
    required Map<String, dynamic> data,
    required PosMutationActor actor,
    required String operationId,
    required String reason,
  }) {
    final source = (data['source'] ?? data['orderSource'] ?? '').toString().toLowerCase();
    final isKioskOrder = source == 'kiosk' || source == AppConstants.orderSourceKiosk;
    if (!AppConstants.isDineInOrder(
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
    )) {
      return;
    }
    final tableId = data['tableId']?.toString().trim() ?? '';
    if (tableId.isEmpty) return; // Legacy counter-pickup kiosk orders have no tableId
    final tableName = data['tableName']?.toString() ??
        data['tableNumber']?.toString() ??
        tableId;
    tx.update(branchRef, {
      '$tableRoot.$tableId.status': 'occupied',
      '$tableRoot.$tableId.occupiedSource': isKioskOrder ? 'kiosk_order' : 'pos_order',
      '$tableRoot.$tableId.currentOrderId': orderId,
      '$tableRoot.$tableId.activeOrderIds': FieldValue.arrayUnion([orderId]),
      '$tableRoot.$tableId.tableName': tableName,
      '$tableRoot.$tableId.occupiedAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconcileReason': reason,
      '$tableRoot.$tableId.lastTableReconciledBy': actor.id,
      'lastPosTableOperationId': _operationDocId(operationId),
      '$tableRoot.$tableId.dirtyAt': FieldValue.delete(),
      '$tableRoot.$tableId.seatingHoldId': FieldValue.delete(),
      '$tableRoot.$tableId.seatingHoldBy': FieldValue.delete(),
      '$tableRoot.$tableId.seatingHoldByUid': FieldValue.delete(),
      '$tableRoot.$tableId.seatingHoldAt': FieldValue.delete(),
      '$tableRoot.$tableId.seatingHoldExpiresAt': FieldValue.delete(),
    });
  }

  static Map<String, dynamic> _offlineTableOccupiedUpdate({
    required String branchId,
    required String orderId,
    required Map<String, dynamic> data,
    required PosMutationActor actor,
    required String operationId,
    required String reason,
  }) {
    if (!AppConstants.isDineInOrder(
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
    )) {
      return const <String, dynamic>{};
    }
    final tableId = data['tableId']?.toString().trim() ?? '';
    if (tableId.isEmpty) return const <String, dynamic>{};
    final tableName = data['tableName']?.toString() ??
        data['tableNumber']?.toString() ??
        tableId;
    return {
      'lastPosTableOperationId': _operationDocId(operationId),
      'Tables': {
        tableId: {
          'status': 'occupied',
          'occupiedSource': 'pos_order',
          'currentOrderId': orderId,
          'activeOrderIds': FieldValue.arrayUnion([orderId]),
          'tableName': tableName,
          'occupiedAt': Timestamp.now(),
          'lastTableReconcileReason': reason,
          'lastTableReconciledBy': actor.id,
          'offlineUpdated': true,
        },
      },
    };
  }

  Future<void> _reconcileTablesForOrders(
    List<String> orderIds, {
    required PosMutationActor actor,
  }) async {
    final seen = <String>{};
    for (final orderId in orderIds) {
      try {
        final snap = await _orders.doc(orderId).get();
        final data = snap.data();
        if (data == null) continue;
        if (PosOrderLifecycle.isCounterDineInOrder(data)) continue;
        final branchIds = _orderBranchIds(data);
        final branchId = branchIds.isNotEmpty ? branchIds.first : '';
        final tableId = data['tableId']?.toString().trim() ?? '';
        final orderResId = data['reservationId']?.toString().trim();
        if (branchId.isEmpty || tableId.isEmpty) continue;
        final key = '$branchId::$tableId';
        if (!seen.add(key)) continue;
        await reconcileTable(
          branchId: branchId,
          tableId: tableId,
          tableName:
              data['tableName']?.toString() ?? data['tableNumber']?.toString(),
          actor: actor,
          reason: 'payment_finalized',
        );
        unawaited(
          ReservationService().completeSeatedReservationForTable(
            branchId: branchId,
            tableId: tableId,
            reservationId: (orderResId != null && orderResId.isNotEmpty) ? orderResId : null,
            actor: actor.name.isNotEmpty ? actor.name : actor.id,
            reason: 'Payment finalized: order cycle completed',
          ),
        );
      } catch (error, stackTrace) {
        AppLogger.error('POS table reconcile skipped after payment', error: error, stackTrace: stackTrace);
      }
    }
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchActiveTableOrders({
    required String branchId,
    required String tableId,
    String? tableName,
    List<String>? excludeOrderIds,
  }) async {
    final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    final snapById = await _orders
        .where('branchIds', arrayContains: branchId)
        .where('tableId', isEqualTo: tableId)
        .limit(100)
        .get();
    for (final doc in snapById.docs) {
      byId[doc.id] = doc;
    }

    final cleanTableName = tableName?.trim() ?? '';
    if (cleanTableName.isNotEmpty && cleanTableName != tableId.trim()) {
      final snapByName = await _orders
          .where('branchIds', arrayContains: branchId)
          .where('tableName', isEqualTo: cleanTableName)
          .limit(100)
          .get();
      for (final doc in snapByName.docs) {
        byId[doc.id] = doc;
      }
      final snapByNum = await _orders
          .where('branchIds', arrayContains: branchId)
          .where('tableNumber', isEqualTo: cleanTableName)
          .limit(100)
          .get();
      for (final doc in snapByNum.docs) {
        byId[doc.id] = doc;
      }
    }

    final docs = byId.values.where((doc) {
      if (excludeOrderIds != null && excludeOrderIds.contains(doc.id)) {
        return false;
      }
      return PosOrderLifecycle.isActiveDineInTableOccupant(
        doc.data(),
        tableId: tableId,
        tableName: tableName,
      );
    }).toList(growable: false);
    docs.sort((a, b) {
      return _timestampMs(a.data()['timestamp'])
          .compareTo(_timestampMs(b.data()['timestamp']));
    });
    return docs;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchActiveQrSessionsForTable({
    required String branchId,
    required String tableId,
  }) async {
    final activeDocs = await _fetchOpenQrSessionsForTable(
      branchId: branchId,
      tableId: tableId,
    );
    final blockingDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    for (final doc in activeDocs) {
      if (await _qrSessionBlocksTableClean(doc)) {
        blockingDocs.add(doc);
      }
    }
    return blockingDocs;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchOpenQrSessionsForTable({
    required String branchId,
    required String tableId,
  }) async {
    final baseQuery = _db
        .collection('qr_sessions')
        .where('branchIds', arrayContains: branchId)
        .where('tableId', isEqualTo: tableId)
        .limit(100);
    const activeStatuses = {'open', 'ordering', 'waiting_payment'};
    final activeDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    QueryDocumentSnapshot<Map<String, dynamic>>? cursor;
    while (true) {
      final query = cursor == null
          ? baseQuery
          : baseQuery.startAfterDocument(cursor);
      final page = await query.get().timeout(writeTimeout);
      if (page.docs.isEmpty) break;
      for (final doc in page.docs) {
        final status = (doc.data()['status'] ?? '').toString().toLowerCase();
        if (!activeStatuses.contains(status)) continue;
        activeDocs.add(doc);
        if (activeDocs.length > _maxForceClearLinkedDocuments) {
          throw StateError(
            'This table has too many linked records to clear in one safe operation. '
            'Ask an admin to reconcile the table records first.',
          );
        }
      }
      cursor = page.docs.last;
      if (page.docs.length < 100) break;
    }
    return activeDocs;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchOpenQrServiceRequestsForTable({
    required String branchId,
    required String tableId,
  }) async {
    final openDocs = await _fetchOpenQrServiceRequestsForTableRaw(
      branchId: branchId,
      tableId: tableId,
    );
    final blockingDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    for (final doc in openDocs) {
      if (await _qrRequestBlocksTableClean(doc)) {
        blockingDocs.add(doc);
      }
    }
    return blockingDocs;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchOpenQrServiceRequestsForTableRaw({
    required String branchId,
    required String tableId,
  }) async {
    final baseQuery = _db
        .collection('qr_service_requests')
        .where('branchIds', arrayContains: branchId)
        .where('tableId', isEqualTo: tableId)
        .limit(100);
    const openStatuses = {'pending', 'acknowledged', 'open', 'in_progress'};
    final openDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    QueryDocumentSnapshot<Map<String, dynamic>>? cursor;
    while (true) {
      final query = cursor == null
          ? baseQuery
          : baseQuery.startAfterDocument(cursor);
      final page = await query.get().timeout(writeTimeout);
      if (page.docs.isEmpty) break;
      for (final doc in page.docs) {
        final status = (doc.data()['status'] ?? '').toString().toLowerCase();
        if (!openStatuses.contains(status)) continue;
        openDocs.add(doc);
        if (openDocs.length > _maxForceClearLinkedDocuments) {
          throw StateError(
            'This table has too many linked records to clear in one safe operation. '
            'Ask an admin to reconcile the table records first.',
          );
        }
      }
      cursor = page.docs.last;
      if (page.docs.length < 100) break;
    }
    return openDocs;
  }

  Future<bool> _qrSessionBlocksTableClean(
    QueryDocumentSnapshot<Map<String, dynamic>> sessionDoc,
  ) async {
    final data = sessionDoc.data();
    final status = (data['status'] ?? '').toString().toLowerCase();
    if (!const {'open', 'ordering', 'waiting_payment'}.contains(status)) {
      return false;
    }
    if (_qrSessionHasCartItems(data)) return true;
    final orderIds = _stringList(data['orderIds']).take(80).toList();
    if (orderIds.isEmpty) return false;
    final orderSnaps = await Future.wait(
      orderIds.map((id) => _orders.doc(id).get()),
    ).timeout(writeTimeout);
    final tableId = data['tableId']?.toString();
    final tableName = data['tableName']?.toString();
    for (final snap in orderSnaps) {
      if (!snap.exists) continue;
      final order = snap.data() ?? <String, dynamic>{};
      if (_qrOrderBlocksTableClean(
        order,
        tableId: tableId,
        tableName: tableName,
      )) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _qrRequestBlocksTableClean(
    QueryDocumentSnapshot<Map<String, dynamic>> requestDoc,
  ) async {
    final data = requestDoc.data();
    final status = (data['status'] ?? '').toString().toLowerCase();
    if (!const {'pending', 'acknowledged', 'open', 'in_progress'}
        .contains(status)) {
      return false;
    }
    final type = (data['type'] ?? '').toString().toLowerCase();
    if (type != 'request_bill') return true;
    return _requestBillHasPayableOrders(data);
  }

  Future<bool> _requestBillHasPayableOrders(Map<String, dynamic> data) async {
    final sessionId = data['sessionId']?.toString().trim() ?? '';
    final orderIds = <String>{
      ..._stringList(data['orderIds']),
    };
    String? tableId = data['tableId']?.toString();
    String? tableName = data['tableName']?.toString();
    if (sessionId.isNotEmpty) {
      final sessionSnap =
          await _db.collection('qr_sessions').doc(sessionId).get();
      if (sessionSnap.exists) {
        final session = sessionSnap.data() ?? <String, dynamic>{};
        orderIds.addAll(_stringList(session['orderIds']));
        tableId ??= session['tableId']?.toString();
        tableName ??= session['tableName']?.toString();
      }
    }
    if (orderIds.isEmpty) return false;
    final orderSnaps = await Future.wait(
      orderIds.take(80).map((id) => _orders.doc(id).get()),
    ).timeout(writeTimeout);
    for (final snap in orderSnaps) {
      if (!snap.exists) continue;
      final order = snap.data() ?? <String, dynamic>{};
      if (PosOrderLifecycle.isCancelled(order)) continue;
      if (!PosOrderLifecycle.isActiveDineInTableOccupant(
        order,
        tableId: tableId,
        tableName: tableName,
      )) {
        continue;
      }
      if (PosOrderLifecycle.outstandingAmount(order) > _currencyEpsilon) {
        return true;
      }
    }
    return false;
  }

  bool _qrOrderBlocksTableClean(
    Map<String, dynamic> order, {
    String? tableId,
    String? tableName,
  }) {
    if (PosOrderLifecycle.isCancelled(order)) return false;
    return PosOrderLifecycle.isActiveDineInTableOccupant(
      order,
      tableId: tableId,
      tableName: tableName,
    );
  }

  bool _qrSessionHasCartItems(Map<String, dynamic> data) {
    final cart = data['cart'];
    if (cart is! Map) return false;
    final items = cart['items'];
    if (items is! Iterable) return false;
    return items.any((item) {
      if (item is! Map) return false;
      final qty = _intValue(item['quantity'], fallback: 1);
      final itemId = item['itemId']?.toString().trim() ??
          item['id']?.toString().trim() ??
          '';
      return itemId.isNotEmpty && qty > 0;
    });
  }


  static String? _secondaryTableRootKey(
    Map<String, dynamic> branchData,
    String primaryRoot,
  ) {
    if (primaryRoot == 'Tables' && branchData['tables'] is Map) {
      return 'tables';
    }
    if (primaryRoot == 'tables' && branchData['Tables'] is Map) {
      return 'Tables';
    }
    return null;
  }

  static Map<String, dynamic> _tableDirtyUpdate({
    required String tableRoot,
    String? secondaryRoot,
    required String tableId,
    required PosMutationActor actor,
    String? operationId,
    required String reason,
  }) {
    return {
      if (operationId != null && operationId.trim().isNotEmpty)
        'lastPosTableOperationId': _operationDocId(operationId),
      '$tableRoot.$tableId.status': 'dirty',
      '$tableRoot.$tableId.occupiedSource': FieldValue.delete(),
      '$tableRoot.$tableId.occupiedReservationId': FieldValue.delete(),
      '$tableRoot.$tableId.occupiedAt': FieldValue.delete(),
      '$tableRoot.$tableId.occupiedBy': FieldValue.delete(),
      '$tableRoot.$tableId.guestCount': FieldValue.delete(),
      '$tableRoot.$tableId.reservationId': FieldValue.delete(),
      '$tableRoot.$tableId.reservationCustomer': FieldValue.delete(),
      '$tableRoot.$tableId.reservationTime': FieldValue.delete(),
      '$tableRoot.$tableId.currentOrderId': FieldValue.delete(),
      '$tableRoot.$tableId.activeOrderIds': <String>[],
      '$tableRoot.$tableId.qrSessionActive': FieldValue.delete(),
      '$tableRoot.$tableId.qrSessionId': FieldValue.delete(),
      '$tableRoot.$tableId.dirtyAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconcileReason': reason,
      '$tableRoot.$tableId.lastTableReconciledBy': actor.id,
      // Mirror only when alternate case root actually exists on branch doc
      if (secondaryRoot != null) ...{
        '$secondaryRoot.$tableId.status': 'dirty',
        '$secondaryRoot.$tableId.dirtyAt': FieldValue.serverTimestamp(),
        '$secondaryRoot.$tableId.currentOrderId': FieldValue.delete(),
        '$secondaryRoot.$tableId.activeOrderIds': <String>[],
        '$secondaryRoot.$tableId.occupiedAt': FieldValue.delete(),
        '$secondaryRoot.$tableId.occupiedSource': FieldValue.delete(),
        '$secondaryRoot.$tableId.qrSessionActive': FieldValue.delete(),
        '$secondaryRoot.$tableId.qrSessionId': FieldValue.delete(),
      },
    };
  }

  static Map<String, dynamic> _registerOpenPayload({
    required String id,
    required String branchId,
    required String openedBy,
    required double openingBalance,
    String? notes,
    String? openingPackNo,
    Map<String, dynamic>? openingDenominations,
    required String operationId,
    required bool offline,
  }) {
    final now = Timestamp.fromDate(TimeUtils.nowQatar());
    final bizDate = _todayString();
    return {
      'branchIds': <String>[branchId],
      'branchId': branchId,
      'date': bizDate,
      'businessDate': bizDate,
      'openedBy': openedBy,
      'openingBalance': _roundMoney(openingBalance),
      'openedAt': offline ? now : FieldValue.serverTimestamp(),
      'lastRegisterOperationId': _operationDocId(operationId),
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (openingPackNo != null && openingPackNo.trim().isNotEmpty)
        'openingPackNo': openingPackNo.trim(),
      if (openingDenominations != null && openingDenominations.isNotEmpty)
        'openingDenominations': openingDenominations,
      'closedAt': null,
      'offlineUpdated': offline,
      'offlineSyncStatus': offline ? 'pending_upload' : 'synced',
    };
  }

  static Map<String, dynamic> _totalsFromItems(
    List<Map<String, dynamic>> items, {
    double discountPercent = 0,
    double explicitDiscount = 0,
    double couponDiscount = 0,
    double promoDiscount = 0,
    Map<String, dynamic>? discountBreakdown,
    double deliveryFee = 0,
    double? explicitExclusiveTax,
  }) {
    final subtotal = _roundMoney(items.fold<double>(0, (runningTotal, item) {
      if (PosOrderLifecycle.isItemCancelled(item)) return runningTotal;
      final total = _money(item['total']);
      if (total > 0) return runningTotal + total;

      final price = _money(item['price']);
      final qty = _intValue(item['quantity'], fallback: 1);
      final rawAddons =
          item['addons'] ?? item['addOns'] ?? item['modifiers'] ?? item['extras'];
      double addonUnitTotal = 0;
      if (rawAddons is Iterable) {
        for (final a in rawAddons) {
          if (a is Map) {
            final addonCount =
                _intValue(a['count'] ?? a['quantity'] ?? a['qty'], fallback: 1)
                    .clamp(1, 999);
            addonUnitTotal +=
                _money(a['price'] ?? a['amount'] ?? a['variantprice']) *
                    addonCount;
          }
        }
      }
      final itemDiscPercent = _money(item['discountPercent']);
      final gross = (price + addonUnitTotal) * qty;
      final disc = gross * (itemDiscPercent / 100);
      return runningTotal + _roundMoney(gross - disc);
    }));
    final pctDiscount = discountPercent > 0
        ? _roundMoney(subtotal * (discountPercent / 100))
        : 0.0;
    final resolvedExplicit =
        (discountBreakdown != null && discountBreakdown.isNotEmpty)
            ? DiscountEngine.resolveOrderDiscount({
                'discountBreakdown': discountBreakdown,
              })
            : DiscountEngine.resolveOrderDiscount({
                'discount': explicitDiscount,
                'couponDiscount': couponDiscount,
                'promoDiscount': promoDiscount,
              });
    final rawDiscount = discountPercent > 0
        ? (resolvedExplicit > pctDiscount ? resolvedExplicit : pctDiscount)
        : (resolvedExplicit > 0 ? resolvedExplicit : pctDiscount);
    final discount = _roundMoney(rawDiscount.clamp(0.0, subtotal));
    final fee = deliveryFee > 0 ? _roundMoney(deliveryFee) : 0.0;
    double exclusiveTax = 0.0;
    double inclusiveTax = 0.0;
    for (final item in items) {
      if (PosOrderLifecycle.isItemCancelled(item)) continue;
      final taxAmt = _money(item['taxAmount']);
      final taxPct = _money(item['taxPercent']);
      if (taxAmt <= 0 && taxPct <= 0) continue;
      if (item['isTaxInclusive'] == false) {
        exclusiveTax += taxAmt;
      } else {
        inclusiveTax += taxAmt;
      }
    }
    final taxResult = DiscountEngine.computeEffectiveTax(
      subtotal: subtotal,
      orderDiscount: discount,
      exclusiveTax: exclusiveTax,
      inclusiveTax: inclusiveTax,
    );
    final effectiveExclusiveTax = explicitExclusiveTax != null
        ? _roundMoney(explicitExclusiveTax)
        : taxResult.exclusiveTax;
    final effectiveInclusiveTax = taxResult.inclusiveTax;
    final totalTax = _roundMoney(effectiveExclusiveTax + effectiveInclusiveTax);
    return {
      'subtotal': subtotal,
      'discount': discount,
      'discountPercent': discountPercent,
      if (couponDiscount > 0) 'couponDiscount': _roundMoney(couponDiscount),
      if (promoDiscount > 0) 'promoDiscount': _roundMoney(promoDiscount),
      if (discountBreakdown != null && discountBreakdown.isNotEmpty)
        'discountBreakdown': discountBreakdown,
      if (totalTax > 0) ...{
        'taxAmount': totalTax,
        'tax': totalTax,
        'exclusiveTaxAmount': effectiveExclusiveTax,
        'inclusiveTaxAmount': effectiveInclusiveTax,
      },
      'totalAmount': _roundMoney(
        (subtotal - discount + fee + effectiveExclusiveTax)
            .clamp(0, double.infinity),
      ),
      'itemCount': _itemCount(items),
    };
  }

  /// Exposes item/fee/tax totals calculation for unit testing.
  @visibleForTesting
  static Map<String, dynamic> computeTotalsFromItemsForTesting(
    List<Map<String, dynamic>> items, {
    double discountPercent = 0,
    double explicitDiscount = 0,
    double couponDiscount = 0,
    double promoDiscount = 0,
    Map<String, dynamic>? discountBreakdown,
    double deliveryFee = 0,
    double? explicitExclusiveTax,
  }) {
    return _totalsFromItems(
      items,
      discountPercent: discountPercent,
      explicitDiscount: explicitDiscount,
      couponDiscount: couponDiscount,
      promoDiscount: promoDiscount,
      discountBreakdown: discountBreakdown,
      deliveryFee: deliveryFee,
      explicitExclusiveTax: explicitExclusiveTax,
    );
  }

  static Map<String, dynamic> _syncCompletedLists(
      List<Map<String, dynamic>> items) {
    final completedItemsList = <int>[];
    final completedItemLineIdsList = <String>[];
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      if (PosOrderLifecycle.isItemCancelled(item)) continue;
      if (item['kdsCompleted'] == true || item['completed'] == true) {
        completedItemsList.add(i);
        final lineId = item['lineId']?.toString() ??
            item['itemLineId']?.toString() ??
            item['orderLineId']?.toString() ??
            item['cartLineId']?.toString() ??
            '';
        if (lineId.trim().isNotEmpty) {
          completedItemLineIdsList.add(lineId.trim());
        }
      }
    }
    return {
      'completedItems': completedItemsList,
      'completedItemLineIds': completedItemLineIdsList,
    };
  }

  static bool _canAppendToOrder(Map<String, dynamic> data, String branchId) {
    final branchIds = _orderBranchIds(data);
    if (branchIds.isNotEmpty && !branchIds.contains(branchId)) return false;
    if (PosOrderLifecycle.isPaymentCaptured(data)) return false;
    if (PosOrderLifecycle.isCancelled(data) ||
        PosOrderLifecycle.isCompleted(data)) {
      return false;
    }
    
    final orderStatus = AppConstants.normalizeStatus(data['status']?.toString());
    final isDeliveryPastPickup = AppConstants.normalizeOrderType(data['Order_type']?.toString() ?? data['orderType']?.toString() ?? '') == 'delivery' &&
        ['pickedup', 'delivered', 'rider_assigned', 'needs_rider_assignment'].contains(orderStatus);
    if (isDeliveryPastPickup) return false;
    
    return true;
  }

  static void _assertRecordedTenderOnly(PosPayment payment) {
    if (payment.isAggregator) {
      final aggKey =
          payment.aggregatorDetails!.sourceKey.trim().toLowerCase();
      if (aggKey.isEmpty ||
          payment.splits.isNotEmpty ||
          payment.method.trim().toLowerCase() != aggKey) {
        throw StateError('Unsupported POS tender method: ${payment.method}');
      }
      return;
    }
    final parts =
        payment.splits.isNotEmpty ? payment.splits : <PosPayment>[payment];
    for (final part in parts) {
      final method = part.method.trim().toLowerCase();
      if (!const <String>{
        'cash',
        'card',
        'online',
        'split',
        'wallet_points',
      }.contains(method)) {
        throw StateError('Unsupported POS tender method: ${part.method}');
      }
    }
  }

  T? _resultFromOperation<T>(
    DocumentSnapshot<Map<String, dynamic>> snap,
    T Function(Map<String, dynamic>) parse,
  ) {
    if (!snap.exists) return null;
    final data = snap.data() ?? <String, dynamic>{};
    final status = data['syncStatus']?.toString() ?? data['status']?.toString();
    if (status != 'synced' && status != 'pending' && status != 'completed') {
      return null;
    }
    final result = data['result'];
    return result is Map ? parse(Map<String, dynamic>.from(result)) : null;
  }

  Future<T?> _readLocalOperationResult<T>(
    DocumentReference<Map<String, dynamic>> ref,
    T Function(Map<String, dynamic>) parse,
  ) async {
    try {
      final snap = await ref.get(const GetOptions(source: Source.cache));
      return _resultFromOperation<T>(snap, parse);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _hasInternet() async {
    try {
      return await ConnectionUtils.hasInternetConnection();
    } catch (_) {
      return false;
    }
  }

  static bool _isOfflineLike(Object error) {
    if (error is AssertionError) return false;
    final text = error.toString().toLowerCase();

    if (text.contains('permission-denied') ||
        text.contains('permission denied') ||
        text.contains('unauthenticated')) {
      return false;
    }
    if (error is FirebaseException &&
        (error.code == 'permission-denied' ||
            error.code == 'unauthenticated' ||
            error.code == 'invalid-argument' ||
            error.code == 'aborted' ||
            error.code == 'deadline-exceeded')) {
      return false;
    }

    // Do not fall back for ambiguous TimeoutException (server write may have already committed).
    if (error is TimeoutException) {
      return false;
    }

    // Do not fall back for local validation/state errors
    if (error is StateError) {
      if (text.contains('select a branch') ||
          text.contains('operation id') ||
          text.contains('validation') ||
          text.contains('add at least one item') ||
          text.contains('payable order ids')) {
        return false;
      }
    }
    if (error is ArgumentError) return false;

    // All other exceptions (TimeoutException, network errors, auth refreshes,
    // database contention, etc.) should fall back to the offline batch write ledger.
    return true;
  }

  static List<String> _orderBranchIds(
    Map<String, dynamic> data, [
    List<String> fallbackBranchIds = const [],
  ]) {
    final ids = _stringList(data['branchIds']);
    if (ids.isNotEmpty) return ids;
    for (final key in const ['branchId', 'BranchId', 'branch_id', 'branch']) {
      final val = data[key]?.toString().trim() ?? '';
      if (val.isNotEmpty && val.toLowerCase() != 'all' && val != '*') {
        return <String>[val];
      }
    }
    final cleanFallback = fallbackBranchIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && e.toLowerCase() != 'all' && e != '*')
        .toList();
    if (cleanFallback.isNotEmpty) return cleanFallback;
    return const <String>[];
  }

  @visibleForTesting
  static List<String> orderBranchIdsForTesting(
    Map<String, dynamic> data, [
    List<String> fallbackBranchIds = const [],
  ]) =>
      _orderBranchIds(data, fallbackBranchIds);

  @visibleForTesting
  static String tableRootKeyForTesting(
    Map<String, dynamic>? data, {
    String? tableId,
  }) =>
      _tableRootKey(data, tableId: tableId);

  static String _tableRootKey(
    Map<String, dynamic>? data, {
    String? tableId,
  }) {
    if (data == null) return 'Tables';
    final cleanTableId = tableId?.trim() ?? '';
    if (cleanTableId.isNotEmpty) {
      for (final root in const ['Tables', 'tables', 'DineInTables']) {
        final raw = data[root];
        if (raw is Map && raw.containsKey(cleanTableId)) {
          return root;
        }
      }
    }
    for (final root in const ['Tables', 'tables', 'DineInTables']) {
      final raw = data[root];
      if (raw is Map && raw.isNotEmpty) {
        return root;
      }
    }
    if (data.containsKey('Tables')) return 'Tables';
    if (data.containsKey('tables')) return 'tables';
    if (data.containsKey('DineInTables')) return 'DineInTables';
    return 'Tables';
  }

  static List<Map<String, dynamic>> _mapList(dynamic value) {
    if (value is! Iterable) return <Map<String, dynamic>>[];
    return value.whereType<Map>().map((entry) {
      return Map<String, dynamic>.from(entry);
    }).toList(growable: true);
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return _normalizeIds(value.map((entry) => entry.toString()));
    }
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? const <String>[] : <String>[text];
  }

  static List<String> _normalizeIds(Iterable<String> ids) {
    return ids
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
  }

  @visibleForTesting
  static String forceClearPinHashForTesting({
    required String branchId,
    required String salt,
    required String pin,
  }) {
    return _forceClearPinHash(branchId: branchId, salt: salt, pin: pin);
  }

  @visibleForTesting
  static Map<String, dynamic> kdsTransitionUpdateForTesting({
    required Map<String, dynamic> data,
    required String action,
    required PosMutationActor actor,
    String? reason,
    bool isAutoAccepted = false,
  }) {
    return _kdsTransitionUpdate(
      data: data,
      action: action,
      actor: actor,
      reason: reason,
      isAutoAccepted: isAutoAccepted,
    );
  }

  @visibleForTesting
  static bool areNonCancelledItemsCompletedForTesting(
      List<Map<String, dynamic>> items) {
    final nonCancelledItems =
        items.where((it) => !PosOrderLifecycle.isItemCancelled(it)).toList();
    return nonCancelledItems.isNotEmpty &&
        nonCancelledItems.every((it) =>
            it['kdsCompleted'] == true || it['completed'] == true);
  }

  @visibleForTesting
  static Map<String, dynamic> computeKdsItemTransitionForTesting({
    required Map<String, dynamic> orderData,
    required List<Map<String, dynamic>> items,
  }) {
    final nonCancelledItems =
        items.where((it) => !PosOrderLifecycle.isItemCancelled(it)).toList();
    final allCompleted = nonCancelledItems.isNotEmpty &&
        nonCancelledItems.every((it) =>
            it['kdsCompleted'] == true || it['completed'] == true);
    final currentStatus = (orderData['status']?.toString() ?? '').toLowerCase();
    final currentOrderStage =
        (orderData['orderStatus']?.toString() ?? '').toLowerCase();
    final isInKitchen = currentStatus == AppConstants.statusPreparing ||
        currentOrderStage == AppConstants.statusPreparing ||
        currentStatus == AppConstants.statusPending ||
        currentOrderStage == AppConstants.statusPending;
    final isPreparedStage = currentStatus == AppConstants.statusPrepared ||
        currentOrderStage == AppConstants.statusPrepared ||
        currentStatus == 'ready' ||
        currentOrderStage == 'ready';

    final updates = <String, dynamic>{};
    if (allCompleted && isInKitchen) {
      updates['status'] = AppConstants.statusPrepared;
      updates['orderStatus'] = AppConstants.statusPrepared;
      final int prevCount = _intValue(orderData['previousItemCount'], fallback: 0);
      final bool hasAddOns = orderData['hasActiveAddOns'] == true && prevCount > 0;
      final resetItems = <Map<String, dynamic>>[];
      for (int i = 0; i < items.length; i++) {
        final copy = Map<String, dynamic>.from(items[i]);
        if (hasAddOns && i < prevCount) {
          copy['kdsCompleted'] = true;
          copy['completed'] = true;
        } else {
          copy['kdsCompleted'] = false;
          copy['completed'] = false;
        }
        resetItems.add(copy);
      }
      updates['items'] = resetItems;
      final syncCompleted = _syncCompletedLists(resetItems);
      updates['completedItems'] = syncCompleted['completedItems'];
    } else if (allCompleted && isPreparedStage) {
      final orderType = PosOrderLifecycle.orderTypeFromData(orderData);
      final isDineIn = AppConstants.isDineInOrder(orderType);
      final isDelivery = AppConstants.isDeliveryOrder(orderType);
      if (isDineIn) {
        if (PosOrderLifecycle.isCounterDineInOrder(orderData) &&
            PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
              orderData,
              AppConstants.statusServed,
            )) {
          updates['status'] = AppConstants.statusPaid;
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
          updates['servedAt'] = FieldValue.serverTimestamp();
          updates['completedAt'] = FieldValue.serverTimestamp();
        } else {
          updates['status'] = AppConstants.statusServed;
          updates['orderStatus'] =
              PosOrderLifecycle.normalizeOrderStage(AppConstants.statusServed);
        }
      } else if (isDelivery) {
        updates['status'] = AppConstants.statusPrepared;
        updates['orderStatus'] = AppConstants.statusPrepared;
      } else {
        updates['orderStatus'] = AppConstants.statusServed;
        if (PosOrderLifecycle.isPaymentCaptured(orderData)) {
          final term = PosOrderLifecycle.terminalStatusForOrderType(orderType);
          updates['status'] = term;
          updates['orderStatus'] = PosOrderLifecycle.stageCompleted;
        } else {
          updates['status'] = AppConstants.statusServed;
        }
      }
    } else if (!allCompleted &&
        (currentStatus == AppConstants.statusPending ||
            currentOrderStage == AppConstants.statusPending)) {
      updates['status'] = AppConstants.statusPreparing;
      updates['orderStatus'] = AppConstants.statusPreparing;
    }
    return updates;
  }

  static String _forceClearPinHash({
    required String branchId,
    required String salt,
    required String pin,
  }) {
    final cleanBranchId = branchId.trim();
    final cleanSalt = salt.trim();
    final cleanPin = pin.trim();
    final primary = _fnv32(
      utf8.encode('qore_force_clear_v1|$cleanSalt|$cleanBranchId|$cleanPin'),
    );
    final secondary = _fnv32(
      utf8.encode('qore_force_clear_v1|$cleanPin|$cleanBranchId|$cleanSalt'),
    );
    return '${primary.toRadixString(16).padLeft(8, '0')}'
        '${secondary.toRadixString(16).padLeft(8, '0')}';
  }

  static int _fnv32(List<int> bytes) {
    var hash = 0x811c9dc5;
    for (final byte in bytes) {
      hash ^= byte & 0xff;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash;
  }

  Future<T> _runSafeTransaction<T>(
    Future<T> Function(Transaction tx) handler, {
    Duration? timeout,
  }) async {
    Object? capturedError;
    StackTrace? capturedStack;
    try {
      final future = _db.runTransaction<T>((tx) async {
        capturedError = null;
        capturedStack = null;
        try {
          return await handler(tx);
        } catch (err, st) {
          capturedError = err;
          capturedStack = st;
          rethrow;
        }
      });
      return timeout != null ? await future.timeout(timeout) : await future;
    } catch (outerError, outerStack) {
      if (capturedError != null) {
        Error.throwWithStackTrace(
          capturedError!,
          capturedStack ?? outerStack,
        );
      }
      rethrow;
    }
  }

  static Map<String, dynamic> _docDataMap(DocumentSnapshot doc) {
    final raw = doc.data();
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
    }
    return <String, dynamic>{};
  }

  static bool _hasNonEmptyStringList(dynamic value) {
    if (value is! Iterable) return false;
    return value.any((e) => e.toString().trim().isNotEmpty);
  }

  static Map<String, dynamic> _safePayload(Map<dynamic, dynamic> payload) {
    return payload
        .map((key, value) => MapEntry(key.toString(), _safeValue(value)));
  }

  static dynamic _safeValue(dynamic value) {
    if (value == null ||
        value is String ||
        value is num ||
        value is bool ||
        value is Timestamp) {
      return value;
    }
    if (value is FieldValue) return value.toString();
    if (value is DateTime) return Timestamp.fromDate(value);
    if (value is Iterable) return value.map(_safeValue).toList(growable: false);
    if (value is Map) return _safePayload(value);
    return value.toString();
  }

  static String _cleanId(String value) => value.trim();

  static String _operationDocId(String raw) {
    final normalized = raw
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return normalized.length > 180 ? normalized.substring(0, 180) : normalized;
  }

  static double _money(dynamic value) {
    if (value is num && value.isFinite) return _roundMoney(value.toDouble());
    final parsed =
        double.tryParse(value?.toString().replaceAll(',', '').trim() ?? '');
    if (parsed == null || !parsed.isFinite) return 0;
    return _roundMoney(parsed);
  }

  static int _intValue(dynamic value, {int fallback = 0}) {
    if (value is num && value.isFinite) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }

  static int _itemCount(List<Map<String, dynamic>> items) {
    return items.fold<int>(0, (runningTotal, item) {
      return runningTotal +
          _intValue(item['quantity'], fallback: 1).clamp(1, 99999);
    });
  }

  static double _roundMoney(double value) {
    if (!value.isFinite) return 0;
    return double.parse(value.toStringAsFixed(2));
  }

  static int _timestampMs(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return 0;
  }

  /// Business-day date string in Qatar time with a 04:00 AM rollover cutoff so
  /// shifts operating past midnight remain attributed to their opening business day.
  static String _todayString({int cutoffHour = 4}) {
    final now = TimeUtils.nowQatar().subtract(Duration(hours: cutoffHour));
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }
}

class _PaymentOrderRow {
  final DocumentReference<Map<String, dynamic>> ref;
  final String id;
  final Map<String, dynamic> data;
  final List<String> branchIds;
  final bool alreadyPaid;
  final double due;

  const _PaymentOrderRow({
    required this.ref,
    required this.id,
    required this.data,
    required this.branchIds,
    required this.alreadyPaid,
    required this.due,
  });
}

class _PaymentSlice {
  final String method;
  final String? label;
  final double amount;
  final double change;
  final double appliedAmount;
  final DateTime timestamp;
  final String? walletHoldId;
  final String? walletAccountId;
  final int? walletPoints;
  final int? walletValueMinor;
  final int? walletRateVersion;

  const _PaymentSlice({
    required this.method,
    this.label,
    required this.amount,
    required this.change,
    required this.appliedAmount,
    required this.timestamp,
    this.walletHoldId,
    this.walletAccountId,
    this.walletPoints,
    this.walletValueMinor,
    this.walletRateVersion,
  });

  _PaymentSlice copyWith({
    double? amount,
    double? change,
    int? walletPoints,
    int? walletValueMinor,
  }) =>
      _PaymentSlice(
        method: method,
        label: label,
        amount: amount ?? this.amount,
        change: change ?? this.change,
        appliedAmount: appliedAmount,
        timestamp: timestamp,
        walletHoldId: walletHoldId,
        walletAccountId: walletAccountId,
        walletPoints: walletPoints ?? this.walletPoints,
        walletValueMinor: walletValueMinor ?? this.walletValueMinor,
        walletRateVersion: walletRateVersion,
      );

  PosPayment toPayment() => PosPayment(
        method: method,
        label: label,
        amount: amount,
        change: change,
        appliedAmount: appliedAmount,
        timestamp: timestamp,
        walletHoldId: walletHoldId,
        walletAccountId: walletAccountId,
        walletPoints: walletPoints,
        walletValueMinor: walletValueMinor,
        walletRateVersion: walletRateVersion,
      );
}

extension _FirstOrNullExtension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    if (iterator.moveNext()) return iterator.current;
    return null;
  }
}
