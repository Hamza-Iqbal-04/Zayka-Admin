import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import 'pos_models.dart';
import 'pos_order_lifecycle.dart';

List<String> _stringList(dynamic value) =>
    PosFirestoreMutationService._stringList(value);

List<String> _normalizeIds(Iterable<String> ids) =>
    PosFirestoreMutationService._normalizeIds(ids);

class PosSubmitResult {
  final String orderId;
  final List<String> orderIds;
  final List<String> keepOpenOrderIds;
  final bool offlineQueued;
  final bool appended;
  final bool alreadyHandled;

  const PosSubmitResult({
    required this.orderId,
    required this.orderIds,
    this.keepOpenOrderIds = const <String>[],
    this.offlineQueued = false,
    this.appended = false,
    this.alreadyHandled = false,
  });

  Map<String, dynamic> toMap() => {
        'orderId': orderId,
        'orderIds': orderIds,
        'keepOpenOrderIds': keepOpenOrderIds,
        'offlineQueued': offlineQueued,
        'appended': appended,
        'alreadyHandled': alreadyHandled,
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

class PosFirestoreMutationService {
  PosFirestoreMutationService({
    FirebaseFirestore? firestore,
  }) : _db = firestore ?? FirebaseFirestore.instance;

  static final PosFirestoreMutationService instance =
      PosFirestoreMutationService();

  static const String operationsCollection = 'pos_client_operations';
  static const String auditCollection = 'pos_audit_events';
  static const String forceClearAttemptsCollection =
      'pos_force_clear_pin_attempts';
  static const Duration writeTimeout = Duration(seconds: 30);
  static const double _currencyEpsilon = 0.01;

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _orders =>
      _db.collection(AppConstants.collectionOrders);

  CollectionReference<Map<String, dynamic>> get _operations =>
      _db.collection(operationsCollection);

  Future<PosSubmitResult> submitOrder({
    required Map<String, dynamic> orderData,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
    List<String> existingOrderIds = const <String>[],
    String? newOrderId,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanOperationId = _operationDocId(operationId);
    if (cleanBranchId.isEmpty) {
      throw StateError('Select a branch before submitting POS orders.');
    }
    if (cleanOperationId.isEmpty) {
      throw StateError('POS operation id is required.');
    }

    final online = await _hasInternet();
    if (online) {
      try {
        return await _submitOrderOnline(
          orderData: orderData,
          branchId: cleanBranchId,
          operationId: cleanOperationId,
          actor: actor,
          existingOrderIds: existingOrderIds,
          newOrderId: newOrderId,
        ).timeout(writeTimeout);
      } catch (error) {
        if (!_isOfflineLike(error)) rethrow;
        debugPrint('POS submit falling back to offline ledger: $error');
      }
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
    final newOrderRef = newOrderId != null ? _orders.doc(newOrderId) : _orders.doc();
    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(branchId);
    final counterRef =
        _db.collection(AppConstants.collectionOrderCounters).doc(branchId);

    return _db.runTransaction<PosSubmitResult>((tx) async {
      final existingRefs = existingOrderIds
          .map(_cleanId)
          .where((id) => id.isNotEmpty)
          .toSet()
          .map((id) => _orders.doc(id))
          .toList(growable: false);

      final willCreateNew = existingRefs.isEmpty;

      final initialFutures = <Future<dynamic>>[
        tx.get(opRef),
        tx.get(branchRef),
        if (willCreateNew)
          tx.get(counterRef)
        else if (existingRefs.isNotEmpty)
          Future.wait(existingRefs.map((ref) => tx.get(ref))),
      ];

      final initialSnaps = await Future.wait(initialFutures);

      final opSnap = initialSnaps[0] as DocumentSnapshot<Map<String, dynamic>>;
      final prior = _resultFromOperation<PosSubmitResult>(
        opSnap,
        PosSubmitResult.fromMap,
      );
      if (prior != null) return prior;

      final branchSnap =
          initialSnaps[1] as DocumentSnapshot<Map<String, dynamic>>;
      final tableRoot = _tableRootKey(branchSnap.data());

      DocumentSnapshot<Map<String, dynamic>>? appendSnap;
      if (!willCreateNew && initialSnaps.length > 2) {
        final orderSnaps = initialSnaps[2] as List<DocumentSnapshot>;
        for (final snap in orderSnaps) {
          if (!snap.exists) continue;
          final data = snap.data() as Map<String, dynamic>? ?? <String, dynamic>{};
          if (_canAppendToOrder(data, branchId)) {
            appendSnap = snap as DocumentSnapshot<Map<String, dynamic>>;
            break;
          }
        }
      }

      DocumentSnapshot<Map<String, dynamic>>? counterSnap;
      if (appendSnap == null) {
        if (willCreateNew) {
          counterSnap = initialSnaps[2] as DocumentSnapshot<Map<String, dynamic>>;
        } else {
          counterSnap = await tx.get(counterRef);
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

    final String currentStatus = current['status']?.toString() ?? AppConstants.statusPending;
    final bool isPreviousServed = currentStatus == AppConstants.statusServed ||
        currentStatus == AppConstants.statusPrepared ||
        currentStatus == AppConstants.statusPaid ||
        currentStatus == AppConstants.statusCollected ||
        currentStatus == 'ready' ||
        currentStatus == 'completed';

    // Mark previous items as completed if the order has already been served/prepared
    final List<Map<String, dynamic>> updatedCurrentItems = currentItems.map((item) {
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
    final nextDiscount = _roundMoney(
      _money(current['discount']) + _money(orderData['discount']),
    );
    final nextTotal = _roundMoney(
      _money(current['totalAmount']) + _money(orderData['totalAmount']),
    );
    final nextItemCount = _itemCount(nextItems);

    final int currentAddOnRound = _intValue(current['addOnRound'], fallback: 0);
    final int nextAddOnRound = currentAddOnRound + 1;
    final String nextAddOnRevision = DateTime.now().microsecondsSinceEpoch.toString();
    final DateTime nowQatar = TimeUtils.nowQatar();
    final DateTime autoAcceptDeadline = nowQatar.add(const Duration(seconds: 30));

    final completedSync = _syncCompletedLists(nextItems);

    tx.update(orderSnap.reference, {
      'items': nextItems,
      'subtotal': nextSubtotal,
      'discount': nextDiscount,
      'totalAmount': nextTotal,
      'itemCount': nextItemCount,
      
      // Reset status for cooking the new add-on items
      'status': AppConstants.statusPending,
      'orderStatus': PosOrderLifecycle.normalizeOrderStage(AppConstants.statusPending),
      'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionPending,
      'isAutoAccepted': false,
      'autoAcceptDeadline': Timestamp.fromDate(autoAcceptDeadline),
      'pendingAt': FieldValue.serverTimestamp(),
      
      // Remove served / completed markers so KDS treats the order card as active
      'servedAt': FieldValue.delete(),
      'completedAt': FieldValue.delete(),
      
      // Add-on metadata
      'hasActiveAddOns': true,
      'previousItemCount': currentItems.length,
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
    });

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
    final currentCounter =
        _intValue(counterSnap.data()?['counter'], fallback: 0);
    final nextCounter = currentCounter + 1;
    final payload = _canonicalOrderPayload(
      orderData,
      branchId: branchId,
      operationId: operationId,
      actor: actor,
      orderNumber: nextCounter,
      offline: false,
    );

    tx.set(
        counterSnap.reference,
        {
          'counter': nextCounter,
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastUpdatedBy': actor.id,
        },
        SetOptions(merge: true));
    tx.set(orderRef, payload);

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
        orderId: orderRef.id, orderIds: <String>[orderRef.id]);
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
    final orderRef = _orders.doc(orderId);
    final result = PosSubmitResult(
      orderId: orderId,
      orderIds: <String>[orderId],
      offlineQueued: true,
      appended: cleanExisting.isNotEmpty,
    );

    if (cleanExisting.isNotEmpty) {
      Map<String, dynamic> current = {};
      try {
        final snap = await orderRef.get(const GetOptions(source: Source.cache));
        if (snap.exists) {
          current = snap.data() ?? {};
        }
      } catch (e) {
        debugPrint('Offline append: failed to fetch cached order: $e');
      }

      final currentItems = _mapList(current['items']);
      final newItems = _mapList(orderData['items']);
      final DateTime nowQatar = TimeUtils.nowQatar();
      final DateTime autoAcceptDeadline = nowQatar.add(const Duration(seconds: 30));

      if (currentItems.isNotEmpty) {
        final String currentStatus = current['status']?.toString() ?? AppConstants.statusPending;
        final bool isPreviousServed = currentStatus == AppConstants.statusServed ||
            currentStatus == AppConstants.statusPrepared ||
            currentStatus == AppConstants.statusPaid ||
            currentStatus == AppConstants.statusCollected ||
            currentStatus == 'ready' ||
            currentStatus == 'completed';

        final List<Map<String, dynamic>> updatedCurrentItems = currentItems.map((item) {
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
        final nextDiscount = _roundMoney(
          _money(current['discount']) + _money(orderData['discount']),
        );
        final nextTotal = _roundMoney(
          _money(current['totalAmount']) + _money(orderData['totalAmount']),
        );
        final nextItemCount = _itemCount(nextItems);

        final int currentAddOnRound = _intValue(current['addOnRound'], fallback: 0);
        final int nextAddOnRound = currentAddOnRound + 1;
        final String nextAddOnRevision = DateTime.now().microsecondsSinceEpoch.toString();

        final completedSync = _syncCompletedLists(nextItems);

        batch.update(orderRef, {
          'items': nextItems,
          'subtotal': nextSubtotal,
          'discount': nextDiscount,
          'totalAmount': nextTotal,
          'itemCount': nextItemCount,
          'status': AppConstants.statusPending,
          'orderStatus': PosOrderLifecycle.normalizeOrderStage(AppConstants.statusPending),
          'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionPending,
          'isAutoAccepted': false,
          'autoAcceptDeadline': Timestamp.fromDate(autoAcceptDeadline),
          'pendingAt': FieldValue.serverTimestamp(),
          'servedAt': FieldValue.delete(),
          'completedAt': FieldValue.delete(),
          'hasActiveAddOns': true,
          'previousItemCount': currentItems.length,
          'addOnRound': nextAddOnRound,
          'addOnRevision': nextAddOnRevision,
          'completedItems': completedSync['completedItems'],
          'completedItemLineIds': completedSync['completedItemLineIds'],
          'lastUpdated': FieldValue.serverTimestamp(),
          'lastOrderOperationId': operationId,
          'posOperationIds': FieldValue.arrayUnion([operationId]),
          'offlineUpdated': true,
          'offlineSyncStatus': 'pending_upload',
        });
      } else {
        // Fallback if cached document was not found or is empty
        batch.update(orderRef, {
          'items': FieldValue.arrayUnion(newItems),
          'subtotal': FieldValue.increment(_money(orderData['subtotal'])),
          'discount': FieldValue.increment(_money(orderData['discount'])),
          'totalAmount': FieldValue.increment(_money(orderData['totalAmount'])),
          'itemCount': FieldValue.increment(_itemCount(newItems)),
          'status': AppConstants.statusPending,
          'orderStatus': PosOrderLifecycle.normalizeOrderStage(AppConstants.statusPending),
          'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionPending,
          'isAutoAccepted': false,
          'autoAcceptDeadline': Timestamp.fromDate(autoAcceptDeadline),
          'pendingAt': FieldValue.serverTimestamp(),
          'servedAt': FieldValue.delete(),
          'completedAt': FieldValue.delete(),
          'hasActiveAddOns': true,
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
    await batch.commit();
    return result;
  }

  Future<PosPaymentFinalizeResult> finalizePayment({
    required List<String> orderIds,
    required PosPayment payment,
    List<String> keepOpenOrderIds = const <String>[],
    required String operationId,
    required PosMutationActor actor,
    String? paymentMode,
  }) async {
    final cleanOrderIds = _normalizeIds(orderIds);
    final cleanOperationId = _operationDocId(operationId);
    if (cleanOrderIds.isEmpty || cleanOrderIds.length > 20) {
      throw StateError('One to twenty payable order ids are required.');
    }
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
        ).timeout(writeTimeout);
      } catch (error) {
        if (!_isOfflineLike(error)) rethrow;
        debugPrint('POS payment falling back to offline ledger: $error');
      }
    }

    return _finalizePaymentOffline(
      orderIds: cleanOrderIds,
      payment: payment,
      keepOpenOrderIds: keepOpenOrderIds,
      operationId: cleanOperationId,
      actor: actor,
      paymentMode: paymentMode,
    ).timeout(writeTimeout);
  }

  Future<PosPaymentFinalizeResult> _finalizePaymentOnline({
    required List<String> orderIds,
    required PosPayment payment,
    required List<String> keepOpenOrderIds,
    required String operationId,
    required PosMutationActor actor,
    String? paymentMode,
  }) {
    final opRef = _operations.doc(operationId);
    final keepOpen = keepOpenOrderIds.toSet();
    final mode = paymentMode ?? payment.paymentMode;

    return _db.runTransaction<PosPaymentFinalizeResult>((tx) async {
      final orderRefs = orderIds.map((id) => _orders.doc(id)).toList();
      final futures = <Future<DocumentSnapshot>>[
        tx.get(opRef),
        ...orderRefs.map((ref) => tx.get(ref)),
      ];

      final snaps = await Future.wait(futures);

      final opSnap = snaps[0];
      final prior = _resultFromOperation<PosPaymentFinalizeResult>(
        opSnap as DocumentSnapshot<Map<String, dynamic>>,
        PosPaymentFinalizeResult.fromMap,
      );
      if (prior != null) return prior;

      final rows = <_PaymentOrderRow>[];
      final dueAmounts = <double>[];
      final allBranchIds = <String>{};

      for (int i = 0; i < orderIds.length; i++) {
        final orderId = orderIds[i];
        final snap = snaps[i + 1] as DocumentSnapshot<Map<String, dynamic>>;

        if (!snap.exists) {
          throw StateError('Order $orderId was not found.');
        }
        final data = snap.data() ?? <String, dynamic>{};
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
          ),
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
        },
        result: result.toMap(),
      );
      return result;
    }).then((result) async {
      await _reconcileTablesForOrders(orderIds, actor: actor);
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
        ),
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
        },
        result: result.toMap(),
        offlineQueued: true,
      ),
      SetOptions(merge: true),
    );
    await batch.commit();
    return result;
  }

  Future<Map<String, dynamic>> transitionOrder({
    required String orderId,
    required String action,
    required String operationId,
    required PosMutationActor actor,
    String? reason,
    bool isAutoAccepted = false,
    bool requestCancellationOnly = false,
  }) async {
    final cleanOrderId = _cleanId(orderId);
    final cleanOperationId = _operationDocId(operationId);
    if (cleanOrderId.isEmpty) throw StateError('Order id is required.');

    final ref = _orders.doc(cleanOrderId);
    final result = await _db.runTransaction<Map<String, dynamic>>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Order not found.');
      final data = snap.data() ?? <String, dynamic>{};
      final update = _kdsTransitionUpdate(
        data: data,
        action: action,
        actor: actor,
        reason: reason,
        isAutoAccepted: isAutoAccepted,
        requestCancellationOnly: requestCancellationOnly,
      );
      update['lastKdsOperationId'] = cleanOperationId;
      update['lastOrderOperationId'] = cleanOperationId;
      update['posOperationIds'] = FieldValue.arrayUnion([cleanOperationId]);
      tx.update(ref, update);
      _writeOperation(
        tx,
        _operations.doc(cleanOperationId),
        type: 'kds_transition',
        status: 'synced',
        branchIds: _orderBranchIds(data),
        orderIds: <String>[cleanOrderId],
        actor: actor,
        payload: {
          'action': action,
          if (reason != null) 'reason': reason,
          'isAutoAccepted': isAutoAccepted,
          'requestCancellationOnly': requestCancellationOnly,
        },
        result: {'message': _kdsMessage(action, requestCancellationOnly)},
      );
      return {
        'message': _kdsMessage(action, requestCancellationOnly),
        'data': data,
        'updatedStatus': update['status'],
      };
    }).timeout(writeTimeout);

    try {
      final data = result['data'] as Map<String, dynamic>?;
      if (data != null) {
        final orderType = data['Order_type']?.toString() ?? data['orderType']?.toString() ?? '';
        final isDineIn = orderType == PosOrderType.dineIn.firestoreValue;
        final branchIds = _orderBranchIds(data);
        final branchId = branchIds.isNotEmpty ? branchIds.first : '';
        final tableId = data['tableId']?.toString().trim() ?? '';
        if (isDineIn && branchId.isNotEmpty && tableId.isNotEmpty) {
          final updatedStatus = result['updatedStatus']?.toString() ?? '';
          final isClosed = updatedStatus == AppConstants.statusCancelled ||
              updatedStatus == AppConstants.statusPaid ||
              updatedStatus == 'completed';
          if (isClosed) {
            await reconcileTable(
              branchId: branchId,
              tableId: tableId,
              tableName: data['tableName']?.toString() ?? data['tableNumber']?.toString(),
              actor: actor,
              reason: 'kds_transition_$action',
            );
          }
        }
      }
    } catch (e) {
      debugPrint('KDS: Table reconcile skipped after transition: $e');
    }

    return {'message': result['message']};
  }

  Future<void> updateKdsItemStatus({
    required String orderId,
    required int itemIndex,
    String? lineId,
    required bool completed,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final ref = _orders.doc(_cleanId(orderId));
    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Order not found.');
      final data = snap.data() ?? <String, dynamic>{};
      final items = _mapList(data['items']);
      if (itemIndex < 0 || itemIndex >= items.length) {
        throw StateError('That item was already removed. Refresh KDS.');
      }
      if (lineId != null &&
          lineId.trim().isNotEmpty &&
          (items[itemIndex]['lineId']?.toString() ?? '') != lineId.trim()) {
        throw StateError('This item changed on another device. Refresh KDS.');
      }
      items[itemIndex] = {
        ...items[itemIndex],
        'kdsCompleted': completed,
        'completed': completed,
        'kdsCompletedAt': completed ? Timestamp.fromDate(DateTime.now()) : null,
        'kdsCompletedBy': completed ? actor.id : null,
      };

      final completedSync = _syncCompletedLists(items);

      tx.update(ref, {
        'items': items,
        'completedItems': completedSync['completedItems'],
        'completedItemLineIds': completedSync['completedItemLineIds'],
        'lastUpdated': FieldValue.serverTimestamp(),
        'lastKdsItemOperationId': operationId,
        'lastOrderOperationId': operationId,
      });
      _writeOperation(
        tx,
        _operations.doc(_operationDocId(operationId)),
        type: 'kds_item_status',
        status: 'synced',
        branchIds: _orderBranchIds(data),
        orderIds: <String>[orderId],
        actor: actor,
        payload: {
          'itemIndex': itemIndex,
          if (lineId != null) 'lineId': lineId,
          'completed': completed,
        },
        result: {'updated': true},
      );
    }).timeout(writeTimeout);
  }

  Future<Map<String, dynamic>> removeOrderItem({
    required String orderId,
    required int itemIndex,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final ref = _orders.doc(_cleanId(orderId));
    return _db.runTransaction<Map<String, dynamic>>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Order not found.');
      final data = snap.data() ?? <String, dynamic>{};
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
      final totals = _totalsFromItems(items);
      final completedSync = _syncCompletedLists(items);

      tx.update(ref, {
        'items': items,
        ...totals,
        'completedItems': completedSync['completedItems'],
        'completedItemLineIds': completedSync['completedItemLineIds'],
        'lastUpdated': FieldValue.serverTimestamp(),
        'lastItemRemovalOperationId': operationId,
        'lastOrderOperationId': operationId,
        'posItemRemovalOperationIds': FieldValue.arrayUnion([operationId]),
      });
      final result = {
        'removed': true,
        'removedItem': _safePayload(removed),
        'currentTableOrderId': orderId,
      };
      _writeOperation(
        tx,
        _operations.doc(_operationDocId(operationId)),
        type: 'order_item_remove',
        status: 'synced',
        branchIds: _orderBranchIds(data),
        orderIds: <String>[orderId],
        actor: actor,
        payload: {'itemIndex': itemIndex},
        result: result,
      );
      return result;
    }).timeout(writeTimeout);
  }

  Future<void> reconcileTable({
    required String branchId,
    required String tableId,
    required PosMutationActor actor,
    String? operationId,
    String? tableName,
    String reason = 'pos_client_reconcile',
  }) async {
    final cleanOperationId = _operationDocId(operationId ??
        'table_reconcile_${branchId}_${tableId}_${DateTime.now().microsecondsSinceEpoch}');
    final active = await _fetchActiveTableOrders(
      branchId: branchId,
      tableId: tableId,
      tableName: tableName,
    );
    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(branchId);
    final batch = _db.batch();
    if (active.isEmpty) {
      batch.update(
          branchRef,
          _tableDirtyUpdate(
            tableRoot: 'Tables',
            tableId: tableId,
            actor: actor,
            operationId: cleanOperationId,
            reason: reason,
          ));
    } else {
      final currentId = active.first.id;
      batch.update(branchRef, {
        'Tables.$tableId.status': 'occupied',
        'Tables.$tableId.occupiedSource': 'pos_order',
        'Tables.$tableId.currentOrderId': currentId,
        'Tables.$tableId.activeOrderIds': active.map((doc) => doc.id).toList(),
        'Tables.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
        'Tables.$tableId.lastTableReconcileReason': reason,
        'Tables.$tableId.lastTableReconciledBy': actor.id,
        'lastPosTableOperationId': cleanOperationId,
      });
    }
    batch.set(
      _operations.doc(cleanOperationId),
      _operationPayload(
        operationId: cleanOperationId,
        type: 'table_reconcile',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: active.map((doc) => doc.id).toList(growable: false),
        actor: actor,
        payload: {
          'tableId': tableId,
          if (tableName != null) 'tableName': tableName,
          'reason': reason,
        },
        result: {'activeOrders': active.length},
      ),
      SetOptions(merge: true),
    );
    await batch.commit().timeout(writeTimeout);
  }

  Future<Map<String, dynamic>> seatTable({
    required String branchId,
    required String tableId,
    required String tableName,
    required int guestCount,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final cleanBranchId = _cleanId(branchId);
    final cleanTableId = _cleanId(tableId);
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) {
      throw StateError('Select a branch and table before seating guests.');
    }
    final holdId = _operationDocId(operationId);
    final expiresAt = Timestamp.fromDate(
        TimeUtils.nowQatar().add(const Duration(minutes: 15)));
    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(cleanBranchId);
    final batch = _db.batch();
    batch.update(branchRef, {
      'Tables.$cleanTableId.status': 'occupied',
      'Tables.$cleanTableId.occupiedSource': 'seating_hold',
      'Tables.$cleanTableId.seatingHoldId': holdId,
      'Tables.$cleanTableId.seatingHoldBy': actor.id,
      'Tables.$cleanTableId.seatingHoldByUid': actor.uid,
      'Tables.$cleanTableId.seatingHoldAt': FieldValue.serverTimestamp(),
      'Tables.$cleanTableId.seatingHoldExpiresAt': expiresAt,
      'Tables.$cleanTableId.guestCount': guestCount.clamp(1, 999).toInt(),
      'Tables.$cleanTableId.tableName': tableName,
      'lastPosTableOperationId': holdId,
    });
    batch.set(
      _operations.doc(holdId),
      _operationPayload(
        operationId: holdId,
        type: 'table_seat',
        status: 'synced',
        branchIds: <String>[cleanBranchId],
        orderIds: const <String>[],
        actor: actor,
        payload: {
          'tableId': cleanTableId,
          'tableName': tableName,
          'guestCount': guestCount,
        },
        result: {
          'seatingHoldId': holdId,
          'seatingHoldExpiresAt': expiresAt.millisecondsSinceEpoch,
          'tableName': tableName,
        },
      ),
      SetOptions(merge: true),
    );
    await batch.commit().timeout(writeTimeout);
    return {
      'seatingHoldId': holdId,
      'seatingHoldExpiresAt': expiresAt.millisecondsSinceEpoch,
      'tableName': tableName,
    };
  }

  Future<void> markTableClean({
    required String branchId,
    required String tableId,
    required PosMutationActor actor,
    String? operationId,
  }) async {
    final cleanOperationId = _operationDocId(operationId ??
        'table_clean_${branchId}_${tableId}_${DateTime.now().microsecondsSinceEpoch}');
    final active = await _fetchActiveTableOrders(
      branchId: branchId,
      tableId: tableId,
    );
    if (active.isNotEmpty) {
      throw StateError(
        'This table still has active tickets. Serve or close them before marking it clean.',
      );
    }
    final batch = _db.batch();
    batch.update(_db.collection(AppConstants.collectionBranch).doc(branchId), {
      'Tables.$tableId.status': 'available',
      'Tables.$tableId.occupiedSource': FieldValue.delete(),
      'Tables.$tableId.currentOrderId': FieldValue.delete(),
      'Tables.$tableId.activeOrderIds': <String>[],
      'Tables.$tableId.dirtyAt': FieldValue.delete(),
      'Tables.$tableId.cleanedAt': FieldValue.serverTimestamp(),
      'Tables.$tableId.cleanedBy': actor.id,
      'lastPosTableOperationId': cleanOperationId,
    });
    batch.set(
      _operations.doc(cleanOperationId),
      _operationPayload(
        operationId: cleanOperationId,
        type: 'table_mark_clean',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: const <String>[],
        actor: actor,
        payload: {'tableId': tableId},
        result: {'cleaned': true},
      ),
      SetOptions(merge: true),
    );
    await batch.commit().timeout(writeTimeout);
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
    final sourceOrders = await _fetchActiveTableOrders(
      branchId: branchId,
      tableId: sourceTableId,
      tableName: sourceTableName,
    );
    if (sourceOrders.isEmpty) {
      throw StateError('No active orders found on the source table.');
    }
    final batch = _db.batch();
    for (final order in sourceOrders) {
      batch.update(order.reference, {
        'tableId': targetTableId,
        'tableName': targetTableName,
        'tableNumber': targetTableName,
        'lastUpdated': FieldValue.serverTimestamp(),
        'lastTableTransferOperationId': operationId,
      });
    }
    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(branchId);
    batch.update(branchRef, {
      'Tables.$sourceTableId.status': 'dirty',
      'Tables.$sourceTableId.currentOrderId': FieldValue.delete(),
      'Tables.$sourceTableId.activeOrderIds': <String>[],
      'Tables.$sourceTableId.dirtyAt': FieldValue.serverTimestamp(),
      'Tables.$sourceTableId.lastTableReconcileReason': 'table_transfer_source',
      'Tables.$targetTableId.status': 'occupied',
      'Tables.$targetTableId.occupiedSource': 'pos_order',
      'Tables.$targetTableId.currentOrderId': sourceOrders.first.id,
      'Tables.$targetTableId.activeOrderIds':
          sourceOrders.map((doc) => doc.id).toList(),
      'Tables.$targetTableId.lastTableReconciledAt':
          FieldValue.serverTimestamp(),
      'Tables.$targetTableId.lastTableReconcileReason': 'table_transfer_target',
      'Tables.$targetTableId.lastTableReconciledBy': actor.id,
      'lastPosTableOperationId': _operationDocId(operationId),
    });
    batch.set(
      _operations.doc(_operationDocId(operationId)),
      _operationPayload(
        operationId: operationId,
        type: 'table_transfer',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: sourceOrders.map((doc) => doc.id).toList(),
        actor: actor,
        payload: {
          'sourceTableId': sourceTableId,
          'targetTableId': targetTableId,
        },
        result: {'transferredOrders': sourceOrders.length},
      ),
      SetOptions(merge: true),
    );
    await batch.commit().timeout(writeTimeout);
    return {'transferredOrders': sourceOrders.length};
  }

  Future<Map<String, int>> forceClearTable({
    required String branchId,
    required String tableId,
    String? tableName,
    required String reason,
    required String managerPin,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    if (!actor.isManager && !actor.isSuperAdmin) {
      throw StateError('Only managers and admins can force clear tables.');
    }
    if (!RegExp(r'^\d{4,8}$').hasMatch(managerPin.trim())) {
      throw StateError('Enter the 4-8 digit Force Clear PIN.');
    }

    final orders = await _fetchTableOrderCandidates(
      branchId: branchId,
      tableId: tableId,
      tableName: tableName,
    );
    final batch = _db.batch();
    var paidCompleted = 0;
    var unpaidCancelled = 0;
    for (final doc in orders) {
      final data = doc.data();
      if (data['forceCleared'] == true || data['tableForceCleared'] == true) {
        continue;
      }
      final paid = PosOrderLifecycle.isPaymentCaptured(data);
      final update = <String, dynamic>{
        'forceCleared': true,
        'tableForceCleared': true,
        'forceClearedAt': FieldValue.serverTimestamp(),
        'forceClearedBy': actor.id,
        'forceClearedReason': reason,
        'lastUpdated': FieldValue.serverTimestamp(),
        'lastForceClearOperationId': operationId,
      };
      if (paid) {
        update.addAll({
          'status': PosOrderLifecycle.terminalStatusForOrderType(
            data['Order_type']?.toString() ??
                data['orderType']?.toString() ??
                '',
          ),
          'orderStatus': PosOrderLifecycle.stageCompleted,
          'completedAt': FieldValue.serverTimestamp(),
        });
        paidCompleted++;
      } else {
        update.addAll({
          'status': AppConstants.statusCancelled,
          'orderStatus': PosOrderLifecycle.stageCancelled,
          'cancellationReason': reason,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': actor.id,
        });
        unpaidCancelled++;
      }
      batch.update(doc.reference, update);
    }
    batch.update(
      _db.collection(AppConstants.collectionBranch).doc(branchId),
      {
        'Tables.$tableId.status': 'dirty',
        'Tables.$tableId.occupiedSource': FieldValue.delete(),
        'Tables.$tableId.currentOrderId': FieldValue.delete(),
        'Tables.$tableId.activeOrderIds': <String>[],
        'Tables.$tableId.forceClearedAt': FieldValue.serverTimestamp(),
        'Tables.$tableId.forceClearedBy': actor.id,
        'Tables.$tableId.forceClearReason': reason,
        'Tables.$tableId.dirtyAt': FieldValue.serverTimestamp(),
        'lastPosTableOperationId': _operationDocId(operationId),
      },
    );
    batch.set(
      _operations.doc(_operationDocId(operationId)),
      _operationPayload(
        operationId: operationId,
        type: 'table_force_clear',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: orders.map((doc) => doc.id).toList(),
        actor: actor,
        payload: {
          'tableId': tableId,
          if (tableName != null) 'tableName': tableName,
          'reason': reason,
          'managerPinProvided': true,
          'pinVerifiedBy': 'client_role_gate',
        },
        result: {
          'ordersClosed': paidCompleted + unpaidCancelled,
          'paidOrdersCompleted': paidCompleted,
          'unpaidOrdersCancelled': unpaidCancelled,
          'qrSessionsClosed': 0,
          'serviceRequestsResolved': 0,
        },
      ),
      SetOptions(merge: true),
    );
    await batch.commit().timeout(writeTimeout);
    return {
      'ordersClosed': paidCompleted + unpaidCancelled,
      'paidOrdersCompleted': paidCompleted,
      'unpaidOrdersCancelled': unpaidCancelled,
      'qrSessionsClosed': 0,
      'serviceRequestsResolved': 0,
    };
  }

  Future<void> setForceClearPin({
    required String branchId,
    required String pin,
    required PosMutationActor actor,
  }) async {
    if (!actor.isManager && !actor.isSuperAdmin) {
      throw StateError('Only managers and admins can set the Force Clear PIN.');
    }
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin.trim())) {
      throw StateError('Force Clear PIN must be 4-8 digits.');
    }
    await _db.collection(AppConstants.collectionBranch).doc(branchId).set({
      'posForceClearPinClientManaged': true,
      'posForceClearPinUpdatedAt': FieldValue.serverTimestamp(),
      'posForceClearPinUpdatedBy': actor.id,
      'posForceClearPinLength': pin.trim().length,
    }, SetOptions(merge: true));
  }

  Future<Map<String, dynamic>> openRegister({
    required String branchId,
    required String openedBy,
    required double openingBalance,
    String? notes,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    if (branchId.trim().isEmpty) throw StateError('Branch ID is required.');
    if (openedBy.trim().isEmpty) {
      throw StateError('Cashier identity is required to open a register.');
    }
    if (openingBalance < 0) {
      throw StateError('Opening balance cannot be negative.');
    }
    final today = _todayString();
    final sessionId = '${_operationDocId(branchId)}_$today';
    final sessionRef = _db.collection('pos_registers').doc(sessionId);
    final opRef = _operations.doc(_operationDocId(operationId));

    final online = await _hasInternet();
    if (!online) {
      final payload = _registerOpenPayload(
        id: sessionId,
        branchId: branchId,
        openedBy: openedBy,
        openingBalance: openingBalance,
        notes: notes,
        operationId: operationId,
        offline: true,
      );
      final batch = _db.batch();
      batch.set(sessionRef, payload, SetOptions(merge: true));
      batch.set(
        opRef,
        _operationPayload(
          operationId: operationId,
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

    return _db.runTransaction<Map<String, dynamic>>((tx) async {
      final snap = await tx.get(sessionRef);
      if (snap.exists && snap.data()?['closedAt'] == null) {
        throw StateError('A register is already open for this branch today.');
      }
      final payload = _registerOpenPayload(
        id: sessionId,
        branchId: branchId,
        openedBy: openedBy,
        openingBalance: openingBalance,
        notes: notes,
        operationId: operationId,
        offline: false,
      );
      tx.set(sessionRef, payload, SetOptions(merge: true));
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
      );
      return {'id': sessionId, ...payload};
    }).timeout(writeTimeout);
  }

  Future<void> closeRegister({
    required String sessionId,
    required double closingBalance,
    required double expectedBalance,
    required String closedBy,
    String? notes,
    required Map<String, dynamic> metrics,
    bool isForceClosed = false,
    String? overriddenBy,
    int activeOrdersAtClose = 0,
    int sessionDurationMinutes = 0,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final ref = _db.collection('pos_registers').doc(sessionId);
    final opRef = _operations.doc(_operationDocId(operationId));
    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw StateError('Register session not found.');
      final data = snap.data() ?? <String, dynamic>{};
      if (data['closedAt'] != null) {
        throw StateError('This register was already closed. Refresh POS.');
      }
      final branchIds = _stringList(data['branchIds']);
      final update = {
        'closedAt': FieldValue.serverTimestamp(),
        'closingBalance': _roundMoney(closingBalance),
        'expectedBalance': _roundMoney(expectedBalance),
        'variance': _roundMoney(closingBalance - expectedBalance),
        'closedBy': closedBy,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'isForceClosed': isForceClosed,
        if (overriddenBy != null && overriddenBy.trim().isNotEmpty)
          'overriddenBy': overriddenBy.trim(),
        'activeOrdersAtClose': activeOrdersAtClose,
        'sessionDurationMinutes': sessionDurationMinutes,
        ...metrics,
        'lastRegisterOperationId': _operationDocId(operationId),
        'offlineUpdated': false,
        'offlineSyncStatus': 'synced',
      };
      tx.update(ref, update);
      _writeOperation(
        tx,
        opRef,
        type: 'register_close',
        status: 'synced',
        branchIds: branchIds,
        orderIds: const <String>[],
        actor: actor,
        payload: update,
        result: {'sessionId': sessionId},
      );
    }).timeout(writeTimeout);
  }

  Future<void> forceCloseRegister({
    required String sessionId,
    required String branchId,
    required String operationId,
    required PosMutationActor actor,
  }) async {
    final opRef = _operations.doc(_operationDocId(operationId));
    final update = {
      'closedAt': FieldValue.serverTimestamp(),
      'closedBy': actor.id,
      'isForceClosed': true,
      'overriddenBy': actor.id,
      'forceClosedReason': 'stale_register_repair',
      'lastRegisterOperationId': _operationDocId(operationId),
      'offlineUpdated': false,
      'offlineSyncStatus': 'synced',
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
        operationId: operationId,
        type: 'register_force_close',
        status: 'synced',
        branchIds: <String>[branchId],
        orderIds: const <String>[],
        actor: actor,
        payload: {'sessionId': sessionId},
        result: {'sessionId': sessionId},
      ),
      SetOptions(merge: true),
    );
    await batch.commit();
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
    if ((payment.appliedAmount - totalDue).abs() > _currencyEpsilon) {
      throw StateError(
        'Collected payment does not match the current bill total.',
      );
    }
    if (dues.isEmpty) return const <PosPayment>[];
    if (dues.length == 1) return <PosPayment>[payment];

    final sourceParts =
        payment.splits.isNotEmpty ? payment.splits : <PosPayment>[payment];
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
      while (remainingApplied > _currencyEpsilon &&
          currentOrderIndex < remainingDues.length) {
        final due = remainingDues[currentOrderIndex];
        if (due <= _currencyEpsilon) {
          currentOrderIndex++;
          continue;
        }
        final applied =
            _roundMoney(remainingApplied < due ? remainingApplied : due);
        allocations[currentOrderIndex].add(_PaymentSlice(
          method: part.method,
          label: part.label,
          amount: applied,
          change: 0,
          appliedAmount: applied,
          timestamp: part.timestamp,
        ));
        remainingDues[currentOrderIndex] = _roundMoney(due - applied);
        remainingApplied = _roundMoney(remainingApplied - applied);
        lastForPart = currentOrderIndex;
        lastTouchedIndex = currentOrderIndex;
        if (remainingDues[currentOrderIndex] <= _currencyEpsilon) {
          currentOrderIndex++;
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

    if (remainingDues.any((amount) => amount > _currencyEpsilon)) {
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
  }) {
    final now = Timestamp.fromDate(DateTime.now());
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
      'createdAt': FieldValue.serverTimestamp(),
      'clientCreatedAt': now,
      'updatedAt': FieldValue.serverTimestamp(),
    };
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
    payload.addAll({
      'branchIds': <String>[branchId],
      'branchId': branchId,
      'source': AppConstants.orderSourcePos,
      'orderSource': AppConstants.orderSourcePos,
      'posOrder': true,
      'items': items,
      ..._totalsFromItems(
        items,
        discountPercent: _money(payload['discountPercent']),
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
    });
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
  }) {
    final parts = payment.toPaymentPartMaps();
    final methods = parts
        .map((part) => part['method']?.toString().trim().toLowerCase() ?? '')
        .where((method) => method.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final existingPaid = PosOrderLifecycle.paidAmountFromData(data);
    final nextPaid = _roundMoney(existingPaid + payment.appliedAmount);
    final update = <String, dynamic>{
      'paymentMethod': payment.isSplit || methods.length > 1
          ? 'split'
          : (methods.firstOrNull ?? 'cash'),
      'paymentMode': paymentMode,
      'paymentMethods': methods.isEmpty ? <String>['cash'] : methods,
      'paymentAmount': _roundMoney(payment.amount),
      'paymentAppliedAmount': _roundMoney(payment.appliedAmount),
      'paymentChange': _roundMoney(payment.change),
      'paidAmount': nextPaid,
      'amountPaid': nextPaid,
      'collectedAmount': nextPaid,
      'receivedAmount': nextPaid,
      'payments': _paymentRecords(payment, paymentMode),
      'isPaid': true,
      'paymentStatus': PosOrderLifecycle.paymentPaid,
      'paidAt': FieldValue.serverTimestamp(),
      'timestamps.paid': FieldValue.serverTimestamp(),
      'paymentFinalizedAt': FieldValue.serverTimestamp(),
      'paymentFinalizedBy': actor.id,
      'paymentFinalizedByUid': actor.uid,
      'lastPaymentOperationId': operationId,
      'paymentOperationIds': FieldValue.arrayUnion([operationId]),
      'lastUpdated': FieldValue.serverTimestamp(),
      'offlineUpdated': offline,
      'offlineSyncStatus': offline ? 'pending_upload' : 'synced',
      'inventoryDeductionStatus': data['inventoryDeductionStatus'] ?? 'pending',
    };
    if (shouldFinalize) {
      final terminal = PosOrderLifecycle.terminalStatusForOrderType(
        data['Order_type']?.toString() ?? data['orderType']?.toString() ?? '',
      );
      update.addAll({
        'status': terminal,
        'orderStatus': PosOrderLifecycle.stageCompleted,
        'completedAt': FieldValue.serverTimestamp(),
        'timestamps.$terminal': FieldValue.serverTimestamp(),
      });
    }
    return update;
  }

  static List<Map<String, dynamic>> _paymentRecords(
    PosPayment payment,
    String mode,
  ) {
    final parts = payment.toPaymentPartMaps();
    final records = parts.map((part) {
      final timestampMs = _intValue(
        part['timestampMs'],
        fallback: DateTime.now().millisecondsSinceEpoch,
      );
      return {
        'method': part['method'] ?? 'cash',
        if (part['label'] != null) 'label': part['label'],
        'amount': _money(part['amount']),
        'change': _money(part['change']),
        'appliedAmount': _money(part['appliedAmount']),
        'paymentMode': mode,
        'recordedAt': Timestamp.fromMillisecondsSinceEpoch(timestampMs),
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
      case '__kds_reject_pending__':
      case '__kds_cancel_order__':
      case '__kds_approve_cancellation__':
        return {
          'status': AppConstants.statusCancelled,
          'orderStatus': PosOrderLifecycle.stageCancelled,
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
          'cancelledFromKitchen': action == '__kds_reject_pending__',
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
        final normalized = AppConstants.normalizeStatus(action);
        final update = <String, dynamic>{
          'status': normalized,
          'orderStatus': PosOrderLifecycle.normalizeOrderStage(normalized),
          'lastUpdated': now,
          'timestamps.$normalized': now,
        };
        if (normalized == AppConstants.statusPreparing) {
          update['kitchenDecisionStatus'] = isAutoAccepted
              ? PosOrderLifecycle.kitchenDecisionAutoAccepted
              : PosOrderLifecycle.kitchenDecisionAccepted;
          update['acceptedAt'] = now;
          update['acceptedBy'] = actor.id;
          update['isAutoAccepted'] = isAutoAccepted;

          // Check if this transition is a RECALL (i.e. moving back from served/prepared/ready/completed status)
          final prevStatus = data['status']?.toString();
          final isRecall = prevStatus == AppConstants.statusPrepared ||
              prevStatus == AppConstants.statusServed ||
              prevStatus == AppConstants.statusPaid ||
              prevStatus == AppConstants.statusCollected ||
              prevStatus == 'ready' ||
              prevStatus == 'completed';

          if (isRecall) {
            final items = _mapList(data['items']);
            final resetItems = items.map((item) {
              return {
                ...item,
                'kdsCompleted': false,
                'completed': false,
                'kdsCompletedAt': FieldValue.delete(),
                'kdsCompletedBy': FieldValue.delete(),
              };
            }).toList();
            update['items'] = resetItems;
            update['completedItems'] = <int>[];
            update['completedItemLineIds'] = <String>[];
          }
        }
        if (normalized == AppConstants.statusServed) {
          update['servedAt'] = now;
          if (PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
            data,
            normalized,
          )) {
            update['status'] = AppConstants.statusPaid;
            update['orderStatus'] = PosOrderLifecycle.stageCompleted;
            update['completedAt'] = now;
          }
        }
        if (normalized == AppConstants.statusPrepared ||
            normalized == AppConstants.statusServed ||
            normalized == AppConstants.statusPaid ||
            normalized == AppConstants.statusCollected) {
          update['hasActiveAddOns'] = false;
        }
        return update;
    }
  }

  static String _kdsMessage(String action, bool requestOnly) {
    if (requestOnly) return 'Cancellation request sent for manager approval.';
    switch (action) {
      case '__kds_reject_pending__':
      case '__kds_cancel_order__':
      case '__kds_approve_cancellation__':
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
      ),
      SetOptions(merge: true),
    );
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
    if (!AppConstants.isDineInOrder(
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
    )) {
      return;
    }
    final tableId = data['tableId']?.toString().trim() ?? '';
    if (tableId.isEmpty) return;
    final tableName = data['tableName']?.toString() ??
        data['tableNumber']?.toString() ??
        tableId;
    tx.update(branchRef, {
      '$tableRoot.$tableId.status': 'occupied',
      '$tableRoot.$tableId.occupiedSource': 'pos_order',
      '$tableRoot.$tableId.currentOrderId': orderId,
      '$tableRoot.$tableId.activeOrderIds': FieldValue.arrayUnion([orderId]),
      '$tableRoot.$tableId.tableName': tableName,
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
          'activeOrderIds': <String>[orderId],
          'tableName': tableName,
          'lastTableReconcileReason': reason,
          'lastTableReconciledBy': actor.id,
          'offlineUpdated': true,
        }
      }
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
        final branchIds = _orderBranchIds(data);
        final branchId = branchIds.isNotEmpty ? branchIds.first : '';
        final tableId = data['tableId']?.toString().trim() ?? '';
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
      } catch (error) {
        debugPrint('POS table reconcile skipped after payment: $error');
      }
    }
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchActiveTableOrders({
    required String branchId,
    required String tableId,
    String? tableName,
  }) async {
    final snap = await _orders
        .where('branchIds', arrayContains: branchId)
        .where('Order_type', isEqualTo: AppConstants.orderTypeDineIn)
        .where('tableId', isEqualTo: tableId)
        .limit(100)
        .get();
    final docs = snap.docs.where((doc) {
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
      _fetchTableOrderCandidates({
    required String branchId,
    required String tableId,
    String? tableName,
  }) async {
    final found = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    Future<void> collect(String field, String? value) async {
      final clean = value?.trim();
      if (clean == null || clean.isEmpty) return;
      final snap = await _orders
          .where('branchIds', arrayContains: branchId)
          .where(field, isEqualTo: clean)
          .limit(100)
          .get();
      for (final doc in snap.docs) {
        found[doc.id] = doc;
      }
    }

    await collect('tableId', tableId);
    await collect('tableName', tableName);
    await collect('tableNumber', tableName);
    return found.values.toList(growable: false);
  }

  static Map<String, dynamic> _tableDirtyUpdate({
    required String tableRoot,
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
      '$tableRoot.$tableId.currentOrderId': FieldValue.delete(),
      '$tableRoot.$tableId.activeOrderIds': <String>[],
      '$tableRoot.$tableId.dirtyAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconcileReason': reason,
      '$tableRoot.$tableId.lastTableReconciledBy': actor.id,
    };
  }

  static Map<String, dynamic> _registerOpenPayload({
    required String id,
    required String branchId,
    required String openedBy,
    required double openingBalance,
    String? notes,
    required String operationId,
    required bool offline,
  }) {
    final now = Timestamp.fromDate(TimeUtils.nowQatar());
    return {
      'branchIds': <String>[branchId],
      'branchId': branchId,
      'date': _todayString(),
      'openedBy': openedBy,
      'openingBalance': _roundMoney(openingBalance),
      'openedAt': offline ? now : FieldValue.serverTimestamp(),
      'lastRegisterOperationId': _operationDocId(operationId),
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      'closedAt': null,
      'offlineUpdated': offline,
      'offlineSyncStatus': offline ? 'pending_upload' : 'synced',
    };
  }

  static Map<String, dynamic> _totalsFromItems(
    List<Map<String, dynamic>> items, {
    double discountPercent = 0,
  }) {
    final subtotal = _roundMoney(items.fold<double>(0, (runningTotal, item) {
      return runningTotal +
          _money(item['price']) * _intValue(item['quantity'], fallback: 1);
    }));
    final discount = _roundMoney(subtotal * (discountPercent / 100));
    return {
      'subtotal': subtotal,
      'discount': discount,
      'discountPercent': discountPercent,
      'totalAmount':
          _roundMoney((subtotal - discount).clamp(0, double.infinity)),
      'itemCount': _itemCount(items),
    };
  }

  static Map<String, dynamic> _syncCompletedLists(List<Map<String, dynamic>> items) {
    final completedItemsList = <int>[];
    final completedItemLineIdsList = <String>[];
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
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
    return true;
  }

  static void _assertRecordedTenderOnly(PosPayment payment) {
    final parts =
        payment.splits.isNotEmpty ? payment.splits : <PosPayment>[payment];
    for (final part in parts) {
      final method = part.method.trim().toLowerCase();
      if (!const <String>{'cash', 'card', 'online', 'split'}.contains(method)) {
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
    final text = error.toString().toLowerCase();
    return text.contains('offline') ||
        text.contains('unavailable') ||
        text.contains('deadline-exceeded') ||
        text.contains('network') ||
        error is TimeoutException;
  }

  static List<String> _orderBranchIds(Map<String, dynamic> data) {
    final ids = _stringList(data['branchIds']);
    if (ids.isNotEmpty) return ids;
    final branchId = data['branchId']?.toString().trim() ?? '';
    return branchId.isEmpty ? const <String>[] : <String>[branchId];
  }

  static String _tableRootKey(Map<String, dynamic>? data) {
    if (data != null && data.containsKey('Tables')) return 'Tables';
    if (data != null && data.containsKey('tables')) return 'tables';
    return 'Tables';
  }

  static List<Map<String, dynamic>> _mapList(dynamic value) {
    if (value is! Iterable) return <Map<String, dynamic>>[];
    return value.whereType<Map>().map((entry) {
      return Map<String, dynamic>.from(entry);
    }).toList(growable: false);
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

  static String _todayString() {
    final now = TimeUtils.nowQatar();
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

  const _PaymentSlice({
    required this.method,
    this.label,
    required this.amount,
    required this.change,
    required this.appliedAmount,
    required this.timestamp,
  });

  _PaymentSlice copyWith({
    double? amount,
    double? change,
  }) =>
      _PaymentSlice(
        method: method,
        label: label,
        amount: amount ?? this.amount,
        change: change ?? this.change,
        appliedAmount: appliedAmount,
        timestamp: timestamp,
      );

  PosPayment toPayment() => PosPayment(
        method: method,
        label: label,
        amount: amount,
        change: change,
        appliedAmount: appliedAmount,
        timestamp: timestamp,
      );
}

extension _FirstOrNullExtension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    if (iterator.moveNext()) return iterator.current;
    return null;
  }
}
