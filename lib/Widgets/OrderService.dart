import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import '../main.dart';
import 'TimeUtils.dart';
import '../constants.dart';
import '../utils/security_utils.dart';
import '../services/inventory/inventory_service.dart';
import '../services/pos/pos_models.dart';
import '../services/pos/payment_service.dart';
import '../services/pos/pos_service.dart';
import '../services/orders/order_mutation_service.dart';
import '../Screens/core/ConnectionUtils.dart';

class OrderService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  @Deprecated(
      'Use getOrdersStreamMerged instead. This method returns empty stream.')
  Stream<QuerySnapshot<Map<String, dynamic>>> getOrdersStream({
    required String orderType,
    required String status,
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    return const Stream.empty();
  }

  /// Atomically increments and returns the next daily order number for a given branch.
  /// Designed to be called when orders are created outside of the POS transaction
  /// (e.g., manually via the Admin Dashboard).
  static Future<int> getNextOrderNumber(String branchId) async {
    await ConnectionUtils.requireOnline(action: 'create order numbers');
    final counterRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrderCounters)
        .doc(branchId);

    return FirebaseFirestore.instance.runTransaction((transaction) async {
      final snap = await transaction.get(counterRef);
      final currentOpt = snap.data()?['counter'] as int?;
      final nextOrderNumber = (currentOpt ?? 0) + 1;

      transaction.set(
        counterRef,
        {'counter': nextOrderNumber},
        SetOptions(merge: true),
      );

      return nextOrderNumber;
    });
  }

  /// Returns merged stream of order documents (handles both branchId and branchIds)
  /// Industry Grade: Added [activeOnly] flag to heavily reduce memory usage on POS/KDS devices
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      getOrdersStreamMerged({
    String? orderType, // Nullable to fetch all types if needed (useful for KDS)
    required String status,
    required UserScopeService userScope,
    List<String>? filterBranchIds,
    bool activeOnly = false,
  }) {
    final effectiveBranchIds = filterBranchIds ?? userScope.branchIds;

    if (effectiveBranchIds.isEmpty && !userScope.isSuperAdmin) {
      return Stream.value([]);
    }

    Query<Map<String, dynamic>> arrayQuery =
        _db.collection(AppConstants.collectionOrders);

    if (orderType != null && orderType != 'all') {
      arrayQuery = arrayQuery.where('Order_type', isEqualTo: orderType);
    }

    // Performance Optimization for KDS/POS: Only fetch actively moving tickets
    if (activeOnly) {
      arrayQuery = arrayQuery
          .where('status', whereIn: [
            AppConstants.statusPending,
            AppConstants.statusPreparing,
            AppConstants.statusPrepared,
            AppConstants.statusServed,
            AppConstants.statusNeedsAssignment,
            AppConstants.statusRiderAssigned,
            AppConstants.statusPickedUp,
          ])
          .orderBy('timestamp', descending: false) // Oldest first for KDS
          .limit(1000); // Keep stale/abandoned active orders visible.

      return _mergeBranchScopedQueries(
        arrayQuery,
        userScope,
        filterBranchIds,
        perQueryLimit: 1000,
        sort: (a, b) {
          final aTs = _timestampMillis(a.data()['timestamp']);
          final bTs = _timestampMillis(b.data()['timestamp']);
          return aTs.compareTo(bTs);
        },
      );
    } else {
      // Order screens should only show current day orders by default
      // Handled efficiently by querying the time slice and filtering status locally
      // This also fully encompasses orders placed late (e.g. 11:59PM) or early morning (e.g. 2AM) based on Business Day logic
      final startOfBusinessDay = TimeUtils.getBusinessStartTimestamp();
      final endOfBusinessDay = TimeUtils.getBusinessEndTimestamp();

      arrayQuery = arrayQuery
          .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
          .where('timestamp', isLessThan: endOfBusinessDay)
          .orderBy('timestamp', descending: true)
          .limit(500); // Safety net: cap reads per business day

      return _mergeBranchScopedQueries(
        arrayQuery,
        userScope,
        filterBranchIds,
        perQueryLimit: 500,
        sort: (a, b) {
          final aTs = _timestampMillis(a.data()['timestamp']);
          final bTs = _timestampMillis(b.data()['timestamp']);
          return bTs.compareTo(aTs);
        },
      ).map((docs) {
        if (status != 'all') {
          final normalizedStatus = AppConstants.normalizeStatus(status);
          return docs.where((doc) {
            final docData = doc.data();
            final docStatus = AppConstants.normalizeStatus(
                (docData['status'] ?? '').toString());
            return docStatus == normalizedStatus;
          }).toList();
        }
        return docs;
      });
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> getTodayOrdersStream({
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    final startOfShift = TimeUtils.getBusinessStartTimestamp();
    Query<Map<String, dynamic>> query =
        _db.collection(AppConstants.collectionOrders);
    query = _applyBranchFilter(query, userScope, filterBranchIds);
    return query
        .where('timestamp', isGreaterThanOrEqualTo: startOfShift)
        .orderBy('timestamp', descending: true)
        .limit(
            500) // Safety net: prevent bad timestamps from pulling unbounded docs
        .snapshots();
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      getTodayOrderDocsStream({
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    final startOfShift = TimeUtils.getBusinessStartTimestamp();
    final base = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isGreaterThanOrEqualTo: startOfShift)
        .orderBy('timestamp', descending: true)
        .limit(500);
    return _mergeBranchScopedQueries(
      base,
      userScope,
      filterBranchIds,
      sort: (a, b) {
        final aTs = _timestampMillis(a.data()['timestamp']);
        final bTs = _timestampMillis(b.data()['timestamp']);
        return bTs.compareTo(aTs);
      },
    );
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> getActiveRidersStream({
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    Query<Map<String, dynamic>> query = _db
        .collection(AppConstants.collectionStaff)
        .where('staffType', isEqualTo: 'rider')
        .where('isAvailable', isEqualTo: true);
    query = _applyBranchFilter(query, userScope, filterBranchIds);
    return query.snapshots();
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      getActiveRiderDocsStream({
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    final base = _db
        .collection(AppConstants.collectionStaff)
        .where('staffType', isEqualTo: 'rider')
        .where('isAvailable', isEqualTo: true);
    return _mergeBranchScopedQueries(
      base,
      userScope,
      filterBranchIds,
      sort: (a, b) {
        final an = (a.data()['name'] ?? a.id).toString().toLowerCase();
        final bn = (b.data()['name'] ?? b.id).toString().toLowerCase();
        return an.compareTo(bn);
      },
    );
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> getAvailableMenuItemsStream({
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    Query<Map<String, dynamic>> query =
        _db.collection(AppConstants.collectionMenuItems);
    query = _applyBranchFilter(query, userScope, filterBranchIds);
    return query.where('isAvailable', isEqualTo: true).snapshots();
  }

  static double calculateRevenue(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    double totalRevenue = 0;
    final billableStatuses = {
      AppConstants.statusDelivered,
      'completed',
      AppConstants.statusPaid,
      AppConstants.statusCollected,
    };

    for (var doc in docs) {
      final data = doc.data();
      final status = (data['status'] ?? '').toString().toLowerCase();
      final isExchange = data['isExchange'] == true;

      bool shouldCount = billableStatuses.contains(status);

      if (!shouldCount &&
          isExchange &&
          status == AppConstants.statusPreparing) {
        shouldCount = true;
      }

      if (shouldCount) {
        totalRevenue += (data['totalAmount'] as num? ?? 0).toDouble();
      }
    }
    return totalRevenue;
  }

  Query<Map<String, dynamic>> _applyBranchFilter(
    Query<Map<String, dynamic>> query,
    UserScopeService userScope,
    List<String>? filterBranchIds,
  ) {
    // 1. If explicit filter is selected (e.g. from dropdown)
    if (filterBranchIds != null && filterBranchIds.isNotEmpty) {
      if (filterBranchIds.length == 1) {
        return query.where('branchIds', arrayContains: filterBranchIds.first);
      } else if (filterBranchIds.length <= 10) {
        return query.where('branchIds', arrayContainsAny: filterBranchIds);
      }
      // If more than 10, and user is SuperAdmin, showing all is better than failing
      if (userScope.isSuperAdmin) return query;
      // For non-super admins, we have to limit to 10 due to Firestore restrictions
      return query.where('branchIds',
          arrayContainsAny: filterBranchIds.take(10).toList());
    }

    // 2. No filter selected - use user's scope
    if (userScope.isSuperAdmin) {
      // SuperAdmin sees all by default in global view
      return query;
    }

    if (userScope.branchIds.isNotEmpty) {
      if (userScope.branchIds.length == 1) {
        return query.where('branchIds',
            arrayContains: userScope.branchIds.first);
      } else {
        // Limit to 10 for Firestore compatibility
        return query.where('branchIds',
            arrayContainsAny: userScope.branchIds.take(10).toList());
      }
    }

    return query.where(FieldPath.documentId, isEqualTo: 'force_empty_result');
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _mergeBranchScopedQueries(
    Query<Map<String, dynamic>> baseQuery,
    UserScopeService userScope,
    List<String>? filterBranchIds, {
    int chunkSize = 10,
    int perQueryLimit = 500,
    int Function(
      QueryDocumentSnapshot<Map<String, dynamic>>,
      QueryDocumentSnapshot<Map<String, dynamic>>,
    )? sort,
  }) {
    final queries = _branchScopedQueries(
      baseQuery,
      userScope,
      filterBranchIds,
      chunkSize: chunkSize,
      perQueryLimit: perQueryLimit,
    );
    if (queries.isEmpty) return Stream.value(const []);
    if (queries.length == 1) {
      return queries.first.snapshots().map((snapshot) {
        final docs = List<QueryDocumentSnapshot<Map<String, dynamic>>>.from(
          snapshot.docs,
        );
        if (sort != null) docs.sort(sort);
        return docs;
      });
    }

    final controller =
        StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>>();
    final latest = <int, QuerySnapshot<Map<String, dynamic>>>{};
    final failed = <int>{};
    final subscriptions =
        <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

    void emit() {
      final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      for (final snapshot in latest.values) {
        for (final doc in snapshot.docs) {
          byId[doc.id] = doc;
        }
      }
      final docs = byId.values.toList(growable: false);
      if (sort != null) docs.sort(sort);
      if (!controller.isClosed) controller.add(docs);
    }

    for (var i = 0; i < queries.length; i++) {
      subscriptions.add(
        queries[i].snapshots().listen(
          (snapshot) {
            latest[i] = snapshot;
            failed.remove(i);
            emit();
          },
          onError: (error, stackTrace) {
            failed.add(i);
            debugPrint('OrderService branch stream $i failed: $error');
            if (latest.isNotEmpty) {
              emit();
              return;
            }
            if (!controller.isClosed && failed.length == queries.length) {
              controller.addError(error, stackTrace);
            }
          },
        ),
      );
    }

    controller.onCancel = () async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    };

    return controller.stream;
  }

  List<Query<Map<String, dynamic>>> _branchScopedQueries(
    Query<Map<String, dynamic>> baseQuery,
    UserScopeService userScope,
    List<String>? filterBranchIds, {
    required int chunkSize,
    required int perQueryLimit,
  }) {
    final explicit = _normalizeBranchIds(filterBranchIds ?? const []);
    final userBranches = _normalizeBranchIds(userScope.branchIds);
    final scoped = explicit.isNotEmpty ? explicit : userBranches;

    if (scoped.isEmpty) {
      return userScope.isSuperAdmin
          ? <Query<Map<String, dynamic>>>[baseQuery.limit(perQueryLimit)]
          : const <Query<Map<String, dynamic>>>[];
    }

    final queries = <Query<Map<String, dynamic>>>[];
    for (var i = 0; i < scoped.length; i += chunkSize) {
      final end = i + chunkSize > scoped.length ? scoped.length : i + chunkSize;
      final chunk = scoped.sublist(i, end);
      final query = chunk.length == 1
          ? baseQuery.where('branchIds', arrayContains: chunk.first)
          : baseQuery.where('branchIds', arrayContainsAny: chunk);
      queries.add(query.limit(perQueryLimit));
    }
    return queries;
  }

  List<String> _normalizeBranchIds(Iterable<String> values) {
    return values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
  }

  int _timestampMillis(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return DateTime.tryParse(value?.toString() ?? '')?.millisecondsSinceEpoch ??
        0;
  }

  /// INDUSTRY GRADE FIX: Atomic Exchange Transaction.
  /// Prevents data corruption if a user clicks "Exchange" twice rapidly.
  Future<void> processExchange(
      String orderId, String reason, String adminEmail) async {
    await ConnectionUtils.requireOnline(action: 'process exchanges');
    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    final sanitizedReason = InputSanitizer.sanitizeNotes(reason);
    await OrderMutationService().processExchange(
      orderId: sanitizedOrderId,
      reason: sanitizedReason,
    );
  }

  Future<void> updateOrderStatus(
      BuildContext context, String orderId, String newStatus,
      {String? reason, String? currentUserEmail}) async {
    await ConnectionUtils.requireOnline(action: 'update order status');
    final orderIdError =
        InputValidator.validateDocumentId(orderId, fieldName: 'Order ID');
    if (orderIdError != null) throw Exception('Invalid order ID format');

    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    final sanitizedReason = reason != null && reason.isNotEmpty
        ? InputSanitizer.sanitizeNotes(reason)
        : null;
    final sanitizedEmail = currentUserEmail != null
        ? InputSanitizer.sanitizeEmail(currentUserEmail)
        : 'Admin';

    final orderRef =
        _db.collection(AppConstants.collectionOrders).doc(sanitizedOrderId);
    final beforeSnap = await orderRef.get();
    final beforeData = beforeSnap.data();
    final wasDeducted = beforeData?['inventoryDeducted'] == true;

    // ── Optimistic UI: immediately write the new status to the local Firestore
    // cache so order list listeners update at once (no cloud function wait).
    final previousStatus = beforeData?['status']?.toString();
    if (previousStatus != null && beforeSnap.exists) {
      unawaited(orderRef.update({'status': newStatus}));
    }

    int retryCount = 0;
    const int maxRetries = 3;
    while (true) {
      try {
        await OrderMutationService().updateStatus(
          orderId: sanitizedOrderId,
          status: newStatus,
          reason: sanitizedReason,
        );

        final finalSnap = await orderRef.get();
        if (finalSnap.exists) {
          final finalData = finalSnap.data() as Map<String, dynamic>;
          final branchIds = finalData['branchIds'] is List
              ? List<String>.from(finalData['branchIds'])
              : <String>[];
          const terminalForDeduction = {
            AppConstants.statusDelivered,
            AppConstants.statusPaid,
            AppConstants.statusCollected,
          };
          if (!wasDeducted &&
              finalData['inventoryDeducted'] != true &&
              terminalForDeduction.contains(newStatus)) {
            InventoryService()
                .deductForOrder(
              orderId: sanitizedOrderId,
              branchIds: branchIds,
              recordedBy: sanitizedEmail,
            )
                .catchError((e) {
              debugPrint(
                  '⚠️ OrderService: Background inventory deduction failed: $e');
            });
          }
        }
        break;
      } on TimeoutException {
        retryCount++;
        if (retryCount > maxRetries) {
          // Revert the optimistic write on final timeout.
          if (previousStatus != null) {
            unawaited(orderRef.update({'status': previousStatus}));
          }
          debugPrint(
              "Timeout updating order: $orderId after $maxRetries retries");
          throw Exception(
              "Network timeout. Please check your connection and try again.");
        }
        await Future.delayed(Duration(milliseconds: 500 * retryCount));
      } catch (e, stack) {
        final isTransient = e.toString().contains('UNAVAILABLE') ||
            e.toString().contains('timeout') ||
            e.toString().contains('network');
        if (isTransient && retryCount < maxRetries) {
          retryCount++;
          await Future.delayed(Duration(milliseconds: 500 * retryCount));
          continue;
        }
        // Revert the optimistic write so the UI reflects the true state.
        if (previousStatus != null) {
          unawaited(orderRef.update({'status': previousStatus}));
        }
        debugPrint("Error updating order: $e");
        if (!kIsWeb) {
          FirebaseCrashlytics.instance.recordError(e, stack,
              reason: 'Order Status Update Failed: $orderId -> $newStatus');
        }
        throw Exception(e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> acknowledgeOrderCancellation(String orderId) async {
    await ConnectionUtils.requireOnline(action: 'acknowledge orders');
    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    await OrderMutationService().acknowledgeCancelled(orderId: sanitizedOrderId);
  }

  Future<void> handleRefundRequest(
    String orderId, {
    required bool approved,
    String? reason,
  }) async {
    await ConnectionUtils.requireOnline(action: 'handle refunds');
    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    await OrderMutationService().handleRefund(
      orderId: sanitizedOrderId,
      approved: approved,
      reason: reason == null || reason.trim().isEmpty
          ? null
          : InputSanitizer.sanitizeNotes(reason),
    );
  }

  Future<void> markOrderAsPaidWithPayment(
      BuildContext context, String orderId, PosPayment payment,
      {String? currentUserEmail}) async {
    await ConnectionUtils.requireOnline(action: 'mark orders paid');
    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    final sanitizedEmail = currentUserEmail != null
        ? InputSanitizer.sanitizeEmail(currentUserEmail)
        : 'Admin';

    final orderRef =
        _db.collection(AppConstants.collectionOrders).doc(sanitizedOrderId);

    try {
      final beforeSnap = await orderRef.get();
      if (!beforeSnap.exists) throw Exception("Order does not exist!");
      final beforeData = beforeSnap.data() as Map<String, dynamic>;
      final wasDeducted = beforeData['inventoryDeducted'] == true;

      await PaymentService.finalizePosPayment(
        orderIds: [sanitizedOrderId],
        payment: payment,
      );

      final finalSnap = await orderRef.get();
      if (!finalSnap.exists) return;
      final finalData = finalSnap.data() as Map<String, dynamic>;
      final branchIds = finalData['branchIds'] is List
          ? List<String>.from(finalData['branchIds'])
          : <String>[];

      if (!wasDeducted && finalData['inventoryDeducted'] != true) {
        InventoryService()
            .deductForOrder(
          orderId: sanitizedOrderId,
          branchIds: branchIds,
          recordedBy: sanitizedEmail,
        )
            .catchError((e) {
          debugPrint(
              '⚠️ OrderService: Background inventory deduction failed: $e');
        });
      }

      final isDineIn = AppConstants.isDineInOrder(
          finalData['Order_type'] ?? finalData['orderType']);
      final tableId = finalData['tableId']?.toString() ?? '';
      if (isDineIn && tableId.isNotEmpty) {
        unawaited(PosService.cleanupTableIfEmpty(
          branchIds: branchIds,
          tableId: tableId,
        ).catchError((e) {
          debugPrint('⚠️ OrderService: Table cleanup after payment failed: $e');
        }));
      }
    } catch (e, stack) {
      debugPrint("Error marking order as paid: $e");
      if (!kIsWeb) {
        FirebaseCrashlytics.instance.recordError(e, stack,
            reason: 'Order Payment Update Failed: $orderId');
      }
      throw Exception("Failed to mark order as paid: ${e.toString()}");
    }
  }

}
