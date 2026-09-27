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
  }) {
    if (queries.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }

    // BROADCAST: Multiple listeners (e.g. KDS StreamBuilder + StaleOrdersPanel
    // bottomsheet StreamBuilder) must be able to subscribe simultaneously.
    // A broadcast controller allows this without throwing
    // "Bad state: Stream has already been listened to."
    // The onCancel hook still cancels all underlying Firestore subscriptions
    // when the last listener unsubscribes.
    final controller =
        StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.broadcast();
    final latestSnapshots = <int, QuerySnapshot<Map<String, dynamic>>>{};
    final failedQueryIndexes = <int>{};
    final subscriptions =
        <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

    void emitMerged() {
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
      subscriptions.add(
        queries[i].snapshots().listen(
          (snapshot) {
            latestSnapshots[i] = snapshot;
            failedQueryIndexes.remove(i);
            emitMerged();
          },
          onError: (Object error, StackTrace stackTrace) {
            failedQueryIndexes.add(i);
            debugPrint('$debugLabel query $i failed: $error');
            if (latestSnapshots.isNotEmpty) {
              emitMerged();
              return;
            }
            if (failedQueryIndexes.length == queries.length &&
                !controller.isClosed) {
              controller.addError(error, stackTrace);
            }
          },
        ),
      );
    }

    // NOTE: onCancel fires when the last listener unsubscribes on a broadcast
    // controller, which is the correct lifecycle for cleanup.
    controller.onCancel = () async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    };

    return controller.stream;
  }

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      deliveryBoardOrdersStream(List<String> branchIds) {
    final cleanBranchIds = normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }

    final ordersRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );
    final queries = <Query<Map<String, dynamic>>>[];
    final branchChunks = chunks(cleanBranchIds, 10);
    final activeStatusChunks = chunks(activeOperationalStatuses, 10);
    final startOfShift = TimeUtils.getBusinessStartTimestamp();
    final endOfShift = TimeUtils.getBusinessEndTimestamp();

    for (final branchChunk in branchChunks) {
      // 1. Active operational orders of any age (pending, preparing, prepared, etc.)
      for (final statusChunk in activeStatusChunks) {
        queries.add(
          applyBranchFilter(ordersRef, branchChunk)
              .where('status', whereIn: statusChunk),
        );
      }
      // 2. All orders created during today's shift (brings completed/settled orders cleanly)
      queries.add(
        applyBranchFilter(ordersRef, branchChunk)
            .where('timestamp', isGreaterThanOrEqualTo: startOfShift)
            .where('timestamp', isLessThan: endOfShift),
      );
    }

    return mergeQueryStreams(
      queries,
      debugLabel: 'POS delivery board',
    );
  }

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      activeDineInOrdersStream(List<String> branchIds) {
    final cleanBranchIds = normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }
    final ordersRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );
    final queries = <Query<Map<String, dynamic>>>[];
    final startOfShift = TimeUtils.getBusinessStartTimestamp();
    final endOfShift = TimeUtils.getBusinessEndTimestamp();
    for (final branchChunk in chunks(cleanBranchIds, 10)) {
      // Support both canonical 'dine_in' and legacy/display 'Dine-In' variants
      for (final typeVariant in const [AppConstants.orderTypeDineIn, 'Dine-In']) {
        queries.add(
          applyBranchFilter(ordersRef, branchChunk)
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
          applyBranchFilter(ordersRef, branchChunk)
              .where('Order_type', isEqualTo: typeVariant)
              .where('status', whereIn: const [
                AppConstants.statusPaid,
                'completed',
              ])
              .where('timestamp', isGreaterThanOrEqualTo: startOfShift)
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
  }) {
    final cleanBranchIds = normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.value(
        const [],
      );
    }
    final ordersRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );
    final queries = <Query<Map<String, dynamic>>>[];
    for (final branchChunk in chunks(cleanBranchIds, 10)) {
      // Q1: Active orders within the selected date range.
      // A "pending" order from yesterday appears in "Yesterday" view here,
      // not in "Today" — respects the date filter the user selected.
      queries.add(
        applyBranchFilter(ordersRef, branchChunk)
            .where('status', whereIn: const [
          AppConstants.statusPending,
          AppConstants.statusPreparing,
          AppConstants.statusPrepared,
          AppConstants.statusServed,
          AppConstants.statusNeedsAssignment,
          AppConstants.statusRiderAssigned,
          'placed',
          'accepted',
          'waiting_payment',
          'open',
          'ready',
        ]).where(
          'timestamp',
          isGreaterThanOrEqualTo: Timestamp.fromDate(dateStart),
        ),
      );
      // Q1_stale: Safety net — catches any active (unresolved) order that is
      // OLDER than the current dateStart window.  Without this, a 10-day-old
      // "pending" order would be invisible in every date-filter tab and staff
      // would have no way to cancel it or free the table.
      // mergeQueryStreams deduplicates by doc ID so there is no double-display.
      queries.add(
        applyBranchFilter(ordersRef, branchChunk)
            .where('status', whereIn: const [
          AppConstants.statusPending,
          AppConstants.statusPreparing,
          AppConstants.statusPrepared,
          AppConstants.statusServed,
          AppConstants.statusNeedsAssignment,
          AppConstants.statusRiderAssigned,
          'placed',
          'accepted',
          'waiting_payment',
          'open',
          'ready',
        ]).where(
          'timestamp',
          isLessThan: Timestamp.fromDate(dateStart),
        ),
      );
      // Q2: Served, Cancelled, Paid, Collected, or PickedUp orders from the selected date range (history & recall).
      queries.add(
        applyBranchFilter(ordersRef, branchChunk)
            .where('status', whereIn: const [
          AppConstants.statusServed,
          AppConstants.statusCancelled,
          AppConstants.statusPaid,
          AppConstants.statusCollected,
          AppConstants.statusPickedUp,
        ]).where(
          'timestamp',
          isGreaterThanOrEqualTo: Timestamp.fromDate(dateStart),
        ),
      );
    }
    return mergeQueryStreams(queries, debugLabel: 'KDS orders');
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
