import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';

class PosOrderQueryService {
  PosOrderQueryService._();

  static const List<String> activeOperationalStatuses = <String>[
    AppConstants.statusPending,
    AppConstants.statusPreparing,
    AppConstants.statusPrepared,
    AppConstants.statusServed,
    AppConstants.statusNeedsAssignment,
    AppConstants.statusRiderAssigned,
    AppConstants.statusPickedUp,
    AppConstants.statusPickedUpLegacy,
    'ready',
    'placed',
    'accepted',
    'waiting_payment',
    'open',
  ];

  static const List<String> todaySettledStatuses = <String>[
    AppConstants.statusPaid,
    AppConstants.statusCollected,
    AppConstants.statusDelivered,
    'completed',
    'closed',
    'settled',
  ];

  static const List<String> activeKitchenStatuses = <String>[
    AppConstants.statusPending,
    AppConstants.statusPreparing,
    AppConstants.statusPrepared,
    AppConstants.statusServed,
    AppConstants.statusNeedsAssignment,
    AppConstants.statusRiderAssigned,
    AppConstants.statusPickedUp,
    AppConstants.statusPickedUpLegacy,
    'placed',
    'accepted',
    'waiting_payment',
    'open',
    'ready',
  ];

  static const List<String> kdsHistoryAndRecallStatuses = <String>[
    AppConstants.statusCancelled,
    AppConstants.statusPaid,
    AppConstants.statusCollected,
    AppConstants.statusPickedUp,
    AppConstants.statusPickedUpLegacy,
    AppConstants.statusDelivered,
    'completed',
    'canceled',
    'rejected',
    'void',
    'voided',
    'refunded',
    'closed',
    'settled',
  ];

