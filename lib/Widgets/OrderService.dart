import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/app_logger.dart';
import 'package:flutter/material.dart';

import '../main.dart';
import 'TimeUtils.dart';
import '../Widgets/RiderAssignment.dart';
import '../constants.dart';
import '../utils/security_utils.dart';
import '../services/inventory/inventory_service.dart';
import '../services/aggregators/aggregator_service.dart';
import '../services/pos/pos_models.dart';
import '../services/pos/payment_service.dart';
import '../services/pos/pos_service.dart';
import '../services/pos/pos_order_lifecycle.dart';
import '../Screens/core/ConnectionUtils.dart';
import '../services/settings/rider_assignment_config_service.dart';
import '../services/orders/live_order_safety.dart';
import '../services/wallet/wallet_pos_payment_settlement.dart';

class OrderService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  @Deprecated(
    'Use getOrdersStreamMerged instead. This method returns empty stream.',
  )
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

    final now = TimeUtils.nowQatar();
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final counterDocId = 'branch_${branchId}_$today';

    final counterRef =
        FirebaseFirestore.instance.collection('Counters').doc(counterDocId);

    return FirebaseFirestore.instance.runTransaction((transaction) async {
      final snap = await transaction.get(counterRef);
      final currentOpt = snap.data()?['count'] as int?;
      final nextSequence = (currentOpt ?? 0) + 1;

      transaction.set(
          counterRef,
          {
            'count': nextSequence,
            'branchIds': [branchId],
            'date': today,
            'lastUpdated': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true));

      final year = now.year.toString();
      final month = now.month.toString();
      final day = now.day.toString();
      final formatted = '$year$month$day$nextSequence';

      return int.parse(formatted);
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

    Query<Map<String, dynamic>> arrayQuery = _db.collection(
      AppConstants.collectionOrders,
    );

    // Performance Optimization for KDS/POS: Only fetch actively moving tickets
    if (activeOnly) {
      arrayQuery = arrayQuery
          .where(
            'status',
            whereIn: [
              AppConstants.statusPending,
              AppConstants.statusPreparing,
              AppConstants.statusPrepared,
              AppConstants.statusServed,
              AppConstants.statusNeedsAssignment,
              AppConstants.statusRiderAssigned,
              AppConstants.statusPickedUp,
            ],
          )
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
      ).map((docs) {
        if (orderType != null && orderType != 'all') {
          final normalizedTarget = AppConstants.normalizeOrderType(orderType);
          return docs.where((doc) {
            final raw = (doc.data()['Order_type'] ??
                    doc.data()['orderType'] ??
                    doc.data()['type'])
                ?.toString();
            return AppConstants.normalizeOrderType(raw) == normalizedTarget;
          }).toList();
        }
        return docs;
      });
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
        var filtered = docs;
        if (orderType != null && orderType != 'all') {
          final normalizedTarget = AppConstants.normalizeOrderType(orderType);
          filtered = filtered.where((doc) {
            final raw = (doc.data()['Order_type'] ??
                    doc.data()['orderType'] ??
                    doc.data()['type'])
                ?.toString();
            return AppConstants.normalizeOrderType(raw) == normalizedTarget;
          }).toList();
        }
        if (status != 'all') {
          final normalizedStatus = AppConstants.normalizeStatus(status);
          filtered = filtered.where((doc) {
            final docData = doc.data();
            final docStatus = AppConstants.normalizeStatus(
              LiveOrderReadModel.normalizeStatusPair(
                docData['status'],
                docData['orderStatus'],
              ),
            );
            return docStatus == normalizedStatus;
          }).toList();
        }
        return filtered;
      });
    }
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> getTodayOrdersStream({
    required UserScopeService userScope,
    List<String>? filterBranchIds,
  }) {
    final startOfShift = TimeUtils.getBusinessStartTimestamp();
    Query<Map<String, dynamic>> query = _db.collection(
      AppConstants.collectionOrders,
    );
    query = _applyBranchFilter(query, userScope, filterBranchIds);
    return query
        .where('timestamp', isGreaterThanOrEqualTo: startOfShift)
        .orderBy('timestamp', descending: true)
        .limit(
          500,
        ) // Safety net: prevent bad timestamps from pulling unbounded docs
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
    Query<Map<String, dynamic>> query = _db.collection(
      AppConstants.collectionMenuItems,
    );
    query = _applyBranchFilter(query, userScope, filterBranchIds);
    return query.where('isAvailable', isEqualTo: true).snapshots();
  }

  /// Resolves the canonical refund-adjusted revenue total for a single order
  /// document, matching server-side `dashboardLedger.js` fallback order.
  static double orderRevenueAmount(Map<String, dynamic> data) {
    double gross = 0.0;
    for (final key in const [
      'totalAmount',
      'grandTotal',
      'finalTotal',
      'netTotal',
      'amount',
      'total',
    ]) {
      final raw = data[key];
      double? parsed;
      if (raw is num && raw.isFinite) {
        parsed = raw.toDouble();
      } else if (raw is String) {
        final candidate = double.tryParse(raw.trim());
        if (candidate != null && candidate.isFinite) parsed = candidate;
      }
      if (parsed != null && parsed > 0) {
        gross = parsed;
        break;
      }
    }
    if (gross <= 0) return 0.0;
    final rawRefund = data['refundAmount'] ?? data['refundedAmount'];
    double refund = 0.0;
    if (rawRefund is num && rawRefund.isFinite) {
      refund = rawRefund.toDouble();
    } else if (rawRefund is String) {
      final candidate = double.tryParse(rawRefund.trim());
      if (candidate != null && candidate.isFinite) refund = candidate;
    }
    return (gross - refund.clamp(0.0, gross)).clamp(0.0, gross);
  }

  static double calculateRevenue(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    double totalRevenue = 0;
    for (var doc in docs) {
      final data = doc.data();
      if (AppConstants.isRevenueOrder(data)) {
        totalRevenue += orderRevenueAmount(data);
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
      return query.where(
        'branchIds',
        arrayContainsAny: filterBranchIds.take(10).toList(),
      );
    }

    // 2. No filter selected - use user's scope
    if (userScope.isSuperAdmin) {
      // SuperAdmin sees all by default in global view
      return query;
    }

    if (userScope.branchIds.isNotEmpty) {
      if (userScope.branchIds.length == 1) {
        return query.where(
          'branchIds',
          arrayContains: userScope.branchIds.first,
        );
      } else {
        // Limit to 10 for Firestore compatibility
        return query.where(
          'branchIds',
          arrayContainsAny: userScope.branchIds.take(10).toList(),
        );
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

    return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.multi(
      (controller) {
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
          final index = i;
          subscriptions.add(
            queries[index].snapshots().listen(
              (snapshot) {
                latest[index] = snapshot;
                failed.remove(index);
                emit();
              },
              onError: (error, stackTrace) {
                failed.add(index);
                debugPrint('OrderService branch stream $index failed: $error');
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
      },
      isBroadcast: true,
    );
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
    String orderId,
    String reason,
    String adminEmail,
  ) async {
    await ConnectionUtils.requireOnline(action: 'process exchanges');
    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    final orderRef =
        _db.collection(AppConstants.collectionOrders).doc(sanitizedOrderId);

    await _db.runTransaction((transaction) async {
      final snapshot = await transaction.get(orderRef);
      if (!snapshot.exists) throw Exception("Order does not exist!");

      transaction.update(orderRef, {
        'status': AppConstants.statusPreparing,
        'isExchange': true,
        // ✅ FIX: Clear cloud-function guard so auto-assignment trigger fires.
        '_cloudFunctionUpdate': FieldValue.delete(),
        'exchangeDetails': {
          'reason': reason,
          'timestamp': FieldValue.serverTimestamp(),
          'adminId': adminEmail,
        },
        // Log the return in history
        'statusHistory': FieldValue.arrayUnion([
          {
            'status': AppConstants.statusPreparing,
            'timestamp': Timestamp.now(),
            'note': 'Exchange Requested: $reason'
          }
        ])
      });
    });
  }

  Future<void> updateOrderStatus(
    BuildContext context,
    String orderId,
    String newStatus, {
    String? reason,
    String? currentUserEmail,
  }) async {
    await ConnectionUtils.requireOnline(action: 'update order status');
    final orderIdError = InputValidator.validateDocumentId(
      orderId,
      fieldName: 'Order ID',
    );
    if (orderIdError != null) throw Exception('Invalid order ID format');

    final sanitizedOrderId = InputSanitizer.sanitizeDocumentId(orderId);
    String? sanitizedReason;

    if (reason != null && reason.isNotEmpty) {
      sanitizedReason = InputSanitizer.sanitizeNotes(reason);
    }

    final sanitizedEmail = currentUserEmail != null
        ? InputSanitizer.sanitizeEmail(currentUserEmail)
        : 'Admin';

    final orderRef =
        _db.collection(AppConstants.collectionOrders).doc(sanitizedOrderId);
    final loadAggregatorConfigs = {
      AppConstants.statusPreparing,
      AppConstants.statusPrepared,
      AppConstants.statusNeedsAssignment,
      AppConstants.statusRiderAssigned,
      AppConstants.statusPickedUp,
      AppConstants.statusDelivered,
    }.contains(AppConstants.normalizeStatus(newStatus));
    final aggregatorConfigs = loadAggregatorConfigs
        ? await AggregatorService().getConfigsOnce()
        : const <AggregatorConfig>[];

    int retryCount = 0;
    const int maxRetries = 3;
    while (true) {
      try {
        if (newStatus == AppConstants.statusCancelled) {
          await _db.runTransaction((transaction) async {
            final snapshot = await transaction.get(orderRef);
            if (!snapshot.exists) throw Exception("Order does not exist!");

            final data = snapshot.data() as Map<String, dynamic>;
            final currentStatus = AppConstants.normalizeStatus(
              data['status'],
            );

            final isAlreadyCancelled =
                currentStatus == AppConstants.statusCancelled ||
                    currentStatus == AppConstants.statusRefunded ||
                    currentStatus == 'voided';
            if (isAlreadyCancelled) {
              // Already cancelled; exit idempotently without throwing.
              return;
            }

            final wasPaid = currentStatus == AppConstants.statusPaid ||
                (data['paymentStatus']?.toString().toLowerCase() == 'paid') ||
                data['isPaid'] == true;

            final Map<String, dynamic> updates = {
              'status': AppConstants.statusCancelled,
              'orderStatus': AppConstants.statusCancelled,
              if (wasPaid) 'paymentStatus': 'refunded',
              'timestamps.cancelled': FieldValue.serverTimestamp(),
              'riderId': FieldValue.delete(),
              // ✅ FIX: Clear cloud-function self-write guard so subsequent
              // Firestore triggers are not silently blocked by Guard 4.
              '_cloudFunctionUpdate': FieldValue.delete(),
              // ✅ Clear pending pricing review flags upon cancellation
              if (data['pricingIntegrityFailed'] == true)
                'pricingIntegrityFailed': FieldValue.delete(),
              if (data['requiresReview'] == true)
                'requiresReview': FieldValue.delete(),
              if (data['fraudFlag'] == true)
                'fraudFlag': FieldValue.delete(),
              // Always append to statusHistory for audit
              'statusHistory': FieldValue.arrayUnion([
                {
                  'status': AppConstants.statusCancelled,
                  'timestamp': Timestamp.now(),
                  'by': sanitizedEmail,
                  if (sanitizedReason != null) 'reason': sanitizedReason,
                  if (wasPaid) 'paymentRefunded': true,
                },
              ]),
            };

            if (sanitizedReason != null) {
              updates['cancellationReason'] = sanitizedReason;
            }
            updates['cancelledBy'] = sanitizedEmail;

            final String? riderId = data['riderId']?.toString();
            DocumentSnapshot? driverDoc;
            DocumentReference? driverRef;
            if (riderId != null && riderId.isNotEmpty) {
              driverRef =
                  _db.collection(AppConstants.collectionStaff).doc(riderId);
              driverDoc = await transaction.get(driverRef);
            }

            transaction.update(orderRef, updates);

            if (driverDoc != null && driverDoc.exists && driverRef != null) {
              transaction.update(driverRef, {
                'assignedOrderId': '',
                'isAvailable': true,
              });
            }
          }).timeout(AppConstants.firestoreWriteTimeout);

          await RiderAssignmentService.cancelAutoAssignment(sanitizedOrderId);
          unawaited(
            WalletPosPaymentSettlement().refundOrReleaseForOrder(
              orderId: sanitizedOrderId,
              reason: sanitizedReason ?? 'Order cancelled',
              source: 'order_service_cancellation',
            ).catchError((e) {
              debugPrint('⚠️ OrderService: Background wallet refund failed: $e');
            }),
          );
          try {
            final finalSnap = await orderRef.get();
            if (finalSnap.exists) {
              final finalData = finalSnap.data() as Map<String, dynamic>;
              final isDineIn = AppConstants.isDineInOrder(
                finalData['Order_type'] ?? finalData['orderType'],
              );
              final tableId = finalData['tableId']?.toString() ?? '';
              final qrSessionId =
                  finalData['qrSessionId']?.toString().trim() ?? '';

              if (finalData['inventoryDeducted'] == true &&
                  finalData['inventoryRestored'] != true) {
                final branchIds = finalData['branchIds'] is List
                    ? List<String>.from(finalData['branchIds'])
                    : finalData['branchId'] != null
                        ? [finalData['branchId'].toString()]
                        : <String>[];
                unawaited(
                  InventoryService().restoreForOrder(
                    orderId: sanitizedOrderId,
                    branchIds: branchIds,
                    recordedBy: sanitizedEmail,
                  ).catchError((e, stack) {
                    AppLogger.error(
                      '⛔ OrderService: Background inventory restoration failed',
                      error: e,
                      stackTrace: stack,
                      context: {'orderId': sanitizedOrderId},
                    );
                  }),
                );
              }

              if (qrSessionId.isNotEmpty) {
                unawaited(
                  _db.collection('qr_sessions').doc(qrSessionId).update({
                    'lastOrderUpdateAt': FieldValue.serverTimestamp(),
                    'lastActivityAt': FieldValue.serverTimestamp(),
                    'qrSessionRevision': FieldValue.increment(1),
                  }).catchError((e) {
                    debugPrint(
                      '⚠️ OrderService: QR session revision bump failed after cancellation: $e',
                    );
                  }),
                );
              }

              if (isDineIn && tableId.isNotEmpty) {
                final branchIds = finalData['branchIds'] is List
                    ? List<String>.from(finalData['branchIds'])
                    : finalData['branchId'] != null
                        ? [finalData['branchId'].toString()]
                        : <String>[];

                unawaited(
                  PosService.cleanupTableIfEmpty(
                    branchIds: branchIds,
                    tableId: tableId,
                    excludeOrderIds: [sanitizedOrderId],
                  ).catchError((e, stack) {
                    AppLogger.error(
                      '⛔ OrderService: Table cleanup after cancellation failed',
                      error: e,
                      stackTrace: stack,
                      context: {'orderId': orderId, 'tableId': tableId},
                    );
                  }),
                );
              }
            }
          } catch (e, stack) {
            AppLogger.error(
              '⛔ OrderService: Table cleanup after cancellation failed',
              error: e,
              stackTrace: stack,
              context: {'orderId': orderId},
            );
          }
        } else {
          bool needsInventoryDeduction = false;
          List<String> deductionBranchIds = [];

          await _db.runTransaction((transaction) async {
            final snapshot = await transaction.get(orderRef);
            if (!snapshot.exists) throw Exception("Order does not exist!");

            final data = snapshot.data() as Map<String, dynamic>;
            final currentStatus = AppConstants.normalizeStatus(
              data['status'],
            );
            final aggregatorCharge = AggregatorService.calculateOrderCharge(
              data,
              configs: aggregatorConfigs,
            );
            final isThirdPartyRiderOrder =
                aggregatorCharge.isThirdPartyRiderFlow;
            final normalizedNewStatus = AppConstants.normalizeStatus(
              newStatus,
            );

            final isRecallToKitchen =
                newStatus == AppConstants.statusPreparing &&
                    currentStatus != AppConstants.statusPending &&
                    currentStatus != AppConstants.statusPreparing &&
                    currentStatus != AppConstants.statusCancelled &&
                    currentStatus != AppConstants.statusRefunded;

            if (AppConstants.isTerminalStatus(currentStatus) &&
                !isRecallToKitchen &&
                newStatus != AppConstants.statusRefunded) {
              throw Exception(
                "Cannot update order - it is already $currentStatus",
              );
            }

            final String orderTypeForDual = (data['Order_type'] ?? data['orderType'] ?? data['type'] ?? '').toString();
            final String existingRiderIdForDual = (data['riderId'] ?? '').toString();
            final isOwnRiderDelivery = AppConstants.isDeliveryOrder(orderTypeForDual) &&
                aggregatorCharge.requiresOwnRider;

            final Map<String, dynamic> updateData = {
              'orderStatus': newStatus,
              'status': newStatus,
              'lastUpdated': FieldValue.serverTimestamp(),
              // ✅ FIX: Clear cloud-function self-write guard so Guard 4 in
              // startAssignmentWorkflowV2 does not block a legitimate
              // auto-assignment trigger caused by this admin status change.
              '_cloudFunctionUpdate': FieldValue.delete(),
            };

            if (normalizedNewStatus == AppConstants.statusPrepared &&
                isOwnRiderDelivery &&
                existingRiderIdForDual.isEmpty) {
              updateData['kitchenReady'] = true;
              updateData['preparedAt'] = FieldValue.serverTimestamp();
            }

            if (isThirdPartyRiderOrder) {
              const internalRiderStatuses = {
                AppConstants.statusNeedsAssignment,
                AppConstants.statusRiderAssigned,
              };
              if (internalRiderStatuses.contains(normalizedNewStatus)) {
                throw Exception(
                  'This aggregator order uses the aggregator rider. Internal rider status is not allowed.',
                );
              }
              updateData['riderId'] = FieldValue.delete();
              updateData['autoAssignStarted'] = FieldValue.delete();
              updateData['assignmentNotes'] =
                  'Aggregator rider order - handled by third party';
              if (normalizedNewStatus == AppConstants.statusPickedUp) {
                updateData['pickedUpAt'] = FieldValue.serverTimestamp();
                updateData['aggregatorHandoffStatus'] = 'handed_to_aggregator';
                updateData['aggregatorHandedAt'] = FieldValue.serverTimestamp();
              } else if (normalizedNewStatus == AppConstants.statusDelivered) {
                updateData['aggregatorDeliveredAt'] =
                    FieldValue.serverTimestamp();
              }
            }

            // Always append to statusHistory for audit
            updateData['statusHistory'] = FieldValue.arrayUnion([
              {
                'status': newStatus,
                'timestamp': Timestamp.now(),
                'by': sanitizedEmail,
                if (sanitizedReason != null) 'reason': sanitizedReason,
              },
            ]);

            // PRE-FETCH: Read driver document before any write operation
            final String? riderId = data['riderId']?.toString();
            DocumentSnapshot? driverDoc;
            DocumentReference? driverRef;
            if (riderId != null && riderId.isNotEmpty) {
              driverRef =
                  _db.collection(AppConstants.collectionStaff).doc(riderId);
              driverDoc = await transaction.get(driverRef);
            }

            // INDUSTRY GRADE FIX: Auto-Assignment Loop Bug
            // If KDS recalls an order, instantly strip the old rider and suppress
            // automatic re-dispatch to prevent ghost dispatching.
            if (isRecallToKitchen) {
              updateData['riderId'] = FieldValue.delete();
              updateData['autoAssignStarted'] = FieldValue.delete();
              updateData['suppressAutoAssign'] = true;
              updateData['isRecall'] = true;
              updateData['previousStatus'] = currentStatus;
              updateData['recalledAt'] = FieldValue.serverTimestamp();
              updateData['hasActiveAddOns'] = false;
              updateData['previousItemCount'] = 0;
              updateData['servedAt'] = FieldValue.delete();
              updateData['timestamps.served'] = FieldValue.delete();
              updateData['completedAt'] = FieldValue.delete();
              updateData['preparedAt'] = FieldValue.delete();
              updateData['timestamps.prepared'] = FieldValue.delete();
              updateData['pickedUpAt'] = FieldValue.delete();
              updateData['timestamps.pickedUp'] = FieldValue.delete();
              updateData['timestamps.pickedup'] = FieldValue.delete();
              updateData['deliveredAt'] = FieldValue.delete();
              updateData['timestamps.delivered'] = FieldValue.delete();
              updateData['collectedAt'] = FieldValue.delete();
              updateData['timestamps.collected'] = FieldValue.delete();
              updateData['timestamps.kds_handed_over'] = FieldValue.delete();
              updateData['aggregatorHandoffStatus'] = FieldValue.delete();
              updateData['aggregatorHandedAt'] = FieldValue.delete();
              updateData['aggregatorDeliveredAt'] = FieldValue.delete();
            }

            if (newStatus == AppConstants.statusPreparing &&
                !isRecallToKitchen) {
              final String orderType =
                  (data['Order_type'] ?? data['orderType'] ?? '').toString();
              final String? existingRiderId = data['riderId'];
              final bool hasAutoAssignStarted =
                  data['autoAssignStarted'] != null;

              if (AppConstants.isDeliveryOrder(orderType) &&
                  aggregatorCharge.requiresOwnRider &&
                  (existingRiderId == null || existingRiderId.isEmpty) &&
                  !hasAutoAssignStarted) {
                updateData['autoAssignStarted'] = FieldValue.serverTimestamp();
                updateData['lastAssignmentUpdate'] =
                    FieldValue.serverTimestamp();
              }

              // KDS Sync: Add acceptance and preparing timestamps
              updateData['preparingAt'] = FieldValue.serverTimestamp();
              updateData['acceptedAt'] = FieldValue.serverTimestamp();
              updateData['acceptedBy'] = sanitizedEmail;
              updateData['kitchenDecisionStatus'] = 'accepted';
              updateData['kitchenDecisionAt'] = FieldValue.serverTimestamp();
              updateData['kitchenDecisionBy'] = sanitizedEmail;
              updateData['timestamps.${AppConstants.statusPreparing}'] =
                  FieldValue.serverTimestamp();
            }

            if (newStatus == AppConstants.statusDelivered) {
              updateData['timestamps.delivered'] = FieldValue.serverTimestamp();
              updateData['deliveredAt'] = FieldValue.serverTimestamp();
              // When delivered directly without a rider, remove active assignment flags
              if (riderId == null || riderId.isEmpty) {
                updateData['autoAssignStarted'] = FieldValue.delete();
              }
            } else if (AppConstants.statusEquals(
              newStatus,
              AppConstants.statusPickedUp,
            )) {
              updateData['timestamps.pickedUp'] = FieldValue.serverTimestamp();
              updateData['pickedUpAt'] = FieldValue.serverTimestamp();
            } else if (newStatus == AppConstants.statusRiderAssigned) {
              updateData['timestamps.riderAssigned'] =
                  FieldValue.serverTimestamp();
              updateData['riderAssignedAt'] = FieldValue.serverTimestamp();
            } else if (newStatus == AppConstants.statusPrepared) {
              updateData['timestamps.prepared'] = FieldValue.serverTimestamp();
              updateData['preparedAt'] = FieldValue.serverTimestamp();
            } else if (newStatus == AppConstants.statusServed) {
              updateData['timestamps.served'] = FieldValue.serverTimestamp();
              updateData['servedAt'] = FieldValue.serverTimestamp();
            } else if (newStatus == AppConstants.statusCollected) {
              updateData['timestamps.collected'] = FieldValue.serverTimestamp();
              updateData['collectedAt'] = FieldValue.serverTimestamp();
            } else if (newStatus == AppConstants.statusPaid) {
              updateData['timestamps.paid'] = FieldValue.serverTimestamp();
              updateData['paidAt'] = FieldValue.serverTimestamp();
              updateData['isPaid'] = true;
              updateData['paymentStatus'] = 'paid';

              if (AppConstants.isDeliveryOrder(orderTypeForDual)) {
                // For delivery orders, 'paid' is a FINANCIAL event, NOT a logistical
                // stage transition. We must never overwrite status/orderStatus — remove
                // them from the update entirely so Firestore leaves the active logistical
                // state (rider_assigned, pickedUp, etc.) completely untouched.
                // This prevents mid-flight payment from prematurely closing the order
                // and blocking the rider app from progressing to 'delivered'.
                updateData.remove('status');
                updateData.remove('orderStatus');
              } else {
                // For non-delivery orders, validate the current stage is appropriate
                // before accepting the paid transition. This prevents 'paid' from being
                // applied at the wrong stage (e.g. still 'preparing').
                final isDineIn = AppConstants.isDineInOrder(orderTypeForDual);
                final expectedPriorStatus = isDineIn
                    ? AppConstants.statusServed
                    : AppConstants.statusPrepared;
                if (currentStatus != expectedPriorStatus &&
                    currentStatus != AppConstants.statusPaid) {
                  throw Exception(
                    'Cannot mark order as paid — expected status '
                    '"$expectedPriorStatus" but current status is "$currentStatus".',
                  );
                }
              }
            } else if (newStatus == AppConstants.statusRefunded) {
              updateData['timestamps.refunded'] = FieldValue.serverTimestamp();
              if (sanitizedReason != null) {
                updateData['refundReason'] = sanitizedReason;
              }
            }

            // --- ALL WRITES PERFORMED TOGETHER ---
            transaction.update(orderRef, updateData);

            if (driverDoc != null && driverDoc.exists && driverRef != null) {
              if (isRecallToKitchen) {
                transaction.update(driverRef, {
                  'assignedOrderId': '',
                  'currentOrderId': FieldValue.delete(),
                  'currentOfferOrderId': FieldValue.delete(),
                  'isAvailable': true,
                  'status': 'online',
                  'driverStatus': 'online',
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              } else if (AppConstants.statusEquals(
                newStatus,
                AppConstants.statusPickedUp,
              )) {
                transaction.update(driverRef, {
                  'assignedOrderId': sanitizedOrderId,
                  'isAvailable': false,
                  'status': 'on_delivery',
                });
              } else if (newStatus == AppConstants.statusDelivered ||
                  newStatus == AppConstants.statusCancelled) {
                final String orderType =
                    (data['Order_type'] ?? data['orderType'] ?? data['type'] ?? '')
                        .toString()
                        .toLowerCase();
                if (orderType == 'delivery' || AppConstants.isDeliveryOrder(orderType)) {
                  transaction.update(driverRef, {
                    'assignedOrderId': '',
                    'currentOrderId': FieldValue.delete(),
                    'currentOfferOrderId': FieldValue.delete(),
                    'isAvailable': true,
                    'status': 'online',
                    'driverStatus': 'online',
                    'updatedAt': FieldValue.serverTimestamp(),
                  });
                }
              }
            }

            const terminalForDeduction = {
              AppConstants.statusDelivered,
              AppConstants.statusPaid,
              AppConstants.statusCollected,
            };
            if (terminalForDeduction.contains(newStatus) &&
                data['inventoryDeducted'] != true) {
              needsInventoryDeduction = true;
              deductionBranchIds = data['branchIds'] is List
                  ? List<String>.from(data['branchIds'])
                  : <String>[];
            }
          }).timeout(AppConstants.firestoreWriteTimeout);

          if (newStatus == AppConstants.statusDelivered ||
              newStatus == AppConstants.statusCancelled) {
            unawaited(RiderAssignmentService.cancelAutoAssignment(sanitizedOrderId).catchError((_) {}));
          }

          if (newStatus == AppConstants.statusCancelled) {
            unawaited(WalletPosPaymentSettlement().refundOrReleaseForOrder(
              orderId: sanitizedOrderId,
              reason: sanitizedReason ?? 'Order cancelled from dashboard',
              source: 'order_service_cancellation',
            ).catchError((e) {
              AppLogger.error('⛔ OrderService: Failed to revert wallet points on order cancellation', error: e);
            }));
          }

          if (needsInventoryDeduction) {
            // Deduct inventory OUTSIDE the transaction to prevent 10-second timeout
            // InventoryService handles its own internal transaction for atomicity.
            InventoryService()
                .deductForOrder(
              orderId: sanitizedOrderId,
              branchIds: deductionBranchIds,
              recordedBy: sanitizedEmail,
            )
                .catchError((e, stack) {
              AppLogger.error(
                '⛔ OrderService: Background inventory deduction failed',
                error: e,
                stackTrace: stack,
                context: {'orderId': orderId},
              );
            });
          }

          // ── New Table Clearing Logic for Dashboard Status Updates ──
          try {
            final finalSnap = await orderRef.get();
            if (finalSnap.exists) {
              final finalData = finalSnap.data() as Map<String, dynamic>;
              final isDineIn = AppConstants.isDineInOrder(
                finalData['Order_type'] ?? finalData['orderType'],
              );
              final tableId = finalData['tableId']?.toString() ?? '';

              final shouldCheckTable = {
                AppConstants.statusCancelled,
                AppConstants.statusServed,
                AppConstants.statusCollected,
                AppConstants.statusPaid,
                AppConstants.statusDelivered,
              }.contains(AppConstants.normalizeStatus(newStatus));

              if (shouldCheckTable && isDineIn && tableId.isNotEmpty) {
                final branchIds = finalData['branchIds'] is List
                    ? List<String>.from(finalData['branchIds'])
                    : <String>[];

                final isOrderFinished = newStatus == AppConstants.statusCancelled ||
                    newStatus == AppConstants.statusPaid ||
                    (newStatus == AppConstants.statusServed &&
                        PosOrderLifecycle.isPaymentCaptured(finalData));

                unawaited(
                  PosService.cleanupTableIfEmpty(
                    branchIds: branchIds,
                    tableId: tableId,
                    excludeOrderIds: isOrderFinished ? [sanitizedOrderId] : null,
                  ).catchError((e, stack) {
                    AppLogger.error(
                      '⛔ OrderService: Table cleanup after status update failed',
                      error: e,
                      stackTrace: stack,
                      context: {'orderId': orderId, 'tableId': tableId},
                    );
                  }),
                );
              }
            }
          } catch (e, stack) {
            AppLogger.error(
              '⛔ OrderService: Table cleanup after status update failed',
              error: e,
              stackTrace: stack,
              context: {'orderId': orderId},
            );
          }

          // Trigger auto-assignment for delivery orders entering preparing or prepared status
          final isPreparing = newStatus == AppConstants.statusPreparing;
          final isPrepared = newStatus == AppConstants.statusPrepared;

          if (isPreparing || isPrepared) {
            try {
              final snap = await orderRef.get();
              if (snap.exists) {
                final orderData = snap.data() ?? {};
                final orderType = (orderData['Order_type'] ??
                        orderData['orderType'] ??
                        orderData['type'] ??
                        '')
                    .toString();
                final riderId = (orderData['riderId'] ?? '').toString();
                final bool hasAutoAssignStarted = orderData['autoAssignStarted'] != null;
                final aggregatorCharge = AggregatorService.calculateOrderCharge(
                  orderData,
                  configs: aggregatorConfigs,
                );

                if (AppConstants.isDeliveryOrder(orderType) &&
                    aggregatorCharge.requiresOwnRider &&
                    riderId.isEmpty) {
                  final branchId = (orderData['branchIds'] is List && (orderData['branchIds'] as List).isNotEmpty)
                      ? (orderData['branchIds'] as List).first.toString()
                      : (orderData['branchId']?.toString() ?? '');
                  final config = await RiderAssignmentConfigService().getConfig(
                    branchId: branchId.isNotEmpty ? branchId : null,
                  );

                  final shouldTriggerOnAccept = isPreparing && config.triggerPoint == 'on_accept';
                  final shouldTriggerOnPrepared = isPrepared && config.triggerPoint == 'on_prepared';

                  if (config.autoAssignEnabled) {
                    if ((shouldTriggerOnAccept || shouldTriggerOnPrepared) && !hasAutoAssignStarted) {
                      unawaited(RiderAssignmentService.autoAssignRider(
                        orderId: sanitizedOrderId,
                        branchId: branchId.isNotEmpty ? branchId : null,
                        config: config,
                      ));
                    }
                  } else {
                    // Auto-assignment disabled: mark order as needing manual assignment
                    // without overwriting the kitchen's operational status (preparing/prepared)
                    await orderRef.update({
                      'assignmentStatus': 'needs_assignment',
                      'lastAssignmentUpdate': FieldValue.serverTimestamp(),
                    });
                  }
                }
              }
            } catch (e) {
              debugPrint(
                '⚠️ OrderService: Failed to auto-trigger rider assignment: $e',
              );
            }
          }
        }
        break; // Success, exit retry loop
      } on TimeoutException {
        retryCount++;
        if (retryCount > maxRetries) {
          debugPrint(
            "Timeout updating order: $orderId after $maxRetries retries",
          );
          throw Exception(
            "Network timeout. Please check your connection and try again.",
          );
        }
        await Future.delayed(Duration(milliseconds: 500 * retryCount));
      } catch (e, stack) {
        // Retry only on transient Firestore/network errors
        final isTransient = e.toString().contains('UNAVAILABLE') ||
            e.toString().contains('timeout') ||
            e.toString().contains('network');
        if (isTransient && retryCount < maxRetries) {
          retryCount++;
          await Future.delayed(Duration(milliseconds: 500 * retryCount));
          continue;
        }
        AppLogger.error(
          "Error updating order status",
          error: e,
          stackTrace: stack,
          context: {
            'orderId': orderId,
            'newStatus': newStatus,
            'reason': 'Order Status Update Failed',
          },
        );
        throw Exception("Failed to update order status: ${e.toString()}");
      }
    }
  }

  Future<void> markOrderAsPaidWithPayment(
    BuildContext context,
    String orderId,
    PosPayment payment, {
    String? currentUserEmail,
    String? registerSessionId,
    String? operationId,
    String? role,
    List<String> branchIds = const <String>[],
    bool isManager = false,
    bool isSuperAdmin = false,
  }) async {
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
      final orderBranchIds = branchIds.isNotEmpty
          ? branchIds
          : (beforeData['branchIds'] is List
              ? List<String>.from(beforeData['branchIds'])
              : <String>[]);

      await PaymentService.finalizePosPayment(
        orderIds: [sanitizedOrderId],
        payment: payment,
        registerSessionId: registerSessionId,
        operationId: operationId,
        recordedBy: sanitizedEmail,
        role: role,
        branchIds: orderBranchIds,
        isManager: isManager,
        isSuperAdmin: isSuperAdmin,
      );

      final finalSnap = await orderRef.get();
      if (!finalSnap.exists) return;
      final finalData = finalSnap.data() as Map<String, dynamic>;
      final finalBranchIds = finalData['branchIds'] is List
          ? List<String>.from(finalData['branchIds'])
          : <String>[];

      if (!wasDeducted && finalData['inventoryDeducted'] != true) {
        InventoryService()
            .deductForOrder(
          orderId: sanitizedOrderId,
          branchIds: finalBranchIds,
          recordedBy: sanitizedEmail,
        )
            .catchError((e) {
          debugPrint(
            '⚠️ OrderService: Background inventory deduction failed: $e',
          );
        });
      }

      final isDineIn = AppConstants.isDineInOrder(
        finalData['Order_type'] ?? finalData['orderType'],
      );
      final tableId = finalData['tableId']?.toString() ?? '';
      if (isDineIn && tableId.isNotEmpty) {
        unawaited(
          PosService.cleanupTableIfEmpty(
            branchIds: finalBranchIds,
            tableId: tableId,
          ).catchError((e) {
            debugPrint(
              '⚠️ OrderService: Table cleanup after payment failed: $e',
            );
          }),
        );
      }
    } catch (e, stack) {
      AppLogger.error(
        "Error marking order as paid",
        error: e,
        stackTrace: stack,
        context: {
          'orderId': orderId,
          'reason': 'Order Payment Update Failed',
        },
      );
      throw Exception("Failed to mark order as paid: ${e.toString()}");
    }
  }
}