  static List<String> normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
  }

  static List<List<T>> chunks<T>(List<T> values, int size) {
    final chunks = <List<T>>[];
    for (var i = 0; i < values.length; i += size) {
      chunks.add(values.sublist(
        i,
        i + size > values.length ? values.length : i + size,
      ));
    }
    return chunks;
  }

  static Query<Map<String, dynamic>> applyBranchFilter(
    Query<Map<String, dynamic>> query,
    List<String> branchIds,
  ) {
    if (branchIds.length == 1) {
      return query.where('branchIds', arrayContains: branchIds.first);
    }
    return query.where('branchIds', arrayContainsAny: branchIds);
  }

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      mergeQueryStreams(
    List<Query<Map<String, dynamic>>> queries, {
    String debugLabel = 'POS order stream',
    void Function(Object error, StackTrace stackTrace)? onPartialError,
  }) {
    if (queries.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }
    if (queries.length == 1) {
      return queries.first.snapshots().map((snapshot) {
        return List<QueryDocumentSnapshot<Map<String, dynamic>>>.from(
          snapshot.docs,
        );
      });
    }

    return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.multi(
      (controller) {
        final latestSnapshots = <int, QuerySnapshot<Map<String, dynamic>>>{};
        final settledQueryIndexes = <int>{};
        final failedQueryIndexes = <int>{};
        Object? lastError;
        StackTrace? lastStackTrace;
        final subscriptions =
            <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

        void emitMerged() {
          // Wait until every sub-query has produced its initial snapshot or
          // failed so downstream listeners (e.g. KDS sound triggers) never
          // see a misleading initial empty [] snapshot.
          if (settledQueryIndexes.length < queries.length) {
            return;
          }
          final hasAnyDocs = latestSnapshots.values.any(
            (snapshot) => snapshot.docs.isNotEmpty,
          );
          if (failedQueryIndexes.isNotEmpty && !hasAnyDocs) {
            if (!controller.isClosed && lastError != null) {
              controller.addError(lastError!, lastStackTrace);
            }
            return;
          }
          final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
          for (final snapshot in latestSnapshots.values) {
            for (final doc in snapshot.docs) {
              byId[doc.id] = doc;
            }
          }
          if (!controller.isClosed) {
            controller.add(byId.values.toList(growable: false));
          }
        }

        for (var i = 0; i < queries.length; i++) {
          final queryIndex = i;
          subscriptions.add(
            queries[queryIndex].snapshots().listen(
              (snapshot) {
                latestSnapshots[queryIndex] = snapshot;
                settledQueryIndexes.add(queryIndex);
                failedQueryIndexes.remove(queryIndex);
                emitMerged();
              },
              onError: (Object error, StackTrace stackTrace) {
                lastError = error;
                lastStackTrace = stackTrace;
                failedQueryIndexes.add(queryIndex);
                settledQueryIndexes.add(queryIndex);
                debugPrint('$debugLabel query $queryIndex failed: $error');
                onPartialError?.call(error, stackTrace);
                if (failedQueryIndexes.length == queries.length &&
                    !controller.isClosed) {
                  controller.addError(error, stackTrace);
                  return;
                }
                if (settledQueryIndexes.length == queries.length) {
                  final hasAnyDocs = latestSnapshots.values.any(
                    (snapshot) => snapshot.docs.isNotEmpty,
                  );
                  if (!hasAnyDocs && !controller.isClosed) {
                    controller.addError(error, stackTrace);
                    return;
                  }
                  if (latestSnapshots.isNotEmpty) {
                    emitMerged();
                  }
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

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      deliveryBoardOrdersStream(
    List<String> branchIds, {
    FirebaseFirestore? firestore,
  }) {
    final cleanBranchIds = normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }

    final ordersRef = (firestore ?? FirebaseFirestore.instance)
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );
    final queries = <Query<Map<String, dynamic>>>[];
    final branchChunks = chunks(cleanBranchIds, 10);
    final activeStatusChunks = chunks(activeOperationalStatuses, 10);
    final startOfShift = TimeUtils.getBusinessStartTimestamp();

    // Active operational queries combine `branchIds` with `status whereIn`.
    // Firestore forbids combining `arrayContainsAny` with `whereIn`, so each
    // status-filtered query must target a single branch via `arrayContains`.
    for (final branchId in cleanBranchIds) {
      for (final statusChunk in activeStatusChunks) {
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: branchId)
              .where('status', whereIn: statusChunk),
        );
      }
    }
    for (final branchChunk in branchChunks) {
      // All orders created from the start of today's shift forward (includes
      // settled/completed orders and keeps latest orders flowing past midnight/shift rollover),
      // bounded cleanly to newest 500 per chunk.
      queries.add(
        applyBranchFilter(ordersRef, branchChunk)
            .where('timestamp', isGreaterThanOrEqualTo: startOfShift)
            .orderBy('timestamp', descending: true)
            .limit(500),
      );
    }

    return mergeQueryStreams(
      queries,
      debugLabel: 'POS delivery board',
    );
  }

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      activeDineInOrdersStream(
    List<String> branchIds, {
    FirebaseFirestore? firestore,
  }) {
    final cleanBranchIds = normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }
    final ordersRef = (firestore ?? FirebaseFirestore.instance)
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );
    final queries = <Query<Map<String, dynamic>>>[];
    final startOfShift = TimeUtils.getBusinessStartTimestamp();
    final prepaidLookbackStart = Timestamp.fromDate(
      startOfShift.toDate().subtract(const Duration(hours: 24)),
    );
    final endOfShift = TimeUtils.getBusinessEndTimestamp();
    for (final branchId in cleanBranchIds) {
      // Support both canonical 'dine_in' and legacy/display 'Dine-In' variants
      for (final typeVariant in const [AppConstants.orderTypeDineIn, 'Dine-In']) {
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: branchId)
              .where('Order_type', isEqualTo: typeVariant)
              .where('status', whereIn: const [
            AppConstants.statusPending,
            AppConstants.statusPreparing,
            AppConstants.statusPrepared,
            AppConstants.statusServed,
            'placed',
            'accepted',
            'open',
            'waiting_payment',
          ]),
        );
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: branchId)
              .where('Order_type', isEqualTo: typeVariant)
              .where('status', whereIn: const [
                AppConstants.statusPaid,
                'completed',
              ])
              .where('timestamp', isGreaterThanOrEqualTo: prepaidLookbackStart)
              .where('timestamp', isLessThan: endOfShift),
        );
      }
    }
    return mergeQueryStreams(
      queries,
      debugLabel: 'POS active dine-in orders',
    );
  }

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      kitchenOrdersStream({
    required List<String> branchIds,
    required DateTime dateStart,
    FirebaseFirestore? firestore,
    void Function(Object error, StackTrace stackTrace)? onPartialError,
  }) {
    final cleanBranchIds = normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }
    final ordersRef = (firestore ?? FirebaseFirestore.instance)
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );
    final queries = <Query<Map<String, dynamic>>>[];
    final startTs = Timestamp.fromDate(dateStart);
    final activeStatusChunks = chunks(activeKitchenStatuses, 10);
    final historyStatusChunks = chunks(kdsHistoryAndRecallStatuses, 10);

    // Every query here combines a branch filter with `status whereIn`, so query
    // per single branch via `arrayContains` to avoid Firestore's illegal
    // `arrayContainsAny` + `whereIn` combination and stay well within limits.
    for (final branchId in cleanBranchIds) {
      for (final statusChunk in activeStatusChunks) {
        // Q1: Active orders within the selected date range (including statusServed
        // from dateStart forward), capped to newest 350 per chunk.
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: branchId)
              .where('status', whereIn: statusChunk)
              .where('timestamp', isGreaterThanOrEqualTo: startTs)
              .orderBy('timestamp', descending: true)
              .limit(350),
        );
        // Q1_stale: Bounded, deterministic safety net catching unresolved older
        // orders (< dateStart) so stuck tables/orders remain visible and resolvable.
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: branchId)
              .where('status', whereIn: statusChunk)
              .where('timestamp', isLessThan: startTs)
              .orderBy('timestamp', descending: true)
              .limit(150),
        );
      }

      // Q2: Cancelled, Paid, Collected, PickedUp, Delivered, Completed orders from
      // the selected date range (history & recall; served is already covered by Q1),
      // capped to newest 200 per chunk.
      for (final statusChunk in historyStatusChunks) {
        queries.add(
          ordersRef
              .where('branchIds', arrayContains: branchId)
              .where('status', whereIn: statusChunk)
              .where('timestamp', isGreaterThanOrEqualTo: startTs)
              .orderBy('timestamp', descending: true)
              .limit(200),
        );
      }
    }
    return mergeQueryStreams(
      queries,
      debugLabel: 'KDS orders',
      onPartialError: onPartialError,
    );
  }

  static bool orderHasAnyBranch(
    Map<String, dynamic> data,
    Set<String> allowedBranchIds,
  ) {
    if (allowedBranchIds.isEmpty) return false;
    final raw = data['branchIds'];
    if (raw is Iterable) {
      for (final value in raw) {
        if (allowedBranchIds.contains(value.toString().trim())) return true;
      }
    }
    final legacy = data['branchId']?.toString().trim();
    return legacy != null &&
        legacy.isNotEmpty &&
        allowedBranchIds.contains(legacy);
  }
}
