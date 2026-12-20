// lib/services/pos/bulk_order_service.dart
// Industry-grade Firestore service for Event / Bulk Order management.
// Handles ingredient pre-reservation so event stock is locked before the event date.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import '../../constants.dart';
import '../../Screens/management/table_data_utils.dart';
import '../../Widgets/TimeUtils.dart';
import '../ingredients/ingredient_service.dart';
import 'bulk_order_model.dart';
import '../inventory/dish_stock_service.dart';
import 'reservation_model.dart';
import 'reservation_service.dart';

/// Represents a single overlapping reservation, bulk booking, or live table
/// blocker detected for a candidate table and event time window.
class BulkOrderTableConflict {
  const BulkOrderTableConflict({
    required this.tableId,
    required this.tableName,
    required this.sourceType,
    required this.sourceLabel,
    required this.customerName,
    this.eventName,
    required this.windowStart,
    required this.windowEnd,
    this.bookingId,
  });

  final String tableId;
  final String tableName;

  /// `'reservation'`, `'bulk_order'`, or `'table_status'`
  final String sourceType;
  final String sourceLabel;
  final String customerName;
  final String? eventName;
  final DateTime windowStart;
  final DateTime windowEnd;
  final String? bookingId;

  String get windowDisplay =>
      '${BulkOrder.formatClockTime(TimeUtils.getRestaurantTime(windowStart))} – '
      '${BulkOrder.formatClockTime(TimeUtils.getRestaurantTime(windowEnd))}';

  String get summary {
    final title = (eventName != null && eventName!.trim().isNotEmpty)
        ? '${eventName!.trim()} ($customerName)'
        : customerName;
    return '$tableName overlaps with $sourceLabel: $title · $windowDisplay';
  }
}

class BulkOrderTableSuggestion {
  const BulkOrderTableSuggestion({
    required this.tableIds,
    required this.tableNames,
    required this.totalSeats,
  });

  final List<String> tableIds;
  final List<String> tableNames;
  final int totalSeats;

  String get label => tableNames.length > 1
      ? '${tableNames.join(' + ')} ($totalSeats seats)'
      : '${tableNames.first}${totalSeats > 0 ? ' ($totalSeats seats)' : ''}';
}

class BulkOrderTableConflictReport {
  const BulkOrderTableConflictReport({
    required this.conflicts,
    required this.conflictsByTableId,
    required this.freeTableSuggestions,
    this.combinedSuggestion,
  });

  final List<BulkOrderTableConflict> conflicts;
  final Map<String, List<BulkOrderTableConflict>> conflictsByTableId;
  final List<BulkOrderTableSuggestion> freeTableSuggestions;
  final BulkOrderTableSuggestion? combinedSuggestion;

  bool get hasConflict => conflicts.isNotEmpty;
}

class BulkOrderTableConflictException implements Exception {
  const BulkOrderTableConflictException({
    required this.report,
    required this.eventStart,
    required this.eventEnd,
  });

  final BulkOrderTableConflictReport report;
  final DateTime eventStart;
  final DateTime eventEnd;

  @override
  String toString() {
    if (report.conflicts.isEmpty) {
      return 'Selected table is not available for this event time window.';
    }
    return report.conflicts.map((c) => c.summary).join('\n');
  }
}

/// Indicates that the order was confirmed, but its linked table booking could
/// not be synchronized. Retrying confirmation is safe and will retry the sync.
class BulkOrderReservationSyncException implements Exception {
  const BulkOrderReservationSyncException({
    required this.orderId,
    required this.cause,
    this.isConfirmed = false,
  });

  final String orderId;
  final Object cause;
  final bool isConfirmed;

  @override
  String toString() => isConfirmed
      ? 'Bulk order $orderId was confirmed, but its reservation could not be '
          'synchronized: $cause'
      : 'Bulk order $orderId was saved, but its reservation could not be '
          'synchronized: $cause';
}

class BulkOrderService {
  static const String _bulkOrdersSubcollection = 'bulkOrders';
  static const String _branchCollection = AppConstants.collectionBranch;
  static const String _menuItemsCollection = AppConstants.collectionMenuItems;
  static const String _recipesCollection = AppConstants.collectionRecipes;

  /// Normalizes legacy UI lines into immutable V2 line identities.  A line ID
  /// is generated once, persisted on the draft, then retained for all later
  /// confirmation, transfer, amendment and fulfillment operations.
  List<BulkOrderLineItem> _ensureLineIds(
    List<BulkOrderLineItem> lines, {
    List<BulkOrderLineItem> existing = const [],
  }) {
    final existingByMenu = <String, List<String>>{};
    for (final line in existing) {
      final id = line.lineId?.trim() ?? '';
      if (id.isEmpty) continue;
      existingByMenu.putIfAbsent(line.menuItemId, () => <String>[]).add(id);
    }
    final usedExisting = <String, int>{};
    return lines.asMap().entries.map((entry) {
      final index = entry.key;
      final line = entry.value;
      final explicit = line.lineId?.trim() ?? '';
      if (explicit.isNotEmpty) return line;
      final candidates = existingByMenu[line.menuItemId] ?? const <String>[];
      final candidateIndex = usedExisting[line.menuItemId] ?? 0;
      if (candidateIndex < candidates.length) {
        usedExisting[line.menuItemId] = candidateIndex + 1;
        return line.copyWith(lineId: candidates[candidateIndex]);
      }
      final safeMenuId = line.menuItemId
          .replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_')
          .replaceAll(RegExp(r'_+'), '_');
      return line.copyWith(lineId: 'line_${index + 1}_$safeMenuId');
    }).toList(growable: false);
  }

  /// Creates the immutable per-line recipe claim consumed by the V2 server.
  /// The aggregate reservation remains for compatibility; this plan is the
  /// exact source for partial transfer releases and atomic fulfillment.
  Future<Map<String, dynamic>> _buildFulfillmentV2Plan({
    required List<BulkOrderLineItem> lineItems,
    required String branchId,
    required DateTime eventDate,
  }) async {
    const int schemaVersion = 2;
    final snapshotAt = Timestamp.fromDate(TimeUtils.nowQatar());
    final lines = <Map<String, dynamic>>[];
    for (final line in lineItems) {
      final lineId = line.lineId?.trim() ?? '';
      if (lineId.isEmpty) {
        throw StateError('Every bulk-order line must have a stable line ID.');
      }
      // Compute this line alone so ingredients remain attributable when the
      // same ingredient occurs in several dishes.
      final bom = await _computeIngredientBom(
        [line],
        branchId,
        eventDate: eventDate,
      );
      final claims = bom.reservations.map((reservation) {
        final perPortion = line.quantity <= 0
            ? 0.0
            : double.parse(
                (reservation.totalQty / line.quantity).toStringAsFixed(6));
        return {
          ...reservation.toMap(),
          'quantityPerPortion': perPortion,
        };
      }).toList(growable: false);
      lines.add({
        'lineId': lineId,
        'menuItemId': line.menuItemId,
        'menuItemName': line.menuItemName,
        if (line.recipeId != null && line.recipeId!.isNotEmpty)
          'recipeId': line.recipeId,
        'orderedQty': line.quantity.toDouble(),
        'quantity': line.quantity.toDouble(),
        'unitPrice': line.unitPrice,
        'plannedTransferQty': 0.0,
        'receivedQty': 0.0,
        'localProducedQty': 0.0,
        'rawReleasedQty': 0.0,
        'consumedAllocatedQty': 0.0,
        'rawConsumedQty': 0.0,
        'ingredientClaims': claims,
        'recipeSnapshotAt': snapshotAt,
      });
    }
    return {
      'version': schemaVersion,
      'lines': lines,
      'createdAt': snapshotAt,
      'updatedAt': snapshotAt,
    };
  }
  static const String _ingredientsCollection =
      AppConstants.collectionIngredients;

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseFunctions _functions = FirebaseFunctions.instance;

  Future<Map<String, dynamic>> _callBulkV2(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final result = await _functions.httpsCallable(name).call(payload);
    final data = result.data;
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return const <String, dynamic>{};
  }

  String _bulkV2OperationId(String action, String branchId, String orderId) =>
      'bulk_v2_${action}_${branchId}_$orderId';

  // ── Operation Locks (Prevents concurrent duplicate requests on network lag) ──
  final Set<String> _activeOperationKeys = <String>{};

  bool _tryAcquireLock(String key) {
    if (_activeOperationKeys.contains(key)) return false;
    _activeOperationKeys.add(key);
    return true;
  }

  void _releaseLock(String key) {
    _activeOperationKeys.remove(key);
  }

  // ── Audit Logs Subcollection ────────────────────────────────────────────────
  Future<void> _logReservationAuditRecord({
    required String branchId,
    required String action,
    required String actor,
    required Map<String, dynamic> details,
  }) async {
    try {
      final cleanBranchId = branchId.trim();
      if (cleanBranchId.isEmpty) return;
      await _db
          .collection(_branchCollection)
          .doc(cleanBranchId)
          .collection('reservation_audit_logs')
          .add({
        'action': action,
        'actor': actor,
        'timestamp': FieldValue.serverTimestamp(),
        'details': details,
      });
    } catch (e) {
      debugPrint('BulkOrderService: Failed to log reservation audit record: $e');
    }
  }

  /// Commits batched writes in chunks of at most [chunkSize] operations (default 400),
  /// strictly honoring Cloud Firestore's 500-operation limit per WriteBatch.
  Future<void> _commitBatchChunks(List<void Function(WriteBatch batch)> operations) async {
    const chunkSize = 400;
    for (var i = 0; i < operations.length; i += chunkSize) {
      final batch = _db.batch();
      final end = (i + chunkSize < operations.length) ? i + chunkSize : operations.length;
      for (var j = i; j < end; j++) {
        operations[j](batch);
      }
      await batch.commit();
    }
  }

  /// Stream recent reservation audit logs for a branch (newest first).
  Stream<List<Map<String, dynamic>>> streamReservationAuditLogs(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value([]);
    return _db
        .collection(_branchCollection)
        .doc(cleanBranchId)
        .collection('reservation_audit_logs')
        .orderBy('timestamp', descending: true)
        .limit(20)
        .snapshots()
        .map((snap) => snap.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList());
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  /// Background Auto-Sanitize Job:
  /// Periodically auto-reconciles stock locks for a branch if not sanitized within [cooldownHours].
  /// Silently cleans orphan locks and past-due confirmed reservations without blocking UI.
  Future<bool> autoSanitizeBranchReservations(String branchId, {int cooldownHours = 6}) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return false;

    try {
      final branchSnap = await _branchRef(cleanBranchId).get();
      final data = branchSnap.data() ?? {};
      final lastSanitize = _safeDate(data['lastAutoSanitizeAt']);

      if (lastSanitize != null) {
        final hoursSince = TimeUtils.nowQatar().difference(lastSanitize).inHours;
        if (hoursSince < cooldownHours) {
          return false; // Skip, recently sanitized
        }
      }

      // 1. Release past-due confirmed orders
      final releasedPastDue = await releaseAllStalePastDueReservations(
        branchId: cleanBranchId,
        actor: 'AutoSanitizeJob',
      );

      // 2. Recalculate ground-truth locks
      final result = await recalculateBranchReservations(cleanBranchId);

      // 3. Mark lastAutoSanitizeAt
      await _branchRef(cleanBranchId).set({
        'lastAutoSanitizeAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      final cleanedDocs = (result['cleanedIngredientDocsCount'] as int?) ?? 0;
      if (releasedPastDue > 0 || cleanedDocs > 0) {
        await _logReservationAuditRecord(
          branchId: cleanBranchId,
          action: 'auto_sanitize_rebuild',
          actor: 'System AutoSanitizeJob',
          details: {
            'releasedPastDueOrders': releasedPastDue,
            'cleanedIngredientDocsCount': cleanedDocs,
            'reservedIngredientsCount': result['reservedIngredientsCount'],
          },
        );
      }
      return true;
    } catch (e) {
      debugPrint('BulkOrderService: autoSanitizeBranchReservations error: $e');
      return false;
    }
  }

  // ── Collection Refs ─────────────────────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _bulkOrdersRef(String branchId) =>
      _db
          .collection(_branchCollection)
          .doc(branchId)
          .collection(_bulkOrdersSubcollection);

  DocumentReference<Map<String, dynamic>> _branchRef(String branchId) =>
      _db.collection(_branchCollection).doc(branchId);

  /// Allocate the ID before writing so a retry can safely resume the same
  /// draft even if the network fails after Firestore committed the write.
  String newBulkOrderId(String branchId) => _bulkOrdersRef(branchId).doc().id;

  static List<String> _resolveTableIds(List<String>? tableIds, String? tableId) {
    final list = (tableIds != null && tableIds.isNotEmpty)
        ? tableIds
        : (tableId != null && tableId.trim().isNotEmpty
            ? <String>[tableId.trim()]
            : const <String>[]);
    return list
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }

  static DateTime _restaurantMoment(DateTime value) =>
      TimeUtils.getRestaurantTime(value);

  static String _tableDisplayName(String tableId, dynamic rawTable) {
    if (rawTable is Map) {
      final name = rawTable['name']?.toString().trim() ?? '';
      if (name.isNotEmpty) return name;
    }
    return 'Table $tableId';
  }

  static int _tableSeats(dynamic rawTable) {
    if (rawTable is Map) {
      return TableDataUtils.parseSeats(
            rawTable['seats'] ?? rawTable['capacity'] ?? rawTable['seatCount'],
          ) ??
          0;
    }
    return 0;
  }

  /// Pure conflict evaluator across upcoming/seated reservations, active/draft
  /// bulk bookings, and immediate live floor holds.
  static BulkOrderTableConflictReport evaluateTableConflicts({
    required Map<String, dynamic> branchTables,
    required Iterable<TableReservation> reservations,
    required Iterable<BulkOrder> bulkOrders,
    required List<String> selectedTableIds,
    required DateTime eventDate,
    int eventDurationMinutes = 180,
    int setupBufferMinutes = 0,
    int partySize = 1,
    String? excludeOrderId,
    DateTime? now,
  }) {
    final normalizedEventStart = _restaurantMoment(eventDate);
    final normalizedDuration = eventDurationMinutes.clamp(15, 720);
    final normalizedBuffer = setupBufferMinutes.clamp(0, 360);
    final blockStart =
        normalizedEventStart.subtract(Duration(minutes: normalizedBuffer));
    final blockMinutes =
        (normalizedBuffer + normalizedDuration).clamp(15, 1440);
    final current = _restaurantMoment(now ?? TimeUtils.nowQatar());
    final cleanExclude = excludeOrderId?.trim();
    final isImmediateWindow = ReservationService.shouldHoldTableWindow(
      blockStart,
      now: current,
      durationMinutes: blockMinutes,
    );

    final conflictsByTableId = <String, List<BulkOrderTableConflict>>{};

    for (final entry in branchTables.entries) {
      final tid = entry.key.trim();
      if (tid.isEmpty) continue;
      final tData = entry.value is Map
          ? Map<String, dynamic>.from(entry.value as Map)
          : <String, dynamic>{};
      final tName = _tableDisplayName(tid, tData);
      final tableConflicts = <BulkOrderTableConflict>[];

      if (isImmediateWindow) {
        final tStatus = (tData['status'] ?? 'available').toString().toLowerCase();
        final holderId = tData['reservationId']?.toString().trim() ?? '';
        final occupiedResId =
            tData['occupiedReservationId']?.toString().trim() ?? '';
        if (tStatus == 'occupied' &&
            (cleanExclude == null || occupiedResId != cleanExclude)) {
          tableConflicts.add(BulkOrderTableConflict(
            tableId: tid,
            tableName: tName,
            sourceType: 'table_status',
            sourceLabel: 'Occupied Table',
            customerName: 'Current guests',
            windowStart: current,
            windowEnd: current.add(const Duration(minutes: 60)),
          ));
        } else if (tStatus == 'dirty') {
          tableConflicts.add(BulkOrderTableConflict(
            tableId: tid,
            tableName: tName,
            sourceType: 'table_status',
            sourceLabel: 'Needs Cleaning',
            customerName: 'Cleaning required',
            windowStart: current,
            windowEnd: current.add(const Duration(minutes: 15)),
          ));
        } else if (tStatus == 'reserved' &&
            holderId.isNotEmpty &&
            (cleanExclude == null || holderId != cleanExclude)) {
          final holder = tData['reservationCustomer']?.toString().trim();
          tableConflicts.add(BulkOrderTableConflict(
            tableId: tid,
            tableName: tName,
            sourceType: 'table_status',
            sourceLabel: 'Held Reservation',
            customerName:
                (holder != null && holder.isNotEmpty) ? holder : 'Reserved guest',
            windowStart: blockStart,
            windowEnd: blockStart.add(Duration(minutes: blockMinutes)),
            bookingId: holderId,
          ));
        }
      }

      for (final res in reservations) {
        if (cleanExclude != null &&
            cleanExclude.isNotEmpty &&
            (res.id == cleanExclude || res.bookingId == cleanExclude)) {
          continue;
        }
        if (!res.isUpcoming && !res.isSeated) continue;
        if (!res.effectiveTableIds.contains(tid)) continue;
        if (ReservationService.windowsOverlap(
          firstStart: blockStart,
          firstDurationMinutes: blockMinutes,
          secondStart: res.dateTime,
          secondDurationMinutes: res.durationMinutes,
        )) {
          tableConflicts.add(BulkOrderTableConflict(
            tableId: tid,
            tableName: tName,
            sourceType: res.bookingType == 'bulk_order'
                ? 'bulk_order'
                : 'reservation',
            sourceLabel: res.bookingType == 'bulk_order'
                ? 'Bulk Event'
                : 'Table Reservation',
            customerName: res.customerName,
            eventName: res.eventName,
            windowStart: res.displayStartTime,
            windowEnd: _restaurantMoment(res.endTime),
            bookingId: res.id,
          ));
        }
      }

      for (final bo in bulkOrders) {
        if (cleanExclude != null && cleanExclude.isNotEmpty && bo.id == cleanExclude) {
          continue;
        }
        if (bo.isCancelled || bo.isFulfilled) continue;
        if (!bo.effectiveTableIds.contains(tid)) continue;
        if (tableConflicts.any((c) => c.bookingId == bo.id)) continue;
        if (ReservationService.windowsOverlap(
          firstStart: blockStart,
          firstDurationMinutes: blockMinutes,
          secondStart: bo.effectiveBlockStartDate,
          secondDurationMinutes: bo.effectiveBlockDurationMinutes,
        )) {
          tableConflicts.add(BulkOrderTableConflict(
            tableId: tid,
            tableName: tName,
            sourceType: 'bulk_order',
            sourceLabel:
                bo.isDraft ? 'Draft Bulk Event' : 'Confirmed Bulk Event',
            customerName: bo.customerName,
            eventName: bo.eventName,
            windowStart: bo.restaurantEventDate,
            windowEnd: bo.eventEndDate,
            bookingId: bo.id,
          ));
        }
      }

      if (tableConflicts.isNotEmpty) {
        conflictsByTableId[tid] = tableConflicts;
      }
    }

    final cleanSelected = selectedTableIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList();
    final selectedConflicts = <BulkOrderTableConflict>[];
    for (final tid in cleanSelected) {
      if (!branchTables.containsKey(tid)) {
        selectedConflicts.add(BulkOrderTableConflict(
          tableId: tid,
          tableName: 'Table $tid',
          sourceType: 'table_missing',
          sourceLabel: 'Unavailable Table',
          customerName: 'Removed from branch floor plan',
          windowStart: blockStart,
          windowEnd: blockStart.add(Duration(minutes: blockMinutes)),
        ));
        continue;
      }
      final items = conflictsByTableId[tid];
      if (items != null) selectedConflicts.addAll(items);
    }

    final freeCandidates = <BulkOrderTableSuggestion>[];
    for (final entry in branchTables.entries) {
      final tid = entry.key.trim();
      if (tid.isEmpty || conflictsByTableId.containsKey(tid)) continue;
      freeCandidates.add(BulkOrderTableSuggestion(
        tableIds: [tid],
        tableNames: [_tableDisplayName(tid, entry.value)],
        totalSeats: _tableSeats(entry.value),
      ));
    }
    freeCandidates.sort((a, b) {
      final aFits = a.totalSeats >= partySize;
      final bFits = b.totalSeats >= partySize;
      if (aFits != bFits) return aFits ? -1 : 1;
      if (aFits && bFits) return a.totalSeats.compareTo(b.totalSeats);
      return b.totalSeats.compareTo(a.totalSeats);
    });

    BulkOrderTableSuggestion? combined;
    if (freeCandidates.isNotEmpty &&
        !freeCandidates.any((s) => s.totalSeats >= partySize) &&
        partySize > 1) {
      final pickedIds = <String>[];
      final pickedNames = <String>[];
      int seatsSum = 0;
      for (final cand in freeCandidates) {
        pickedIds.addAll(cand.tableIds);
        pickedNames.addAll(cand.tableNames);
        seatsSum += cand.totalSeats;
        if (seatsSum >= partySize || pickedIds.length >= 12) break;
      }
      if (pickedIds.length > 1 && seatsSum >= partySize) {
        combined = BulkOrderTableSuggestion(
          tableIds: pickedIds,
          tableNames: pickedNames,
          totalSeats: seatsSum,
        );
      }
    }

    return BulkOrderTableConflictReport(
      conflicts: selectedConflicts,
      conflictsByTableId: conflictsByTableId,
      freeTableSuggestions: freeCandidates,
      combinedSuggestion: combined,
    );
  }

  Future<BulkOrderTableConflictReport> checkTableConflicts({
    required String branchId,
    required List<String> tableIds,
    required DateTime eventDate,
    int eventDurationMinutes = 180,
    int setupBufferMinutes = 0,
    int partySize = 1,
    String? excludeOrderId,
  }) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      return const BulkOrderTableConflictReport(
        conflicts: [],
        conflictsByTableId: {},
        freeTableSuggestions: [],
      );
    }

    final results = await Future.wait([
      _branchRef(cleanBranchId).get(),
      _db
          .collection(_branchCollection)
          .doc(cleanBranchId)
          .collection('reservations')
          .where('status', whereIn: ['upcoming', 'seated'])
          .limit(300)
          .get(),
      _bulkOrdersRef(cleanBranchId)
          .where('status', whereIn: ['draft', 'confirmed'])
          .limit(300)
          .get(),
    ]);

    final branchSnap = results[0] as DocumentSnapshot<Map<String, dynamic>>;
    final resSnap = results[1] as QuerySnapshot<Map<String, dynamic>>;
    final boSnap = results[2] as QuerySnapshot<Map<String, dynamic>>;

    final branchData = branchSnap.data() ?? {};
    final tCap = branchData['Tables'];
    final dIn = branchData['DineInTables'];
    final tLow = branchData['tables'];
    final rawTables = (tCap is Map && tCap.isNotEmpty)
        ? tCap
        : ((dIn is Map && dIn.isNotEmpty)
            ? dIn
            : (tLow ?? tCap ?? dIn));
    final tables = rawTables is Map
        ? rawTables.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    final reservations =
        resSnap.docs.map(TableReservation.fromFirestore).toList();
    final bulkOrders = boSnap.docs.map(BulkOrder.fromFirestore).toList();

    return evaluateTableConflicts(
      branchTables: tables,
      reservations: reservations,
      bulkOrders: bulkOrders,
      selectedTableIds: tableIds,
      eventDate: eventDate,
      eventDurationMinutes: eventDurationMinutes,
      setupBufferMinutes: setupBufferMinutes,
      partySize: partySize,
      excludeOrderId: excludeOrderId,
    );
  }

  Future<void> _assertTablesAvailableOrThrow({
    required String branchId,
    required List<String> tableIds,
    required DateTime eventDate,
    required int eventDurationMinutes,
    required int setupBufferMinutes,
    required int partySize,
    String? excludeOrderId,
  }) async {
    if (tableIds.isEmpty) return;
    final report = await checkTableConflicts(
      branchId: branchId,
      tableIds: tableIds,
      eventDate: eventDate,
      eventDurationMinutes: eventDurationMinutes,
      setupBufferMinutes: setupBufferMinutes,
      partySize: partySize,
      excludeOrderId: excludeOrderId,
    );
    if (report.hasConflict) {
      final start = _restaurantMoment(eventDate);
      final end =
          start.add(Duration(minutes: eventDurationMinutes.clamp(15, 720)));
      throw BulkOrderTableConflictException(
        report: report,
        eventStart: start,
        eventEnd: end,
      );
    }
  }

  Future<void> _syncOrderReservation(
    BulkOrder order, {
    required bool isConfirmed,
  }) async {
    try {
      await ReservationService().syncBulkOrderReservation(
        branchId: order.branchId,
        bulkOrderId: order.id,
        eventName: order.eventName,
        tableId: order.tableId,
        tableName: order.tableName,
        tableIds: order.effectiveTableIds,
        tableNames: order.effectiveTableNames,
        customerName: order.customerName,
        customerPhone: order.customerPhone,
        partySize: order.partySize,
        eventDate: order.restaurantEventDate,
        bulkOrderStatus: order.status,
        createdBy: order.createdBy,
        setupBufferMinutes: order.setupBufferMinutes,
        eventDurationMinutes: order.eventDurationMinutes,
      );
    } catch (error) {
      throw BulkOrderReservationSyncException(
        orderId: order.id,
        cause: error,
        isConfirmed: isConfirmed,
      );
    }
  }

  Map<String, dynamic> _depositPaymentRecord({
    required double amount,
    required String recordedBy,
    String? paymentMethod,
    String? registerSessionId,
    String? receiptNumber,
  }) {
    final method = paymentMethod ?? 'advance_deposit';
    return {
      'type': 'advance_deposit',
      'method': method,
      'paymentMethod': method,
      if (registerSessionId != null && registerSessionId.isNotEmpty)
        'registerSessionId': registerSessionId,
      if (receiptNumber != null && receiptNumber.isNotEmpty)
        'receiptNumber': receiptNumber,
      'amount': double.parse(amount.toStringAsFixed(2)),
      'appliedAmount': double.parse(amount.toStringAsFixed(2)),
      'change': 0,
      'recordedBy': recordedBy,
      'timestamp': Timestamp.now(),
      'createdAt': Timestamp.now(),
    };
  }

  // ── Streams ─────────────────────────────────────────────────────────────────

  /// Stream all bulk orders for a branch, newest first.
  Stream<List<BulkOrder>> streamBulkOrders(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value(const []);
    return _bulkOrdersRef(cleanBranchId)
        .orderBy('eventDate', descending: false)
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => BulkOrder.fromFirestore(d)).toList());
  }

  /// Stream only upcoming confirmed bulk orders (for ingredient reservation display).
  Stream<List<BulkOrder>> streamConfirmedUpcoming(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value(const []);
    return _bulkOrdersRef(cleanBranchId)
        .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
        .snapshots()
        .map((snap) => snap.docs.map((d) => BulkOrder.fromFirestore(d)).toList()
          ..sort((a, b) => a.eventDate.compareTo(b.eventDate)));
  }

  /// Stream branch document data (for live floor tables & branch metadata).
  Stream<Map<String, dynamic>> streamBranchDocument(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value(const {});
    return _branchRef(cleanBranchId)
        .snapshots()
        .map((snap) => snap.data() ?? const <String, dynamic>{});
  }

  /// Stream upcoming/seated table reservations for a branch (used for table overlap checks).
  Stream<List<TableReservation>> streamActiveFloorReservations(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value(const []);
    return _db
        .collection(_branchCollection)
        .doc(cleanBranchId)
        .collection('reservations')
        .where('status', whereIn: ['upcoming', 'seated'])
        .limit(300)
        .snapshots()
        .map((snap) => snap.docs.map(TableReservation.fromFirestore).toList());
  }

  /// Stream active menu item snapshots assigned to [branchId].
  Stream<QuerySnapshot<Map<String, dynamic>>> streamBranchMenuItems(
      String branchId) {
    return _db
        .collection(_menuItemsCollection)
        .where('branchIds', arrayContains: branchId.trim())
        .snapshots();
  }

  /// Fetch raw ingredient docs for preview badges.
  Future<Map<String, Map<String, dynamic>>> getIngredientDocsByIds(
    List<String> ingredientIds,
  ) async {
    final ids = ingredientIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return const {};
    final snaps = await Future.wait(
      ids.map((id) => _db.collection(_ingredientsCollection).doc(id).get()),
    );
    final result = <String, Map<String, dynamic>>{};
    for (final snap in snaps) {
      if (snap.exists && snap.data() != null) {
        result[snap.id] = snap.data()!;
      }
    }
    return result;
  }

  /// Fetches ongoing / active bulk orders for a branch (confirmed and draft),
  /// sorted by eventDate ascending. Used for transfer linking dropdowns and dispatch.
  Future<List<BulkOrder>> getActiveBulkOrders(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return [];

    try {
      final snap = await _bulkOrdersRef(cleanBranchId)
          .where('status', whereIn: [
            BulkOrderStatus.confirmed.firestoreValue,
            BulkOrderStatus.draft.firestoreValue,
          ])
          .get();
      final orders = snap.docs.map((d) => BulkOrder.fromFirestore(d)).toList();
      orders.sort((a, b) => a.eventDate.compareTo(b.eventDate));
      return orders;
    } catch (e) {
      debugPrint('BulkOrderService.getActiveBulkOrders whereIn failed, falling back: $e');
      try {
        final snap = await _bulkOrdersRef(cleanBranchId).get();
        final orders = snap.docs
            .map((d) => BulkOrder.fromFirestore(d))
            .where((o) => !o.isCancelled && !o.isFulfilled)
            .toList();
        orders.sort((a, b) => a.eventDate.compareTo(b.eventDate));
        return orders;
      } catch (err) {
        debugPrint('BulkOrderService.getActiveBulkOrders fallback failed: $err');
        return [];
      }
    }
  }

  /// Automatically adjusts reservations when finished dish portions from a
  /// Central Kitchen transfer are received at the destination branch.
  /// 1. Unfreezes the raw ingredient reservations on the branch document for
  ///    the received dishes, since the dishes are already prepared.
  /// 2. Records the transferred portions on the bulk order document.
  Future<void> onTransferredDishReceived({
    required String branchId,
    required String bulkOrderId,
    required String menuItemId,
    required double receivedPortions,
    required String transferId,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanOrderId.isEmpty || receivedPortions <= 0) return;

    try {
      final orderRef = _bulkOrdersRef(cleanBranchId).doc(cleanOrderId);
      final orderSnap = await orderRef.get();
      if (!orderSnap.exists) {
        debugPrint('BulkOrderService.onTransferredDishReceived: Order $cleanOrderId not found');
        return;
      }

      // Fetch recipe for menuItemId to compute ingredients to unfreeze
      final menuSnap = await _db.collection(_menuItemsCollection).doc(menuItemId).get();
      String recipeId = '';
      if (menuSnap.exists) {
        recipeId = (menuSnap.data()?['recipeId'] ?? '').toString().trim();
      }

      DocumentSnapshot<Map<String, dynamic>>? recipeSnap;
      if (recipeId.isNotEmpty) {
        recipeSnap = await _db.collection(_recipesCollection).doc(recipeId).get();
      }
      if (recipeSnap == null || !recipeSnap.exists) {
        final fallback = await _db
            .collection(_recipesCollection)
            .where('linkedMenuItemId', isEqualTo: menuItemId)
            .where('isActive', isEqualTo: true)
            .limit(1)
            .get();
        if (fallback.docs.isNotEmpty) recipeSnap = fallback.docs.first;
      }

      final branchRef = _branchRef(cleanBranchId);

      await _db.runTransaction((txn) async {
        final bSnap = await txn.get(branchRef);
        final bData = bSnap.data() ?? {};
        final rawRes = (bData['bulkIngredientReservations'] as Map?)?.cast<String, dynamic>() ?? {};

        final branchUpdates = <String, dynamic>{};

        if (recipeSnap != null && recipeSnap.exists) {
          final recipeData = recipeSnap.data() ?? {};
          final rawIngredients = recipeData['ingredients'] as List? ?? [];
          for (final ri in rawIngredients) {
            if (ri is! Map) continue;
            final ingId = (ri['ingredientId'] ?? '').toString().trim();
            final qty = _safeDouble(ri['quantity']) * receivedPortions;
            if (ingId.isNotEmpty && qty > 0) {
              final current = _safeDouble(rawRes[ingId]);
              final newVal = double.parse((current - qty).clamp(0.0, double.infinity).toStringAsFixed(4));
              branchUpdates['bulkIngredientReservations.$ingId'] = newVal;
            }
          }
        }

        txn.set(orderRef, {
          'transferredPortions.$menuItemId': FieldValue.increment(receivedPortions),
          'receivedTransferIds': FieldValue.arrayUnion([transferId]),
          'lastDishReceivedAt': FieldValue.serverTimestamp(),
          'lastUpdated': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));

        if (branchUpdates.isNotEmpty) {
          txn.update(branchRef, branchUpdates);
        }
      });

      debugPrint('✅ BulkOrderService.onTransferredDishReceived: Unfroze ingredient reservations for $receivedPortions portions of $menuItemId in bulk order $cleanOrderId');
    } catch (e) {
      debugPrint('BulkOrderService.onTransferredDishReceived error: $e');
    }
  }

  // ── Ingredient BOM Computation ───────────────────────────────────────────────

  /// Resolve ingredient reservations for a list of line items.
  /// Looks up each menu item → recipe → ingredients and accumulates totals.
  /// Classifies perishable ingredients: if shelf life < days-to-event, the
  /// reservation is deferred (not locked) and a procurement schedule is created.
  Future<_BomResult> _computeIngredientBom(
    List<BulkOrderLineItem> lineItems,
    String branchId, {
    String? orderId,
    DateTime? eventDate,
    List<BulkIngredientReservation>? oldReservations,
  }) async {
    final Map<String, _IngAccum> accum = {};
    final eventRestaurantTime =
        eventDate == null ? null : TimeUtils.getRestaurantTime(eventDate);
    final todayRestaurantTime = TimeUtils.nowQatar();
    final int daysUntilEvent = eventRestaurantTime == null
        ? 0
        : DateTime.utc(
                eventRestaurantTime.year,
                eventRestaurantTime.month,
                eventRestaurantTime.day,
              )
              .difference(DateTime.utc(
                todayRestaurantTime.year,
                todayRestaurantTime.month,
                todayRestaurantTime.day,
              ))
              .inDays;

    for (final item in lineItems) {
      if (item.menuItemId.isEmpty || item.quantity <= 0) continue;

      // 1. Fetch menu item to get recipeId
      final menuSnap =
          await _db.collection(_menuItemsCollection).doc(item.menuItemId).get();
      if (!menuSnap.exists) {
        throw StateError('Menu item "${item.menuItemName}" no longer exists.');
      }

      final menuData = menuSnap.data()!;
      final activeRaw = menuData['isActive'] ?? menuData['isAvailable'];
      final isActive = activeRaw is bool
          ? activeRaw
          : activeRaw == null ||
              activeRaw.toString().trim().toLowerCase() != 'false';
      if (!isActive) {
        throw StateError(
          'Menu item "${item.menuItemName}" is inactive and cannot be used for a bulk order.',
        );
      }
      var recipeId = (item.recipeId?.trim().isNotEmpty == true)
          ? item.recipeId!
          : (menuData['recipeId']?.toString().trim() ?? '');

      // 2. Fetch recipe
      DocumentSnapshot<Map<String, dynamic>>? recipeSnap;
      if (recipeId.isNotEmpty) {
        recipeSnap =
            await _db.collection(_recipesCollection).doc(recipeId).get();
        if (!recipeSnap.exists) recipeSnap = null;
      }

      // Fallback: look up recipe by linkedMenuItemId
      if (recipeSnap == null) {
        final fallback = await _db
            .collection(_recipesCollection)
            .where('linkedMenuItemId', isEqualTo: item.menuItemId)
            .where('isActive', isEqualTo: true)
            .limit(1)
            .get();
        if (fallback.docs.isNotEmpty) recipeSnap = fallback.docs.first;
      }

      if (recipeSnap == null) {
        throw StateError(
          'Menu item "${item.menuItemName}" has no active recipe. Add a recipe before confirming a bulk order.',
        );
      }

      final double existingPremadeStock = orderId != null 
          ? DishStockService.getBulkOrderStockFromData(menuData, branchId, orderId)
          : 0.0;
      final double effectiveQuantity = (item.quantity - existingPremadeStock).clamp(0.0, double.infinity);

      if (effectiveQuantity <= 0) continue; // Pre-made portions fulfill this completely!

      final recipeData = recipeSnap.data()!;
      final rawIngredients = recipeData['ingredients'];
      if (rawIngredients is! List || rawIngredients.isEmpty) {
        throw StateError(
          'Recipe for "${item.menuItemName}" has no ingredients.',
        );
      }

      final List<Future<void>> futures = [];

      for (final ri in rawIngredients) {
        if (ri is! Map) {
          throw StateError(
            'Recipe for "${item.menuItemName}" contains an invalid ingredient row.',
          );
        }
        final line = Map<String, dynamic>.from(ri);
        final ingId = (line['ingredientId'] ?? '').toString().trim();
        if (ingId.isEmpty) {
          throw StateError(
            'Recipe for "${item.menuItemName}" contains an ingredient without an ID.',
          );
        }

        final double recipeQty = _safeDouble(line['quantity']);
        if (recipeQty <= 0) {
          throw StateError(
            'Recipe quantity for ingredient $ingId in "${item.menuItemName}" is invalid.',
          );
        }

        final String recipeUnit = (line['unit'] ?? '').toString().trim();
        final String ingName = (line['ingredientName'] ?? '').toString().trim();

        futures.add(() async {
          // Fetch ingredient to get canonical unit + perishable info
          final ingSnap =
              await _db.collection(_ingredientsCollection).doc(ingId).get();
          if (!ingSnap.exists) {
            throw StateError(
              'Recipe for "${item.menuItemName}" references a deleted ingredient ($ingId).',
            );
          }
          final ingData = ingSnap.data() ?? {};
          final String canonicalUnit =
              (ingData['unit'] ?? recipeUnit).toString().trim();
          final bool isPerishable = ingData['isPerishable'] == true;
          final int? shelfLifeDays = _safeIntOrNull(ingData['shelfLifeDays']);

          // Convert to canonical unit if necessary
          double convertedQty = recipeQty * effectiveQuantity;
          if (recipeUnit.isNotEmpty &&
              canonicalUnit.isNotEmpty &&
              recipeUnit != canonicalUnit) {
            final conv = IngredientService.convertUnit(
                convertedQty, recipeUnit, canonicalUnit);
            if (conv == null) {
              throw StateError(
                'Cannot reserve ${ingName.isNotEmpty ? ingName : ingId}: recipe unit "$recipeUnit" is not compatible with stock unit "$canonicalUnit".',
              );
            }
            convertedQty = conv;
          }
          if (!convertedQty.isFinite || convertedQty <= 0) {
            throw StateError(
              'Recipe quantity for ${ingName.isNotEmpty ? ingName : ingId} is invalid.',
            );
          }

          final resolvedName = ingName.isNotEmpty
              ? ingName
              : (ingData['name']?.toString() ?? ingId);

          if (accum.containsKey(ingId)) {
            accum[ingId]!.qty += convertedQty;
          } else {
            accum[ingId] = _IngAccum(
              name: resolvedName,
              qty: convertedQty,
              unit: canonicalUnit,
              isPerishable: isPerishable,
              shelfLifeDays: shelfLifeDays,
            );
          }
        }());
      }
      await Future.wait(futures);
    }

    // Classify each ingredient as immediate or deferred
    final reservations = <BulkIngredientReservation>[];
    final procurement = <BulkProcurementItem>[];
    final Map<String, double> immediateFlatMap = {};

    for (final e in accum.entries) {
      final ing = e.value;
      if (!ing.qty.isFinite || ing.qty <= 0) {
        throw StateError(
          'Ingredient reservation quantity for ${ing.name} is invalid.',
        );
      }
      final qty = double.parse(ing.qty.toStringAsFixed(4));
      if (!qty.isFinite || qty <= 0) {
        throw StateError(
          'Ingredient reservation quantity for ${ing.name} is outside the supported range.',
        );
      }
      final wasImmediate = oldReservations != null &&
          oldReservations.any((r) => r.ingredientId == e.key && !r.isDeferred);

      final shouldDefer = !wasImmediate &&
          ing.isPerishable &&
          ing.shelfLifeDays != null &&
          ing.shelfLifeDays! > 0 &&
          daysUntilEvent > ing.shelfLifeDays!;

      DateTime? procureByDate;
      if (shouldDefer && eventDate != null) {
        // Procure 1 day before the shelf-life cutoff for safety
        procureByDate = eventDate.subtract(
          Duration(days: (ing.shelfLifeDays! - 1).clamp(0, 365)),
        );
        // Ensure procureByDate is not in the past
        final today = TimeUtils.nowQatar();
        if (procureByDate.isBefore(today)) {
          procureByDate = today;
        }
      }

      reservations.add(BulkIngredientReservation(
        ingredientId: e.key,
        ingredientName: ing.name,
        totalQty: qty,
        unit: ing.unit,
        isPerishable: ing.isPerishable,
        isDeferred: shouldDefer,
        procureByDate: procureByDate,
        shelfLifeDays: ing.shelfLifeDays,
      ));

      if (shouldDefer) {
        // Deferred: add to procurement schedule, NOT to branch lock
        procurement.add(BulkProcurementItem(
          ingredientId: e.key,
          ingredientName: ing.name,
          totalQty: qty,
          unit: ing.unit,
          procureByDate: procureByDate!,
          shelfLifeDays: ing.shelfLifeDays!,
        ));
      } else {
        // Immediate: lock in branch
        immediateFlatMap[e.key] = qty;
      }
    }

    reservations.sort((a, b) => a.ingredientName.compareTo(b.ingredientName));
    procurement.sort((a, b) => a.procureByDate.compareTo(b.procureByDate));

    return _BomResult(
      reservations: reservations,
      flatMap: immediateFlatMap,
      procurement: procurement,
    );
  }

  Future<void> _assertImmediateReservationsAvailable({
    required String branchId,
    required Map<String, double> requested,
    List<BulkIngredientReservation> oldReservations = const [],
  }) async {
    if (requested.isEmpty) return;
    final branchSnap = await _branchRef(branchId).get();
    final rawReserved = branchSnap.data()?['bulkIngredientReservations'];
    final reservedMap = rawReserved is Map
        ? rawReserved
            .cast<String, dynamic>()
            .map((key, value) => MapEntry(key, _safeDouble(value)))
        : <String, double>{};
    final oldImmediate = <String, double>{};
    for (final reservation in oldReservations.where((r) => !r.isDeferred)) {
      oldImmediate.update(
        reservation.ingredientId,
        (value) => value + reservation.totalQty,
        ifAbsent: () => reservation.totalQty,
      );
    }

    final shortages = <String>[];
    for (final entry in requested.entries) {
      final ingSnap =
          await _db.collection(_ingredientsCollection).doc(entry.key).get();
      final ingData = ingSnap.data() ?? <String, dynamic>{};
      final branchStocks = ingData['branchStocks'];
      final stock = branchStocks is Map
          ? _safeDouble(branchStocks[branchId])
          : _safeDouble(
              ingData['currentStock'] ??
                  ingData['stock'] ??
                  ingData['quantity'] ??
                  ingData['currentQuantity'],
            );
      final alreadyReserved =
          (reservedMap[entry.key] ?? 0) - (oldImmediate[entry.key] ?? 0);
      final available = stock - (alreadyReserved < 0 ? 0 : alreadyReserved);
      if (entry.value > available + 0.0001) {
        final name = (ingData['name'] ?? entry.key).toString();
        final unit = (ingData['unit'] ?? '').toString();
        shortages.add(
          '$name needs ${entry.value.toStringAsFixed(2)} $unit, available ${available.clamp(0.0, double.infinity).toStringAsFixed(2)} $unit',
        );
      }
    }

    if (shortages.isNotEmpty) {
      throw StateError(
        'Insufficient stock for bulk reservation: ${shortages.join('; ')}',
      );
    }
  }

  Future<void> _assertImmediateReservationsAvailableInTransaction({
    required Transaction txn,
    required String branchId,
    required DocumentSnapshot<Map<String, dynamic>> branchSnap,
    required Map<String, double> requested,
    List<BulkIngredientReservation> oldReservations = const [],
  }) async {
    if (requested.isEmpty) return;
    final rawReserved = branchSnap.data()?['bulkIngredientReservations'];
    final reservedMap = rawReserved is Map
        ? rawReserved
            .cast<String, dynamic>()
            .map((key, value) => MapEntry(key, _safeDouble(value)))
        : <String, double>{};
    final oldImmediate = <String, double>{};
    for (final reservation in oldReservations.where((r) => !r.isDeferred)) {
      oldImmediate.update(
        reservation.ingredientId,
        (value) => value + reservation.totalQty,
        ifAbsent: () => reservation.totalQty,
      );
    }

    final shortages = <String>[];
    for (final entry in requested.entries) {
      final ingRef = _db.collection(_ingredientsCollection).doc(entry.key);
      final ingSnap = await txn.get(ingRef);
      final ingData = ingSnap.data() ?? <String, dynamic>{};
      final branchStocks = ingData['branchStocks'];
      final stock = branchStocks is Map
          ? _safeDouble(branchStocks[branchId])
          : _safeDouble(
              ingData['currentStock'] ??
                  ingData['stock'] ??
                  ingData['quantity'] ??
                  ingData['currentQuantity'],
            );
      final alreadyReserved =
          (reservedMap[entry.key] ?? 0) - (oldImmediate[entry.key] ?? 0);
      final available = stock - (alreadyReserved < 0 ? 0 : alreadyReserved);
      if (entry.value > available + 0.0001) {
        final name = (ingData['name'] ?? entry.key).toString();
        final unit = (ingData['unit'] ?? '').toString();
        shortages.add(
          '$name needs ${entry.value.toStringAsFixed(2)} $unit, available ${available.clamp(0.0, double.infinity).toStringAsFixed(2)} $unit',
        );
      }
    }

    if (shortages.isNotEmpty) {
      throw StateError(
        'Insufficient stock for bulk reservation: ${shortages.join('; ')}',
      );
    }
  }

  String _reservationFingerprint(List<BulkIngredientReservation> reservations) {
    final parts = reservations
        .map((reservation) =>
            '${reservation.ingredientId}:${reservation.totalQty.toStringAsFixed(4)}:${reservation.isDeferred}')
        .toList()
      ..sort();
    return parts.join('|');
  }

  bool _sameBulkOrderLines(
    List<BulkOrderLineItem> first,
    List<BulkOrderLineItem> second,
  ) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      final a = first[index];
      final b = second[index];
      if (a.lineId != b.lineId ||
          a.menuItemId != b.menuItemId ||
          a.menuItemName != b.menuItemName ||
          a.categoryName != b.categoryName ||
          a.recipeId != b.recipeId ||
          a.quantity != b.quantity ||
          a.unitPrice != b.unitPrice ||
          a.notes != b.notes) {
        return false;
      }
    }
    return true;
  }

  bool _sameOrderSubmission(BulkOrder first, BulkOrder second) {
    bool sameStrings(List<String> a, List<String> b) =>
        a.length == b.length &&
        List.generate(a.length, (index) => a[index] == b[index])
            .every((matches) => matches);

    return first.branchId == second.branchId &&
        first.eventName == second.eventName &&
        first.customerName == second.customerName &&
        first.customerPhone == second.customerPhone &&
        first.partySize == second.partySize &&
        first.eventDate.millisecondsSinceEpoch ==
            second.eventDate.millisecondsSinceEpoch &&
        first.eventDurationMinutes == second.eventDurationMinutes &&
        first.setupBufferMinutes == second.setupBufferMinutes &&
        sameStrings(first.effectiveTableIds, second.effectiveTableIds) &&
        sameStrings(first.effectiveTableNames, second.effectiveTableNames) &&
        first.notes == second.notes &&
        first.fulfillmentType == second.fulfillmentType &&
        first.deliveryAddress == second.deliveryAddress &&
        first.deliveryPhone == second.deliveryPhone &&
        first.driverNotes == second.driverNotes &&
        first.advanceDeposit == second.advanceDeposit &&
        first.totalAmount == second.totalAmount &&
        _sameBulkOrderLines(first.lineItems, second.lineItems);
  }

  // ── Create Bulk Order (Draft) ────────────────────────────────────────────────

  Future<String> createBulkOrder({
    required String branchId,
    String? orderId,
    required String eventName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    String? tableId,
    String? tableName,
    List<String> tableIds = const [],
    List<String> tableNames = const [],
    BulkOrderFulfillmentType fulfillmentType = BulkOrderFulfillmentType.dineInEvent,
    String? deliveryAddress,
    String? deliveryPhone,
    DateTime? dispatchTime,
    String? driverNotes,
    String? notes,
    required List<BulkOrderLineItem> lineItems,
    double subtotalAmount = 0.0,
    double taxAmount = 0.0,
    double serviceFeeAmount = 0.0,
    double discountAmount = 0.0,
    double advanceDeposit = 0.0,
    String? depositPaymentMethod,
    String? depositRegisterSessionId,
    String? depositReceiptNumber,
    int prepLeadTimeHours = 4,
    int eventDurationMinutes = 180,
    int setupBufferMinutes = 0,
    required String createdBy,
  }) async {
    final normalizedDuration = eventDurationMinutes.clamp(15, 720);
    final normalizedBuffer = setupBufferMinutes.clamp(0, 360);
    final normalizedEventDate = _restaurantMoment(eventDate);
    final normalizedLineItems = _ensureLineIds(lineItems);
    _validateBulkInput(
      branchId: branchId,
      eventName: eventName,
      customerName: customerName,
      customerPhone: customerPhone,
      partySize: partySize,
      eventDate: normalizedEventDate,
      tableId: tableId,
      tableName: tableName,
      tableIds: tableIds,
      tableNames: tableNames,
      deliveryAddress: deliveryAddress,
      deliveryPhone: deliveryPhone,
      driverNotes: driverNotes,
      notes: notes,
      lineItems: normalizedLineItems,
      advanceDeposit: advanceDeposit,
    );
    final requestedTableIds = _resolveTableIds(tableIds, tableId);
    if (requestedTableIds.isNotEmpty &&
        fulfillmentType == BulkOrderFulfillmentType.dineInEvent) {
      await _assertTablesAvailableOrThrow(
        branchId: branchId,
        tableIds: requestedTableIds,
        eventDate: normalizedEventDate,
        eventDurationMinutes: normalizedDuration,
        setupBufferMinutes: normalizedBuffer,
        partySize: partySize,
        excludeOrderId: orderId?.trim(),
      );
    }
    if ([subtotalAmount, taxAmount, serviceFeeAmount, discountAmount]
        .any((amount) => !amount.isFinite || amount < 0)) {
      throw ArgumentError('Order amounts must be finite and non-negative.');
    }
    final subtotal = subtotalAmount > 0
        ? subtotalAmount
        : normalizedLineItems.fold<double>(
            0.0, (acc, item) => acc + item.subtotal);
    final rawTotal = subtotal + taxAmount + serviceFeeAmount - discountAmount;
    if (!rawTotal.isFinite || rawTotal < 0 || rawTotal > 9999999.99) {
      throw ArgumentError(
          'Bulk order total must be between QAR 0 and QAR 9,999,999.99.');
    }
    final totalAmount = double.parse(rawTotal.toStringAsFixed(2));

    if (advanceDeposit > totalAmount + 0.01) {
      throw ArgumentError('Advance deposit cannot exceed the event total.');
    }

    final isDineInEvent = fulfillmentType == BulkOrderFulfillmentType.dineInEvent;
    final effectiveTableIds = !isDineInEvent
        ? <String>[]
        : (tableIds.isNotEmpty
                ? tableIds
                : (tableId != null && tableId.trim().isNotEmpty
                    ? [tableId.trim()]
                    : <String>[]))
            .where((id) => id.trim().isNotEmpty)
            .map((id) => id.trim())
            .toList();

    final effectiveTableNames = !isDineInEvent
        ? <String>[]
        : (tableNames.isNotEmpty
                ? tableNames
                : (tableName != null && tableName.trim().isNotEmpty
                    ? [tableName.trim()]
                    : <String>[]))
            .where((name) => name.trim().isNotEmpty)
            .map((name) => name.trim())
            .toList();

    final order = BulkOrder(
      id: '',
      branchId: branchId,
      eventName: eventName,
      customerName: customerName,
      customerPhone: customerPhone,
      partySize: partySize,
      eventDate: normalizedEventDate,
      tableId: effectiveTableIds.isNotEmpty ? effectiveTableIds.first : null,
      tableName:
          effectiveTableNames.isNotEmpty ? effectiveTableNames.first : null,
      tableIds: effectiveTableIds,
      tableNames: effectiveTableNames,
      fulfillmentType: fulfillmentType,
      deliveryAddress: deliveryAddress,
      deliveryPhone: deliveryPhone,
      dispatchTime: dispatchTime,
      driverNotes: driverNotes,
      notes: notes,
      status: BulkOrderStatus.draft,
      lineItems: normalizedLineItems,
      ingredientReservations: const [],
      totalAmount: totalAmount,
      subtotalAmount: subtotal,
      taxAmount: taxAmount,
      serviceFeeAmount: serviceFeeAmount,
      discountAmount: discountAmount,
      advanceDeposit: advanceDeposit,
      depositPaymentMethod: depositPaymentMethod,
      depositRegisterSessionId: depositRegisterSessionId,
      depositReceiptNumber: depositReceiptNumber,
      prepLeadTimeHours: prepLeadTimeHours,
      eventDurationMinutes: normalizedDuration,
      setupBufferMinutes: normalizedBuffer,
      createdBy: createdBy,
      createdAt: TimeUtils.nowQatar(),
    );

    final cleanOrderId = orderId?.trim().isNotEmpty == true
        ? orderId!.trim()
        : newBulkOrderId(branchId);
    if (cleanOrderId.contains('/')) {
      throw ArgumentError('Bulk order ID is invalid.');
    }
    final docRef = _bulkOrdersRef(branchId).doc(cleanOrderId);
    final data = order.toMap();
    final initialPaymentHistory = advanceDeposit > 0
        ? [
            _depositPaymentRecord(
              amount: advanceDeposit,
              recordedBy: createdBy,
              paymentMethod: depositPaymentMethod,
              registerSessionId: depositRegisterSessionId,
              receiptNumber: depositReceiptNumber,
            ),
          ]
        : <Map<String, dynamic>>[];
    data.addAll({
      'paymentHistory': initialPaymentHistory,
      'paidAmount': double.parse(advanceDeposit.toStringAsFixed(2)),
      'balanceDue': double.parse(
        (totalAmount - advanceDeposit)
            .clamp(0.0, double.infinity)
            .toStringAsFixed(2),
      ),
      'paymentStatus': advanceDeposit <= 0
          ? 'unpaid'
          : advanceDeposit >= totalAmount
              ? 'paid'
              : 'partial',
      'confirmationStatus': 'draft',
      'lastUpdated': FieldValue.serverTimestamp(),
    });
    var shouldSyncReservation = effectiveTableIds.isNotEmpty;
    // Use a transaction so a timeout after a successful commit can be retried
    // with the same ID without creating a duplicate booking. A pending draft
    // can be refreshed from the current form; terminal orders are immutable.
    await _db.runTransaction<void>((txn) async {
      final existingSnap = await txn.get(docRef);
      if (existingSnap.exists) {
        final existing = BulkOrder.fromFirestore(existingSnap);
        shouldSyncReservation = shouldSyncReservation ||
            existing.effectiveTableIds.isNotEmpty;
        if (existing.createdBy != createdBy) {
          throw StateError('This booking ID is already in use. Start a new booking.');
        }
        if (existing.isFulfilled || existing.isCancelled) {
          throw StateError('This booking is already closed and cannot be replaced.');
        }
        if (existing.isConfirmed) {
          if (!_sameOrderSubmission(existing, order)) {
            throw StateError(
              'This booking is already confirmed and cannot be changed. '
              'Refresh the order list before starting another booking.',
            );
          }
          // Let confirmBulkOrder perform its idempotent reservation-sync retry.
          return;
        }
        final existingCreatedAt = existingSnap.data()?['createdAt'];
        if (existingCreatedAt != null) data['createdAt'] = existingCreatedAt;
        txn.set(docRef, data);
        return;
      }
      txn.set(docRef, data);
    });
    final persistedSnap = await docRef.get();
    if (!persistedSnap.exists) {
      throw StateError('Bulk order could not be saved. Please retry.');
    }
    final persistedOrder = BulkOrder.fromFirestore(persistedSnap);
    if (shouldSyncReservation) {
      await _syncOrderReservation(
        persistedOrder,
        isConfirmed: persistedOrder.isConfirmed,
      );
    }
    return docRef.id;
  }

  // ── Confirm Bulk Order (Locks Ingredient Stock) ──────────────────────────────

  /// Confirms a bulk order and reserves ingredient quantities on the Branch doc.
  /// Perishable ingredients with shelf life shorter than days-to-event are
  /// deferred to a procurement schedule instead of being locked immediately.
  Future<List<BulkIngredientReservation>> confirmBulkOrder({
    required String branchId,
    required String orderId,
    required List<BulkOrderLineItem> lineItems,
    required DateTime eventDate,
  }) async {
    final opKey = 'confirm_${branchId}_$orderId';
    if (!_tryAcquireLock(opKey)) {
      throw StateError('An operation is already in progress for this order. Please wait.');
    }
    try {
      if (branchId.trim().isEmpty) {
        throw ArgumentError('Branch is required.');
      }
      if (orderId.trim().isEmpty) {
        throw ArgumentError('Bulk order ID is required.');
      }
      final orderRef = _bulkOrdersRef(branchId.trim()).doc(orderId.trim());
      final draftSnap = await orderRef.get();
      if (!draftSnap.exists) {
        throw StateError('Bulk order no longer exists. Refresh and try again.');
      }
      final draftOrder = BulkOrder.fromFirestore(draftSnap);
      if (draftOrder.isFulfilled) {
        throw StateError('This bulk order is already fulfilled.');
      }
      if (draftOrder.isCancelled) {
        throw StateError('Cancelled bulk orders cannot be confirmed.');
      }
      // A committed confirmation can be retried after a network or reservation
      // sync error. Reuse the stored order as the source of truth and retry only
      // the idempotent reservation synchronization.
      if (draftOrder.isConfirmed) {
        if (draftOrder.effectiveTableIds.isNotEmpty) {
          await _syncOrderReservation(draftOrder, isConfirmed: true);
        }
        return draftOrder.ingredientReservations;
      }

      final normalizedLineItems = _ensureLineIds(draftOrder.lineItems);
      final effectiveEventDate = draftOrder.restaurantEventDate;
      final now = TimeUtils.nowQatar();
      if (effectiveEventDate.isBefore(now)) {
        throw ArgumentError('Event time has already passed. Choose a future time.');
      }
      if (draftOrder.effectiveTableIds.isNotEmpty &&
          draftOrder.fulfillmentType == BulkOrderFulfillmentType.dineInEvent) {
        await _assertTablesAvailableOrThrow(
          branchId: branchId.trim(),
          tableIds: draftOrder.effectiveTableIds,
          eventDate: effectiveEventDate,
          eventDurationMinutes: draftOrder.eventDurationMinutes,
          setupBufferMinutes: draftOrder.setupBufferMinutes,
          partySize: draftOrder.partySize,
          excludeOrderId: draftOrder.id,
        );
      }
      final bomResult = await _computeIngredientBom(
        normalizedLineItems,
        branchId.trim(),
        orderId: orderId.trim(),
        eventDate: effectiveEventDate,
      );
      final reservations = bomResult.reservations;
      final flatMap = bomResult.flatMap; // Only immediate (non-deferred) items
      final procurement = bomResult.procurement;
      final fulfillmentPlan = await _buildFulfillmentV2Plan(
        lineItems: normalizedLineItems,
        branchId: branchId.trim(),
        eventDate: effectiveEventDate,
      );

      final branchRef = _branchRef(branchId.trim());

      await _db.runTransaction<void>((txn) async {
        final orderSnap = await txn.get(orderRef);
        if (!orderSnap.exists) {
          throw StateError('Bulk order no longer exists.');
        }
        final order = BulkOrder.fromFirestore(orderSnap);
        if (order.isConfirmed) return;
        if (order.isFulfilled) {
          throw StateError('This bulk order is already fulfilled.');
        }
        if (order.isCancelled) {
          throw StateError('Cancelled bulk orders cannot be confirmed.');
        }
        if (order.eventDate.millisecondsSinceEpoch !=
                draftOrder.eventDate.millisecondsSinceEpoch ||
            !_sameBulkOrderLines(order.lineItems, draftOrder.lineItems)) {
          throw StateError(
            'This draft changed while it was being confirmed. Refresh and try again.',
          );
        }
        final branchSnap = await txn.get(branchRef);
        if (!branchSnap.exists) {
          throw StateError('Selected branch no longer exists.');
        }
        await _assertImmediateReservationsAvailableInTransaction(
          txn: txn,
          branchId: branchId.trim(),
          branchSnap: branchSnap,
          requested: flatMap,
        );

        final rawReserved = branchSnap.data()?['bulkIngredientReservations'];
        final nextReserved = rawReserved is Map
            ? rawReserved.map<String, dynamic>(
                (key, value) => MapEntry(key.toString(), value),
              )
            : <String, dynamic>{};
        for (final entry in flatMap.entries) {
          final accumulated = _safeDouble(nextReserved[entry.key]) + entry.value;
          if (!accumulated.isFinite) {
            throw StateError(
              'Ingredient reservation for ${entry.key} exceeds the supported amount.',
            );
          }
          final nextValue = double.parse(
            accumulated.toStringAsFixed(4),
          );
          nextReserved[entry.key] = nextValue;
        }
        if (flatMap.isNotEmpty && nextReserved.length > 1000) {
          throw StateError(
            'This branch has reached the ingredient reservation limit. '
            'Ask a manager to reconcile old reservations before confirming.',
          );
        }

        txn.update(orderRef, {
          'lineItems': normalizedLineItems.map((e) => e.toMap()).toList(),
          'totalAmount': draftOrder.totalAmount,
          'status': BulkOrderStatus.confirmed.firestoreValue,
          'confirmedAt': FieldValue.serverTimestamp(),
          'ingredientReservations': reservations.map((e) => e.toMap()).toList(),
          'procurementSchedule': procurement.map((e) => e.toMap()).toList(),
          'confirmationStatus': 'confirmed',
          'confirmationError': FieldValue.delete(),
          'fulfillmentV2': fulfillmentPlan,
          'lastUpdated': FieldValue.serverTimestamp(),
        });

        if (flatMap.isNotEmpty) {
          txn.update(branchRef, {
            'bulkIngredientReservations': nextReserved,
          });
        }
      });

      final confirmedSnap = await orderRef.get();
      if (!confirmedSnap.exists) {
        throw StateError('Bulk order confirmation could not be verified. Refresh the order list.');
      }
      final confirmedOrder = BulkOrder.fromFirestore(confirmedSnap);
      if (!confirmedOrder.isConfirmed) {
        throw StateError('Bulk order was not confirmed. Refresh and try again.');
      }
      if (confirmedOrder.effectiveTableIds.isNotEmpty) {
        await _syncOrderReservation(confirmedOrder, isConfirmed: true);
      }
      return confirmedOrder.ingredientReservations.isNotEmpty
          ? confirmedOrder.ingredientReservations
          : reservations;
    } finally {
      _releaseLock(opKey);
    }
  }

  Future<void> markConfirmationFailed({
    required String branchId,
    required String orderId,
    required Object error,
  }) async {
    if (branchId.trim().isEmpty || orderId.trim().isEmpty) return;
    final cleanBranchId = branchId.trim();
    final cleanOrderId = orderId.trim();
    final ref = _bulkOrdersRef(cleanBranchId).doc(cleanOrderId);
    final message = error.toString();
    BulkOrder? failedDraftOrder;
    await _db.runTransaction<void>((txn) async {
      final snapshot = await txn.get(ref);
      if (!snapshot.exists) return;
      final order = BulkOrder.fromFirestore(snapshot);
      if (!order.isDraft) return;
      failedDraftOrder = order;
      txn.update(ref, {
        'confirmationStatus': 'failed',
        'confirmationError': message.length > 1000
            ? '${message.substring(0, 997)}...'
            : message,
        'confirmationFailedAt': FieldValue.serverTimestamp(),
        'lastUpdated': FieldValue.serverTimestamp(),
      });
    });

    final draft = failedDraftOrder;
    if (draft != null && draft.effectiveTableIds.isNotEmpty) {
      try {
        await ReservationService().syncBulkOrderReservation(
          branchId: cleanBranchId,
          bulkOrderId: cleanOrderId,
          eventName: draft.eventName,
          tableId: draft.tableId,
          tableName: draft.tableName,
          tableIds: draft.effectiveTableIds,
          tableNames: draft.effectiveTableNames,
          customerName: draft.customerName,
          customerPhone: draft.customerPhone,
          partySize: draft.partySize,
          eventDate: draft.restaurantEventDate,
          bulkOrderStatus: BulkOrderStatus.cancelled,
          createdBy: draft.createdBy,
          setupBufferMinutes: draft.setupBufferMinutes,
          eventDurationMinutes: draft.eventDurationMinutes,
        );
      } catch (e) {
        debugPrint(
            'BulkOrderService: cleanup reservation after confirmation failure skipped: $e');
      }
    }
  }

  // ── Cancel Bulk Order (Releases Ingredient Stock) ────────────────────────────

  /// Returns true when the bulk order document contains a migrated V2
  /// fulfillment plan so `bulkCancelOrderV2` can run safely without throwing
  /// `missing_fulfillment_plan` (for example on `draft` orders).
  @visibleForTesting
  static bool hasV2FulfillmentPlan(Map<String, dynamic> data) {
    final status = (data['status'] ?? '').toString().trim().toLowerCase();
    if (status == 'draft') return false;
    final fulfillment = data['fulfillmentV2'];
    if (fulfillment is! Map) return false;
    final lines = fulfillment['lines'];
    return lines is List && lines.isNotEmpty;
  }

  Future<void> _releaseOrderReservationAfterCancellation({
    required String branchId,
    required BulkOrder order,
    required String actor,
    required String reason,
  }) async {
    final cleanBranchId = branchId.trim();
    final tableIds = order.effectiveTableIds;
    for (final tid in tableIds) {
      await ReservationService().completeSeatedReservationForTable(
        branchId: cleanBranchId,
        tableId: tid,
        reservationId: order.id,
        actor: actor,
        reason: reason,
      );
    }

    await ReservationService().syncBulkOrderReservation(
      branchId: cleanBranchId,
      bulkOrderId: order.id,
      eventName: order.eventName,
      tableId: order.tableId,
      tableName: order.tableName,
      tableIds: tableIds,
      tableNames: order.effectiveTableNames,
      customerName: order.customerName,
      customerPhone: order.customerPhone,
      partySize: order.partySize,
      eventDate: order.restaurantEventDate,
      bulkOrderStatus: BulkOrderStatus.cancelled,
      createdBy: order.createdBy,
      setupBufferMinutes: order.setupBufferMinutes,
      eventDurationMinutes: order.eventDurationMinutes,
    );
  }

  Future<Map<String, dynamic>> cancelBulkOrder({
    required String branchId,
    required String orderId,
    List<BulkIngredientReservation> ingredientReservations = const [],
    String? cancelledBy,
    String? reason,
    String? operationId,
    double? cancellationFeeOverride,
    String? refundMethod,
    String? refundTxId,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanOrderId = orderId.trim();
    final effectiveReason = reason ?? 'Cancelled from Bulk Order Panel';
    final effectiveOperationId = operationId ??
        _bulkV2OperationId('cancel', cleanBranchId, cleanOrderId);

    final preCancelSnap =
        await _bulkOrdersRef(cleanBranchId).doc(cleanOrderId).get();
    final preCancelData = preCancelSnap.data() ?? const <String, dynamic>{};

    final preCancelOrder =
        preCancelSnap.exists ? BulkOrder.fromFirestore(preCancelSnap) : null;

    final Map<String, dynamic> v2Result;
    if (preCancelSnap.exists && !hasV2FulfillmentPlan(preCancelData)) {
      if (preCancelOrder != null && preCancelOrder.isConfirmed) {
        await _db.runTransaction((txn) async {
          final orderRef = _bulkOrdersRef(cleanBranchId).doc(cleanOrderId);
          final branchRef = _branchRef(cleanBranchId);
          final liveSnap = await txn.get(orderRef);
          final branchSnap = await txn.get(branchRef);
          if (!liveSnap.exists) return;
          final liveOrder = BulkOrder.fromFirestore(liveSnap);
          if (liveOrder.isCancelled) return;
          if (branchSnap.exists && liveOrder.isConfirmed) {
            final branchData = branchSnap.data() ?? {};
            final rawRes = branchData['bulkIngredientReservations'];
            final currentRes = rawRes is Map
                ? rawRes
                    .cast<String, dynamic>()
                    .map((k, v) => MapEntry(k, _safeDouble(v)))
                : <String, double>{};
            final ingUpdates = <String, dynamic>{};
            for (final r
                in liveOrder.ingredientReservations.where((r) => !r.isDeferred)) {
              if (r.totalQty <= 0) continue;
              final cur = currentRes[r.ingredientId] ?? 0.0;
              final next = double.parse(
                  (cur - r.totalQty).clamp(0.0, double.infinity).toStringAsFixed(4));
              ingUpdates['bulkIngredientReservations.${r.ingredientId}'] = next;
            }
            if (ingUpdates.isNotEmpty) {
              txn.update(branchRef, ingUpdates);
            }
          }
          txn.update(orderRef, {
            'status': BulkOrderStatus.cancelled.name,
            'cancelledAt': FieldValue.serverTimestamp(),
            'cancelledBy': cancelledBy ?? 'Staff',
            'cancellationReason': effectiveReason,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        });
      } else {
        await _bulkOrdersRef(cleanBranchId).doc(cleanOrderId).update({
          'status': BulkOrderStatus.cancelled.name,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': cancelledBy ?? 'Staff',
          'cancellationReason': effectiveReason,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      v2Result = {
        'ok': true,
        'status': 'cancelled',
        'orderId': cleanOrderId,
      };
    } else {
      v2Result = await _callBulkV2('bulkCancelOrderV2', {
        'branchId': cleanBranchId,
        'bulkOrderId': cleanOrderId,
        'reason': effectiveReason,
        'operationId': effectiveOperationId,
      });
    }

    final snap = await _bulkOrdersRef(cleanBranchId).doc(cleanOrderId).get();
    if (snap.exists) {
      final updatedOrder = BulkOrder.fromFirestore(snap);

      // Apply deposit refund policy only when a deposit exists (and skip
      // overwriting if idempotently already handled by bulkCancelOrderV2).
      final alreadyHandled = v2Result['alreadyHandled'] == true;
      if (!alreadyHandled && updatedOrder.advanceDeposit > 0) {
        final refundCalc = updatedOrder.calculateCancellationRefund();
        final finalFee =
            cancellationFeeOverride ?? refundCalc.cancellationFeeAmount;
        final refundable =
            (updatedOrder.advanceDeposit - finalFee).clamp(0.0, double.infinity);
        final hasRefund = refundable > 0;

        await _bulkOrdersRef(cleanBranchId).doc(cleanOrderId).update({
          'cancellationFeeAmount': finalFee,
          'refundedAmount': refundable,
          'refundRequired': hasRefund,
          'refundStatus': hasRefund
              ? (refundMethod != null ? 'processed' : 'pending_settlement')
              : 'forfeited',
          if (refundMethod != null) 'refundMethod': refundMethod,
          if (refundMethod != null)
            'refundProcessedAt': FieldValue.serverTimestamp(),
          if (refundMethod != null)
            'refundProcessedBy': cancelledBy ?? 'Staff',
          if (refundTxId != null) 'refundTxId': refundTxId,
        });
      }

      await _releaseOrderReservationAfterCancellation(
        branchId: cleanBranchId,
        order: updatedOrder,
        actor: cancelledBy ?? 'Staff',
        reason: 'Bulk order cancelled: $effectiveReason',
      );
    }

    return v2Result;
  }

  /// Resolves the disposition of allocated finished-dish lots on a cancelled bulk order.
  /// [disposition] must be either 'return_to_pos' or 'waste'.
  Future<Map<String, dynamic>> resolveBulkCancellation({
    required String branchId,
    required String orderId,
    required String disposition,
    String? operationId,
  }) async {
    final effectiveOperationId = operationId ??
        _bulkV2OperationId('cancel_resolve', branchId.trim(), orderId.trim());

    return _callBulkV2('resolveBulkCancellationV2', {
      'branchId': branchId.trim(),
      'bulkOrderId': orderId.trim(),
      'disposition': disposition,
      'operationId': effectiveOperationId,
    });
  }

  /// Automatically called when a POS / KDS order linked to a bulk order is cancelled.
  /// Cascades cancellation to the parent bulk order document, releases any pre-made
  /// portions, ingredient reservations, frees reservation slot locks, and flags deposits for refund.
  Future<void> handleLinkedPosOrderCancellation({
    required String branchId,
    required String bulkOrderId,
    required String posOrderId,
    String? actor,
    String? reason,
    String source = 'kds',
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanBulkOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanBulkOrderId.isEmpty) return;

    try {
      final orderRef = _bulkOrdersRef(cleanBranchId).doc(cleanBulkOrderId);
      final branchRef = _branchRef(cleanBranchId);

      await _db.runTransaction((txn) async {
        final orderSnap = await txn.get(orderRef);
        final branchSnap = await txn.get(branchRef);
        if (!orderSnap.exists) return;

        final order = BulkOrder.fromFirestore(orderSnap);
        if (order.isCancelled) return;

        // PRE-READ all menu items referenced in line items before ANY writes
        // to strictly satisfy Firestore requirement: all reads must precede writes.
        final menuItemSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
        for (final line in order.lineItems) {
          if (line.menuItemId.isNotEmpty && !menuItemSnaps.containsKey(line.menuItemId)) {
            menuItemSnaps[line.menuItemId] = await txn.get(
              _db.collection(_menuItemsCollection).doc(line.menuItemId),
            );
          }
        }

        // Only release immediate ingredient reservations if NOT already fulfilled!
        // When an order was fulfilled into a POS order, its reservations were already released.
        if (!order.isFulfilled) {
          final immediateReservations =
              order.ingredientReservations.where((r) => !r.isDeferred).toList();
          final branchData = branchSnap.data() ?? {};
          final rawRes = branchData['bulkIngredientReservations'];
          final currentRes = (rawRes is Map)
              ? rawRes
                  .cast<String, dynamic>()
                  .map((k, v) => MapEntry(k, _safeDouble(v)))
              : <String, double>{};

          final updates = <String, dynamic>{};
          for (final res in immediateReservations) {
            if (res.totalQty <= 0) continue;
            final current = currentRes[res.ingredientId] ?? 0.0;
            final newValue = double.parse((current - res.totalQty).clamp(0.0, double.infinity).toStringAsFixed(4));
            updates['bulkIngredientReservations.${res.ingredientId}'] = newValue;
          }

          if (updates.isNotEmpty) {
            txn.update(branchRef, updates);
          }
        }

        final now = TimeUtils.nowQatar();
        final effectiveActor =
            actor?.trim().isNotEmpty == true ? actor!.trim() : 'Kitchen Staff';
        final effectiveReason = reason?.trim().isNotEmpty == true
            ? reason!.trim()
            : 'Cancelled from Kitchen Display';
        final hasDeposit = order.paidAmount > 0 || order.advanceDeposit > 0;

        txn.update(orderRef, {
          'status': BulkOrderStatus.cancelled.firestoreValue,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': effectiveActor,
          'cancellationReason': effectiveReason,
          'cancellationSource': source,
          if (hasDeposit) ...{
            'refundRequired': true,
            'refundStatus': 'pending_refund',
          },
          'lastUpdated': FieldValue.serverTimestamp(),
          'auditTrail': FieldValue.arrayUnion([
            {
              'action': 'cancelled_from_$source',
              'by': effectiveActor,
              'reason': effectiveReason,
              'posOrderId': posOrderId,
              'at': Timestamp.fromDate(now),
            }
          ]),
        });

        // Release any pre-made dish portions linked to this bulk order using preloaded snapshots
        for (final line in order.lineItems) {
          if (line.menuItemId.isNotEmpty) {
            await DishStockService.releaseBulkOrderPortions(
              txn,
              menuItemId: line.menuItemId,
              branchId: cleanBranchId,
              bulkOrderId: cleanBulkOrderId,
              preloadedSnap: menuItemSnaps[line.menuItemId],
            );
          }
        }
      });

      // Synchronize linked table reservation document and release setup slot locks
      final snap =
          await _bulkOrdersRef(cleanBranchId).doc(cleanBulkOrderId).get();
      if (snap.exists) {
        final updatedOrder = BulkOrder.fromFirestore(snap);
        await _releaseOrderReservationAfterCancellation(
          branchId: cleanBranchId,
          order: updatedOrder,
          actor: actor ?? 'Kitchen Staff',
          reason: 'Bulk order cancelled from $source: $reason',
        );
      }
    } catch (e, stackTrace) {
      debugPrint(
          'BulkOrderService: handleLinkedPosOrderCancellation failed non-fatally: $e');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  // ── Fulfill Bulk Order (Convert to POS Order) ────────────────────────────────

  /// Marks a confirmed bulk order as fulfilled and links it to the POS order.
  /// Ingredient quantities will be deducted by InventoryService when the POS
  /// order completes — so we only release the reservation here.
  Future<Map<String, dynamic>> fulfillBulkOrder({
    required String branchId,
    required String orderId,
    Map<String, dynamic>? payment,
    Map<String, dynamic>? provider,
    String? operationId,
    bool allowVariance = false,
    String? managerPin,
    String? varianceReason,
  }) async {
    if (branchId.trim().isEmpty) {
      throw ArgumentError('Branch is required.');
    }
    if (orderId.trim().isEmpty) {
      throw ArgumentError('Bulk order ID is required.');
    }
    if (provider != null && provider.isNotEmpty) {
      debugPrint(
          'BulkOrderService: provider data ignored for POS tender flow.');
    }

    final effectiveOperationId = operationId ??
        _bulkV2OperationId('fulfill', branchId.trim(), orderId.trim());

    final v2Result = await _callBulkV2('bulkFulfillOrderV2', {
      'branchId': branchId.trim(),
      'bulkOrderId': orderId.trim(),
      'operationId': effectiveOperationId,
      if (payment != null && payment.isNotEmpty) 'payment': payment,
      if (allowVariance) 'allowVariance': true,
      if (managerPin != null && managerPin.isNotEmpty) 'managerPin': managerPin,
      if (varianceReason != null && varianceReason.isNotEmpty)
        'varianceReason': varianceReason,
    });

    try {
      final snap = await _bulkOrdersRef(branchId).doc(orderId).get();
      if (snap.exists) {
        final updatedOrder = BulkOrder.fromFirestore(snap);
        final isAdvanceFutureDineIn =
            updatedOrder.fulfillmentType == BulkOrderFulfillmentType.dineInEvent &&
                updatedOrder.restaurantEventDate
                    .isAfter(TimeUtils.nowQatar().add(const Duration(minutes: 60)));
        await ReservationService().syncBulkOrderReservation(
          branchId: branchId,
          bulkOrderId: orderId,
          eventName: updatedOrder.eventName,
          tableId: updatedOrder.tableId,
          tableName: updatedOrder.tableName,
          tableIds: updatedOrder.effectiveTableIds,
          tableNames: updatedOrder.effectiveTableNames,
          customerName: updatedOrder.customerName,
          customerPhone: updatedOrder.customerPhone,
          partySize: updatedOrder.partySize,
          eventDate: updatedOrder.restaurantEventDate,
          bulkOrderStatus: isAdvanceFutureDineIn
              ? BulkOrderStatus.confirmed
              : updatedOrder.status,
          createdBy: updatedOrder.createdBy,
          setupBufferMinutes: updatedOrder.setupBufferMinutes,
          eventDurationMinutes: updatedOrder.eventDurationMinutes,
        );
      }
    } catch (e) {
      debugPrint('Failed to sync reservation for bulk order $orderId on fulfillment: $e');
    }

    return v2Result;
  }

  // ── Update Bulk Order (Handles confirmed & draft) ──────────────────────────

  Future<List<BulkIngredientReservation>> updateBulkOrder({
    required String branchId,
    required String orderId,
    required String eventName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    String? tableId,
    String? tableName,
    List<String>? tableIds,
    List<String>? tableNames,
    BulkOrderFulfillmentType? fulfillmentType,
    String? deliveryAddress,
    String? deliveryPhone,
    DateTime? dispatchTime,
    String? driverNotes,
    String? notes,
    required List<BulkOrderLineItem> lineItems,
    required double advanceDeposit,
    required List<BulkIngredientReservation> oldReservations,
    required bool isConfirmed,
    int? eventDurationMinutes,
    int? setupBufferMinutes,
  }) async {
    final opKey = 'update_${branchId}_$orderId';
    if (!_tryAcquireLock(opKey)) {
      throw StateError(
          'An update operation is already in progress for this order. Please wait.');
    }
    try {
      final normalizedEventDate = _restaurantMoment(eventDate);
      _validateBulkInput(
        branchId: branchId,
        eventName: eventName,
        customerName: customerName,
        customerPhone: customerPhone,
        partySize: partySize,
        eventDate: normalizedEventDate,
        tableId: tableId,
        tableName: tableName,
        tableIds: tableIds ?? const [],
        tableNames: tableNames ?? const [],
        deliveryAddress: deliveryAddress,
        deliveryPhone: deliveryPhone,
        driverNotes: driverNotes,
        notes: notes,
        lineItems: lineItems,
        advanceDeposit: advanceDeposit,
      );
      final existingDoc = await _bulkOrdersRef(branchId).doc(orderId).get();
      final existingOrder =
          existingDoc.exists ? BulkOrder.fromFirestore(existingDoc) : null;
      final normalizedDuration =
          (eventDurationMinutes ?? existingOrder?.eventDurationMinutes ?? 180)
              .clamp(15, 720);
      final normalizedBuffer =
          (setupBufferMinutes ?? existingOrder?.setupBufferMinutes ?? 0)
              .clamp(0, 360);
      final effectiveTargetFulfillment = fulfillmentType ??
          existingOrder?.fulfillmentType ??
          BulkOrderFulfillmentType.dineInEvent;
      final targetTableIds = _resolveTableIds(tableIds, tableId);
      if (targetTableIds.isNotEmpty &&
          effectiveTargetFulfillment == BulkOrderFulfillmentType.dineInEvent) {
        await _assertTablesAvailableOrThrow(
          branchId: branchId,
          tableIds: targetTableIds,
          eventDate: normalizedEventDate,
          eventDurationMinutes: normalizedDuration,
          setupBufferMinutes: normalizedBuffer,
          partySize: partySize,
          excludeOrderId: orderId,
        );
      }
      final existingLines =
          existingOrder?.lineItems ?? const <BulkOrderLineItem>[];
      final normalizedLineItems =
          _ensureLineIds(lineItems, existing: existingLines);

      final subtotalAmount = normalizedLineItems.fold<double>(
          0.0, (acc, item) => acc + item.subtotal);
      final taxAmount = existingOrder?.taxAmount ?? 0.0;
      final serviceFeeAmount = existingOrder?.serviceFeeAmount ?? 0.0;
      final discountAmount = existingOrder?.discountAmount ?? 0.0;
      final rawTotal =
          subtotalAmount + taxAmount + serviceFeeAmount - discountAmount;
      if (!rawTotal.isFinite || rawTotal < 0 || rawTotal > 9999999.99) {
        throw ArgumentError(
            'Bulk order total must be between QAR 0 and QAR 9,999,999.99.');
      }
      final totalAmount = double.parse(rawTotal.toStringAsFixed(2));
      if (advanceDeposit > totalAmount + 0.01) {
        throw ArgumentError('Advance deposit cannot exceed the event total.');
      }
      if (isConfirmed &&
          existingOrder != null &&
          totalAmount + 0.01 < existingOrder.paidAmount) {
        throw ArgumentError(
          'Event total cannot be reduced below the amount already paid (${existingOrder.paidAmount.toStringAsFixed(2)}).',
        );
      }

      // Pre-compute new BOM outside the transaction (needs async Firestore reads)
      List<BulkIngredientReservation> newReservations = [];
      Map<String, double> newFlatMap = {};
      List<BulkProcurementItem> newProcurement = [];
      Map<String, dynamic>? updatedFulfillmentPlan;
      if (isConfirmed) {
        final existingPlanRaw = existingDoc.data()?['fulfillmentV2'];
        final existingPlan = (existingPlanRaw is Map)
            ? Map<String, dynamic>.from(existingPlanRaw)
            : null;
        final existingPlanLines = (existingPlan?['lines'] as List?)
                ?.whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList() ??
            [];
        final existingPlanMap = {
          for (final l in existingPlanLines) (l['lineId']?.toString() ?? ''): l
        };

        // Guard: cannot reduce dish quantity below what is already planned/received/dispatched
        for (final oldLine in existingPlanLines) {
          final lineId = oldLine['lineId']?.toString() ?? '';
          final committed = _safeDouble(oldLine['plannedTransferQty']) +
              _safeDouble(oldLine['receivedQty']) +
              _safeDouble(oldLine['dispatchedQty']) +
              _safeDouble(oldLine['localProducedQty']) +
              _safeDouble(oldLine['rawConsumedQty']);
          BulkOrderLineItem? matchedLine;
          for (final l in normalizedLineItems) {
            if (l.lineId == lineId) {
              matchedLine = l;
              break;
            }
          }
          final newQty = matchedLine?.quantity.toDouble() ?? 0.0;
          if (newQty + 0.001 < committed) {
            throw StateError(
              'Cannot reduce ${oldLine['menuItemName'] ?? 'dish'} below transferred or committed quantity ($committed).',
            );
          }
        }

        final bomResult = await _computeIngredientBom(
          normalizedLineItems,
          branchId,
          orderId: orderId,
          eventDate: normalizedEventDate,
          oldReservations: oldReservations,
        );
        newReservations = bomResult.reservations;
        newFlatMap = bomResult.flatMap; // Only immediate
        newProcurement = bomResult.procurement;
        await _assertImmediateReservationsAvailable(
          branchId: branchId,
          requested: newFlatMap,
          oldReservations: oldReservations,
        );

        final freshPlan = await _buildFulfillmentV2Plan(
          lineItems: normalizedLineItems,
          branchId: branchId,
          eventDate: normalizedEventDate,
        );
        final freshLines = (freshPlan['lines'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        for (final fl in freshLines) {
          final lid = fl['lineId']?.toString() ?? '';
          final old = existingPlanMap[lid];
          if (old != null) {
            fl['plannedTransferQty'] = old['plannedTransferQty'] ?? 0.0;
            fl['dispatchedQty'] = old['dispatchedQty'] ?? 0.0;
            fl['receivedQty'] = old['receivedQty'] ?? 0.0;
            fl['localProducedQty'] = old['localProducedQty'] ?? 0.0;
            fl['rawReleasedQty'] = old['rawReleasedQty'] ?? 0.0;
            fl['consumedAllocatedQty'] = old['consumedAllocatedQty'] ?? 0.0;
            fl['rawConsumedQty'] = old['rawConsumedQty'] ?? 0.0;
          }
        }
        freshPlan['lines'] = freshLines;
        freshPlan['updatedAt'] = Timestamp.fromDate(TimeUtils.nowQatar());
        updatedFulfillmentPlan = freshPlan;
      }

      // Atomically: release old immediate reservations + apply new immediate ones
      await _db.runTransaction((txn) async {
        final orderRef = _bulkOrdersRef(branchId).doc(orderId);
        final branchRef = _branchRef(branchId);
        final reservationUpdates = <String, dynamic>{};
        final orderSnap = await txn.get(orderRef);
        if (!orderSnap.exists) {
          throw StateError('Bulk order no longer exists.');
        }
        final liveOrder = BulkOrder.fromFirestore(orderSnap);
        if (liveOrder.isFulfilled || liveOrder.isCancelled) {
          throw StateError(
              'Fulfilled or cancelled bulk orders cannot be edited.');
        }

        if (isConfirmed) {
          final branchSnap = await txn.get(branchRef);
          if (!branchSnap.exists) {
            throw StateError('Selected branch no longer exists.');
          }
          if (_reservationFingerprint(liveOrder.ingredientReservations) !=
              _reservationFingerprint(oldReservations)) {
            throw StateError(
              'This bulk order changed on another device. Refresh and try again.',
            );
          }
          await _assertImmediateReservationsAvailableInTransaction(
            txn: txn,
            branchId: branchId,
            branchSnap: branchSnap,
            requested: newFlatMap,
            oldReservations: liveOrder.ingredientReservations,
          );
          final branchData = branchSnap.data() ?? {};
          final rawRes = branchData['bulkIngredientReservations'];
          final currentRes = (rawRes is Map)
              ? rawRes.map<String, double>(
                  (key, value) => MapEntry(key.toString(), _safeDouble(value)),
                )
              : <String, double>{};
          final nextRes = Map<String, double>.from(currentRes);

          // Decrement live old immediate reservations first (clamped to 0).
          for (final res
              in liveOrder.ingredientReservations.where((r) => !r.isDeferred)) {
            if (res.totalQty <= 0) continue;
            final current = nextRes[res.ingredientId] ?? 0.0;
            final afterRelease =
                double.parse((current - res.totalQty).clamp(0.0, double.infinity).toStringAsFixed(4));
            if (afterRelease <= 0.0001) {
              nextRes.remove(res.ingredientId);
            } else {
              nextRes[res.ingredientId] = afterRelease;
            }
          }

          // Apply new immediate reservations on top
          for (final entry in newFlatMap.entries) {
            final accumulated = (nextRes[entry.key] ?? 0.0) + entry.value;
            if (!accumulated.isFinite) {
              throw StateError(
                'Ingredient reservation for ${entry.key} exceeds the supported amount.',
              );
            }
            nextRes[entry.key] = double.parse(
              accumulated.toStringAsFixed(4),
            );
          }
          if (nextRes.length > 1000) {
            throw StateError(
              'This branch has reached the ingredient reservation limit. '
              'Ask a manager to reconcile old reservations before confirming.',
            );
          }
          if (oldReservations.isNotEmpty || newFlatMap.isNotEmpty) {
            reservationUpdates['bulkIngredientReservations'] = nextRes;
          }
        }

        final isDineInTarget =
            effectiveTargetFulfillment == BulkOrderFulfillmentType.dineInEvent;
        final effectiveTableIds = !isDineInTarget
            ? <String>[]
            : (tableIds != null && tableIds.isNotEmpty)
                ? tableIds
                : (tableId != null && tableId.isNotEmpty ? [tableId] : <String>[]);
        final normalizedTableIds = effectiveTableIds
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toList();
        final effectiveTableNames = !isDineInTarget
            ? <String>[]
            : (tableNames != null && tableNames.isNotEmpty)
                ? tableNames
                : (tableName != null && tableName.isNotEmpty ? [tableName] : <String>[]);
        final normalizedTableNames = effectiveTableNames
            .map((name) => name.trim())
            .where((name) => name.isNotEmpty)
            .toList();

        txn.update(orderRef, {
          'eventName': eventName,
          'customerName': customerName,
          'customerPhone': customerPhone,
          'partySize': partySize,
          'eventDate': Timestamp.fromDate(normalizedEventDate),
          'eventDurationMinutes': normalizedDuration,
          'setupBufferMinutes': normalizedBuffer,
          'tableId': normalizedTableIds.isNotEmpty
              ? normalizedTableIds.first
              : null,
          'tableName': normalizedTableNames.isNotEmpty
              ? normalizedTableNames.first
              : null,
          'tableIds': normalizedTableIds,
          'tableNames': normalizedTableNames,
          if (fulfillmentType != null)
            'fulfillmentType': fulfillmentType.firestoreValue,
          if (effectiveTargetFulfillment ==
              BulkOrderFulfillmentType.cateringDelivery) ...{
            if (deliveryAddress != null) 'deliveryAddress': deliveryAddress,
            if (deliveryPhone != null) 'deliveryPhone': deliveryPhone,
            if (dispatchTime != null)
              'dispatchTime': Timestamp.fromDate(dispatchTime),
            if (driverNotes != null) 'driverNotes': driverNotes,
          } else ...{
            'deliveryAddress': FieldValue.delete(),
            'deliveryPhone': FieldValue.delete(),
            'dispatchTime': FieldValue.delete(),
            'driverNotes': FieldValue.delete(),
          },
          'notes': notes,
          'lineItems': normalizedLineItems.map((e) => e.toMap()).toList(),
          'subtotalAmount': double.parse(subtotalAmount.toStringAsFixed(2)),
          'totalAmount': totalAmount,
          'advanceDeposit':
              liveOrder.isConfirmed ? liveOrder.advanceDeposit : advanceDeposit,
          'paidAmount':
              liveOrder.isConfirmed ? liveOrder.paidAmount : advanceDeposit,
          'balanceDue': double.parse(
            (totalAmount -
                    (liveOrder.isConfirmed
                        ? liveOrder.paidAmount
                        : advanceDeposit))
                .clamp(0.0, double.infinity)
                .toStringAsFixed(2),
          ),
          'paymentStatus': _paymentStatusFor(
            totalAmount: totalAmount,
            paidAmount:
                liveOrder.isConfirmed ? liveOrder.paidAmount : advanceDeposit,
          ),
          'ingredientReservations':
              newReservations.map((e) => e.toMap()).toList(),
          'procurementSchedule': newProcurement.map((e) => e.toMap()).toList(),
          if (updatedFulfillmentPlan != null)
            'fulfillmentV2': updatedFulfillmentPlan,
          'lastUpdated': FieldValue.serverTimestamp(),
        });

        if (reservationUpdates.isNotEmpty) {
          txn.update(branchRef, reservationUpdates);
        }
      });

      final snap = await _bulkOrdersRef(branchId).doc(orderId).get();
      if (snap.exists) {
        final updatedOrder = BulkOrder.fromFirestore(snap);
        await _syncOrderReservation(
          updatedOrder,
          isConfirmed: isConfirmed || updatedOrder.isConfirmed,
        );
      }

      return newReservations;
    } finally {
      _releaseLock(opKey);
    }
  }

  Future<void> updatePrepStatus({
    required String branchId,
    required String orderId,
    required BulkOrderPrepStatus prepStatus,
  }) async {
    final cleanBranch = branchId.trim();
    final cleanOrder = orderId.trim();
    if (cleanBranch.isEmpty || cleanOrder.isEmpty) {
      throw ArgumentError('Branch ID and order ID are required.');
    }
    await _bulkOrdersRef(cleanBranch).doc(cleanOrder).update({
      'kitchenPrepStatus': prepStatus.firestoreValue,
      'lastUpdated': FieldValue.serverTimestamp(),
    });
  }

  // ── Update Advance Deposit ───────────────────────────────────────────────────

  Future<void> updateAdvanceDeposit({
    required String branchId,
    required String orderId,
    required double amount,
    String? paymentMethod,
    String? registerSessionId,
    String? receiptNumber,
    String? recordedBy,
  }) async {
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError('Advance deposit must be a valid positive amount.');
    }
    await _db.runTransaction((txn) async {
      final ref = _bulkOrdersRef(branchId).doc(orderId);
      final snap = await txn.get(ref);
      if (!snap.exists) throw StateError('Bulk order no longer exists.');
      final order = BulkOrder.fromFirestore(snap);
      if (order.isCancelled || order.isFulfilled) {
        throw StateError(
            'Cannot edit deposit after cancellation or fulfillment.');
      }
      if (amount > order.totalAmount + 0.01) {
        throw ArgumentError('Advance deposit cannot exceed the event total.');
      }
      final newPaidAmount = order.paidAmount > amount ? order.paidAmount : amount;
      final depositDelta = amount - order.advanceDeposit;
      final updateData = <String, dynamic>{
        'advanceDeposit': double.parse(amount.toStringAsFixed(2)),
        'paidAmount': double.parse(newPaidAmount.toStringAsFixed(2)),
        'balanceDue': double.parse(
          (order.totalAmount - newPaidAmount)
              .clamp(0.0, double.infinity)
              .toStringAsFixed(2),
        ),
        'paymentStatus': amount <= 0
            ? 'unpaid'
            : amount >= order.totalAmount
                ? 'paid'
                : 'partial',
        if (paymentMethod != null) 'depositPaymentMethod': paymentMethod,
        if (registerSessionId != null) 'depositRegisterSessionId': registerSessionId,
        if (receiptNumber != null) 'depositReceiptNumber': receiptNumber,
        'depositAdjustedAt': FieldValue.serverTimestamp(),
        'lastUpdated': FieldValue.serverTimestamp(),
      };
      if (depositDelta > 0 && recordedBy != null) {
        updateData['paymentHistory'] = FieldValue.arrayUnion([
          _depositPaymentRecord(
            amount: depositDelta,
            recordedBy: recordedBy,
            paymentMethod: paymentMethod,
            registerSessionId: registerSessionId,
            receiptNumber: receiptNumber,
          ),
        ]);
      }
      txn.update(ref, updateData);
    });
  }

  // ── Get Ingredient Reservation Map ───────────────────────────────────────────

  /// Returns {ingredientId: totalReservedQty} for all confirmed bulk orders.
  /// Used by stock assessment to subtract reserved quantities from available stock.
  /// Values are clamped to >= 0 to guard against stale negative data in Firestore.
  Future<Map<String, double>> getIngredientReservationMap(
      String branchId) async {
    try {
      final snap = await _db.collection(_branchCollection).doc(branchId).get();
      final data = snap.data() ?? {};
      final raw = data['bulkIngredientReservations'];
      if (raw is! Map) return {};
      return raw.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, _safeDouble(v)),
          );
    } catch (e) {
      debugPrint('BulkOrderService: getIngredientReservationMap error: $e');
      return {};
    }
  }

  /// Real-time stream of ingredient reservation map for the POS stock stream.
  Stream<Map<String, double>> streamIngredientReservationMap(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value(const <String, double>{});
    return _db
        .collection(_branchCollection)
        .doc(cleanBranchId)
        .snapshots()
        .map((snap) {
      final data = snap.data() ?? {};
      final raw = data['bulkIngredientReservations'];
      if (raw is! Map) return <String, double>{};
      return raw.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, _safeDouble(v)),
          );
    });
  }

  // ── Preview BOM (for UI ingredient summary before confirming) ────────────────

  Future<List<BulkIngredientReservation>> previewIngredientReservations({
    required String branchId,
    required List<BulkOrderLineItem> lineItems,
    DateTime? eventDate,
  }) async {
    final result = await _computeIngredientBom(
      lineItems,
      branchId,
      eventDate: eventDate,
    );
    return result.reservations;
  }

  // ── Past-Due Reservation Review Count ───────────────────────────────────────

  /// Counts confirmed bulk orders whose event date has passed.
  /// Production orders are never auto-cancelled here; managers must explicitly
  /// fulfill or cancel them from the UI.
  Future<int> countExpiredReservations(String branchId) async {
    final now = TimeUtils.nowQatar();
    final yesterday = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 1));

    try {
      final snap = await _bulkOrdersRef(branchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      int released = 0;
      for (final doc in snap.docs) {
        final order = BulkOrder.fromFirestore(doc);
        final eventDay = DateTime(
          order.eventDate.year,
          order.eventDate.month,
          order.eventDate.day,
        );
        if (eventDay.isBefore(yesterday)) {
          released++;
        }
      }
      return released;
    } catch (e) {
      debugPrint('BulkOrderService: countExpiredReservations error: $e');
      return 0;
    }
  }

  // ── Mark Procurement Item as Procured ────────────────────────────────────────

  /// Marks a deferred perishable ingredient as procured and locks its
  /// reservation in branch stock.
  Future<void> markProcured({
    required String branchId,
    required String orderId,
    required String ingredientId,
    required String procuredBy,
  }) async {
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      final orderSnap = await txn.get(orderRef);
      if (!orderSnap.exists) {
        throw StateError('Bulk order no longer exists.');
      }
      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) {
        throw StateError('Selected branch no longer exists.');
      }

      final order = BulkOrder.fromFirestore(orderSnap);
      if (!order.isConfirmed) {
        throw StateError('Only confirmed bulk orders can be procured.');
      }

      // Find the procurement item
      final procIdx = order.procurementSchedule
          .indexWhere((p) => p.ingredientId == ingredientId && !p.isProcured);
      if (procIdx < 0) {
        throw StateError(
            'Procurement item not found or has already been marked procured.');
      }

      final procItem = order.procurementSchedule[procIdx];

      // Update procurement schedule
      final updatedSchedule = order.procurementSchedule.map((p) {
        if (p.ingredientId == ingredientId && !p.isProcured) {
          return BulkProcurementItem(
            ingredientId: p.ingredientId,
            ingredientName: p.ingredientName,
            totalQty: p.totalQty,
            unit: p.unit,
            procureByDate: p.procureByDate,
            shelfLifeDays: p.shelfLifeDays,
            isProcured: true,
            procuredAt: TimeUtils.nowQatar(),
            procuredBy: procuredBy,
          );
        }
        return p;
      }).toList();

      // Update reservation to mark as no longer deferred
      final updatedReservations = order.ingredientReservations.map((r) {
        if (r.ingredientId == ingredientId && r.isDeferred) {
          return BulkIngredientReservation(
            ingredientId: r.ingredientId,
            ingredientName: r.ingredientName,
            totalQty: r.totalQty,
            unit: r.unit,
            isPerishable: r.isPerishable,
            isDeferred: false, // No longer deferred — now locked
            procureByDate: r.procureByDate,
            shelfLifeDays: r.shelfLifeDays,
          );
        }
        return r;
      }).toList();

      // If server-side fulfillmentV2 exists on this order, synchronize claims
      // so cloud function bulkFulfillOrderV2 will not fail with 'deferred_claim_unresolved'.
      final orderData = orderSnap.data() ?? {};
      final rawFulfillmentV2 = orderData['fulfillmentV2'];
      Map<String, dynamic>? updatedFulfillmentV2;
      if (rawFulfillmentV2 is Map) {
        final f2Map = Map<String, dynamic>.from(rawFulfillmentV2);
        final lines = f2Map['lines'];
        if (lines is List) {
          final updatedLines = lines.map((line) {
            if (line is! Map) return line;
            final lineMap = Map<String, dynamic>.from(line);
            final claims = lineMap['ingredientClaims'];
            if (claims is List) {
              final updatedClaims = claims.map((claim) {
                if (claim is! Map) return claim;
                final claimMap = Map<String, dynamic>.from(claim);
                if (claimMap['ingredientId'] == ingredientId && claimMap['isDeferred'] == true) {
                  claimMap['isDeferred'] = false;
                  claimMap['procuredAt'] = TimeUtils.nowQatar().toIso8601String();
                  claimMap['procuredBy'] = procuredBy;
                }
                return claimMap;
              }).toList();
              lineMap['ingredientClaims'] = updatedClaims;
            }
            return lineMap;
          }).toList();
          f2Map['lines'] = updatedLines;
          f2Map['updatedAt'] = Timestamp.fromDate(TimeUtils.nowQatar());
          updatedFulfillmentV2 = f2Map;
        }
      }

      // Lock this ingredient's reservation in branch stock
      final branchData = branchSnap.data() ?? {};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentVal =
          (rawRes is Map) ? _safeDouble(rawRes[ingredientId]) : 0.0;
      final Map<String, dynamic> orderUpdate = {
        'procurementSchedule': updatedSchedule.map((e) => e.toMap()).toList(),
        'ingredientReservations':
            updatedReservations.map((e) => e.toMap()).toList(),
      };
      if (updatedFulfillmentV2 != null) {
        orderUpdate['fulfillmentV2'] = updatedFulfillmentV2;
      }
      txn.update(orderRef, orderUpdate);
      txn.update(branchRef, {
        'bulkIngredientReservations.$ingredientId':
            currentVal + procItem.totalQty,
      });
    });
  }

  // ── Reservation Audit & Unlock Recovery Engine ────────────────────────────────

  /// Audits branch ingredient reservations against true ground-truth derived
  /// from active confirmed bulk orders AND pending stock transfers.
  Future<Map<String, dynamic>> auditBranchReservations(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      throw ArgumentError('Branch ID is required.');
    }

    final branchSnap = await _branchRef(cleanBranchId).get();
    final rawBranchRes = branchSnap.data()?['bulkIngredientReservations'];
    final currentStored = (rawBranchRes is Map)
        ? rawBranchRes
            .cast<String, dynamic>()
            .map((k, v) => MapEntry(k, _safeDouble(v)))
        : <String, double>{};

    final confirmedOrdersSnap = await _bulkOrdersRef(cleanBranchId)
        .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
        .get();

    final calculatedGroundTruth = <String, double>{};
    final orderSummaries = <Map<String, dynamic>>[];

    for (final doc in confirmedOrdersSnap.docs) {
      final order = BulkOrder.fromFirestore(doc);
      if (!order.isConfirmed) continue;

      final immediateRes = order.immediateReservations;
      orderSummaries.add({
        'id': order.id,
        'eventName': order.eventName,
        'customerName': order.customerName,
        'eventDate': order.eventDate,
        'eventDateDisplay': order.eventDateDisplay,
        'daysUntilEvent': order.daysUntilEvent,
        'needsManagerReview': order.needsManagerReview,
        'advanceDeposit': order.advanceDeposit,
        'totalAmount': order.totalAmount,
        'reservations': immediateRes
            .map((r) => {
                  'ingredientId': r.ingredientId,
                  'ingredientName': r.ingredientName,
                  'qty': r.totalQty,
                  'unit': r.unit,
                })
            .toList(),
      });

      for (final r in immediateRes) {
        if (r.ingredientId.isEmpty || r.totalQty <= 0) continue;
        calculatedGroundTruth.update(
          r.ingredientId,
          (val) => double.parse((val + r.totalQty).toStringAsFixed(4)),
          ifAbsent: () => double.parse(r.totalQty.toStringAsFixed(4)),
        );
      }
    }

    // Ground-truth pending transfer reservations from canonical 'stock_transfers' collection
    final pendingTransfersSnap = await _db
        .collection(AppConstants.collectionStockTransfers)
        .where('sourceBranchId', isEqualTo: cleanBranchId)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .get();

    final groundTruthTransferReservations = <String, double>{};
    for (final doc in pendingTransfersSnap.docs) {
      final data = doc.data();
      final items = data['items'];
      if (items is List) {
        for (final item in items) {
          if (item is! Map) continue;
          final itemType =
              (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
          if (itemType != AppConstants.transferItemTypeIngredient &&
              !item.containsKey('ingredientId')) {
            continue;
          }
          final ingId = (item['ingredientId'] ?? '').toString().trim();
          final qty = _safeDouble(item['quantity']);
          if (ingId.isNotEmpty && qty > 0) {
            groundTruthTransferReservations.update(
              ingId,
              (v) => double.parse((v + qty).toStringAsFixed(4)),
              ifAbsent: () => double.parse(qty.toStringAsFixed(4)),
            );
          }
        }
      }
    }

    // Audit Ingredient document-level branchReservedStocks against pending transfers
    final ingredientsSnap = await _db
        .collection(_ingredientsCollection)
        .where('branchIds', arrayContains: cleanBranchId)
        .get();

    final ingDocReservations = <String, Map<String, dynamic>>{};
    final ingDocDiscrepancies = <String, Map<String, dynamic>>{};
    for (final doc in ingredientsSnap.docs) {
      final data = doc.data();
      final name = (data['name'] ?? doc.id).toString();
      final unit = (data['unit'] ?? '').toString();
      final rawReserved = (data['branchReservedStocks'] as Map?) ?? {};
      final double val = _safeDouble(rawReserved[cleanBranchId]);
      final double targetTransfer = groundTruthTransferReservations[doc.id] ?? 0.0;

      if (val > 0) {
        ingDocReservations[doc.id] = {
          'id': doc.id,
          'name': name,
          'unit': unit,
          'reservedStock': val,
          'expectedTransferReserved': targetTransfer,
        };
      }

      if ((val - targetTransfer).abs() > 0.0001) {
        ingDocDiscrepancies[doc.id] = {
          'id': doc.id,
          'name': name,
          'unit': unit,
          'storedDocReserved': val,
          'expectedTransferReserved': targetTransfer,
          'discrepancy': val - targetTransfer,
          'isPhantom': val > targetTransfer,
        };
      }
    }

    final mismatches = <String, Map<String, dynamic>>{};
    final allKeys = {...currentStored.keys, ...calculatedGroundTruth.keys};
    for (final key in allKeys) {
      final stored = currentStored[key] ?? 0.0;
      final calculated = calculatedGroundTruth[key] ?? 0.0;
      if ((stored - calculated).abs() > 0.0001) {
        mismatches[key] = {
          'storedInBranch': stored,
          'trueGroundTruth': calculated,
          'discrepancy': stored - calculated,
          'isPhantomLock': stored > calculated,
        };
      }
    }

    final hasDiscrepancy = mismatches.isNotEmpty || ingDocDiscrepancies.isNotEmpty;

    return {
      'storedInBranch': currentStored,
      'calculatedGroundTruth': calculatedGroundTruth,
      'mismatches': mismatches,
      'hasDiscrepancy': hasDiscrepancy,
      'confirmedOrders': orderSummaries,
      'totalConfirmedOrders': orderSummaries.length,
      'ingDocReservations': ingDocReservations,
      'ingDocDiscrepancies': ingDocDiscrepancies,
    };
  }

  /// Transaction-safe master recalculation of all system ingredient reservations for a branch.
  /// 1. Scans active confirmed bulk orders and overwrites `Branch.bulkIngredientReservations`.
  /// 2. Scans pending transfers from `stock_transfers` and updates `Ingredients.branchReservedStocks.$branchId`.
  /// 3. Releases orphan pre-made dish portions on `menu_items`.
  /// 4. Cleans any orphan/phantom reserved numbers on ingredient documents via chunked batches.
  Future<Map<String, dynamic>> recalculateBranchReservations(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      throw ArgumentError('Branch ID is required.');
    }

    final opKey = 'recalculate_$cleanBranchId';
    if (!_tryAcquireLock(opKey)) {
      debugPrint('BulkOrderService: recalculateBranchReservations already running for $cleanBranchId');
      return {
        'scannedOrders': 0,
        'cleanedIngredientDocsCount': 0,
        'reservedIngredientsCount': 0,
        'skipped': true,
      };
    }

    try {
      // 1. Calculate ground-truth bulk order reservations
      final confirmedOrdersSnap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      final fulfilledOrdersSnap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.fulfilled.firestoreValue)
          .get();
      final fulfilledBulkOrderIds =
          fulfilledOrdersSnap.docs.map((d) => d.id).toSet();

      final groundTruthBulkReservations = <String, double>{};
      final activeBulkOrderIds = <String>{};
      int scannedCount = 0;

      for (final doc in confirmedOrdersSnap.docs) {
        final order = BulkOrder.fromFirestore(doc);
        if (!order.isConfirmed) continue;
        scannedCount++;
        activeBulkOrderIds.add(order.id);

        // Account for dishes already transferred from Central Kitchen
        final double totalNeededDishes = order.lineItems.fold<double>(0.0, (acc, li) => acc + li.quantity);
        final double totalTransferredDishes = order.lineItems.fold<double>(
          0.0,
          (acc, li) => acc + order.getTransferredPortions(li.menuItemId).clamp(0.0, li.quantity.toDouble()),
        );
        final double transferredRatio = totalNeededDishes > 0
            ? (totalTransferredDishes / totalNeededDishes).clamp(0.0, 1.0)
            : 0.0;
        final double remainingRatio = (1.0 - transferredRatio).clamp(0.0, 1.0);

        for (final reservation in order.immediateReservations) {
          if (reservation.ingredientId.isEmpty || reservation.totalQty <= 0) continue;
          final netQty = double.parse((reservation.totalQty * remainingRatio).toStringAsFixed(4));
          if (netQty <= 0) continue;
          groundTruthBulkReservations.update(
            reservation.ingredientId,
            (val) => double.parse((val + netQty).toStringAsFixed(4)),
            ifAbsent: () => netQty,
          );
        }
      }

      // 2. Calculate ground-truth pending transfer reservations from canonical 'stock_transfers'
      final pendingTransfersSnap = await _db
          .collection(AppConstants.collectionStockTransfers)
          .where('sourceBranchId', isEqualTo: cleanBranchId)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .get();

      final groundTruthTransferReservations = <String, double>{};
      for (final doc in pendingTransfersSnap.docs) {
        final data = doc.data();
        final items = data['items'];
        if (items is List) {
          for (final item in items) {
            if (item is! Map) continue;
            final itemType =
                (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
            if (itemType != AppConstants.transferItemTypeIngredient &&
                !item.containsKey('ingredientId')) {
              continue;
            }
            final ingId = (item['ingredientId'] ?? '').toString().trim();
            final qty = _safeDouble(item['quantity']);
            if (ingId.isNotEmpty && qty > 0) {
              groundTruthTransferReservations.update(
                ingId,
                (v) => double.parse((v + qty).toStringAsFixed(4)),
                ifAbsent: () => double.parse(qty.toStringAsFixed(4)),
              );
            }
          }
        }
      }

      // 3. Release any orphan pre-made dish portions on menu_items
      await DishStockService.releaseBulkOrderPortionsForBranch(
        branchId: cleanBranchId,
        activeBulkOrderIds: activeBulkOrderIds,
        fulfilledBulkOrderIds: fulfilledBulkOrderIds,
      );

      // 4. Update Branch document bulkIngredientReservations
      final branchRef = _branchRef(cleanBranchId);
      await _db.runTransaction((txn) async {
        final branchSnap = await txn.get(branchRef);
        if (branchSnap.exists) {
          txn.update(branchRef, {
            'bulkIngredientReservations': groundTruthBulkReservations,
            'lastReservationSyncAt': FieldValue.serverTimestamp(),
          });
        }
      });

      // 5. Update Ingredients documents branchReservedStocks using chunked batch commits
      final ingredientsSnap = await _db
          .collection(_ingredientsCollection)
          .where('branchIds', arrayContains: cleanBranchId)
          .get();

      final updateOps = <void Function(WriteBatch batch)>[];
      for (final doc in ingredientsSnap.docs) {
        final data = doc.data();
        final Map rawReservedMap = (data['branchReservedStocks'] as Map?) ?? {};
        final double currentReserved = _safeDouble(rawReservedMap[cleanBranchId]);
        final double targetReserved = groundTruthTransferReservations[doc.id] ?? 0.0;

        if ((currentReserved - targetReserved).abs() > 0.0001) {
          updateOps.add((batch) {
            batch.update(doc.reference, {
              'branchReservedStocks.$cleanBranchId': targetReserved,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          });
        }
      }

      if (updateOps.isNotEmpty) {
        await _commitBatchChunks(updateOps);
      }

      await _logReservationAuditRecord(
        branchId: cleanBranchId,
        action: 'recalculate_and_sync',
        actor: 'Staff / Admin',
        details: {
          'scannedConfirmedOrders': scannedCount,
          'cleanedIngredientDocsCount': updateOps.length,
          'bulkReservationsCount': groundTruthBulkReservations.length,
          'transferReservationsCount': groundTruthTransferReservations.length,
        },
      );

      return {
        'scannedOrders': scannedCount,
        'pendingTransfersCount': pendingTransfersSnap.docs.length,
        'reservedIngredientsCount': groundTruthBulkReservations.length,
        'cleanedIngredientDocsCount': updateOps.length,
        'reservations': groundTruthBulkReservations,
        'transferReservations': groundTruthTransferReservations,
      };
    } finally {
      _releaseLock(opKey);
    }
  }

  /// Nuclear Option: Force clears ALL system bulk order ingredient and dish reservations for a branch to 0.0.
  /// 1. Cancels active confirmed bulk orders with audit reason so they do not immediately resurrect on next sync.
  /// 2. Releases all pre-made dish portions from menu_items.
  /// 3. Clears `Branch.bulkIngredientReservations` to `{}`.
  /// 4. Synchronizes `Ingredients.branchReservedStocks.$branchId` to pending transfers only (clearing orphan locks while preserving CK transfers).
  Future<int> forceClearAllSystemReservations(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return 0;

    final opKey = 'force_clear_$cleanBranchId';
    if (!_tryAcquireLock(opKey)) {
      debugPrint('BulkOrderService: forceClearAllSystemReservations already running for $cleanBranchId');
      return 0;
    }

    try {
      // 1. Cancel active confirmed bulk orders to prevent them from immediately re-locking on next auto-sanitize
      final confirmedSnap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      for (final doc in confirmedSnap.docs) {
        try {
          final order = BulkOrder.fromFirestore(doc);
          await cancelBulkOrder(
            branchId: cleanBranchId,
            orderId: order.id,
            ingredientReservations: order.ingredientReservations,
            cancelledBy: 'Admin',
            reason: 'Emergency force reset of all branch reservations',
          );
        } catch (e) {
          debugPrint('BulkOrderService: forceClear error cancelling order ${doc.id}: $e');
        }
      }

      // 2. Release all pre-made dish portions across all menu items for this branch
      await DishStockService.releaseBulkOrderPortionsForBranch(
        branchId: cleanBranchId,
      );

      // 3. Reset Branch doc bulkIngredientReservations
      final branchRef = _branchRef(cleanBranchId);
      await _db.runTransaction((txn) async {
        final snap = await txn.get(branchRef);
        if (snap.exists) {
          txn.update(branchRef, {
            'bulkIngredientReservations': <String, double>{},
            'lastReservationSyncAt': FieldValue.serverTimestamp(),
          });
        }
      });

      // 4. Preserve real pending transfers from 'stock_transfers'
      final pendingTransfersSnap = await _db
          .collection(AppConstants.collectionStockTransfers)
          .where('sourceBranchId', isEqualTo: cleanBranchId)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .get();

      final groundTruthTransferReservations = <String, double>{};
      for (final doc in pendingTransfersSnap.docs) {
        final data = doc.data();
        final items = data['items'];
        if (items is List) {
          for (final item in items) {
            if (item is! Map) continue;
            final itemType =
                (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
            if (itemType != AppConstants.transferItemTypeIngredient &&
                !item.containsKey('ingredientId')) {
              continue;
            }
            final ingId = (item['ingredientId'] ?? '').toString().trim();
            final qty = _safeDouble(item['quantity']);
            if (ingId.isNotEmpty && qty > 0) {
              groundTruthTransferReservations.update(
                ingId,
                (v) => double.parse((v + qty).toStringAsFixed(4)),
                ifAbsent: () => double.parse(qty.toStringAsFixed(4)),
              );
            }
          }
        }
      }

      // 5. Reset orphan branchReservedStocks on Ingredients using chunked batch commits
      final ingredientsSnap = await _db
          .collection(_ingredientsCollection)
          .where('branchIds', arrayContains: cleanBranchId)
          .get();

      final updateOps = <void Function(WriteBatch batch)>[];
      for (final doc in ingredientsSnap.docs) {
        final data = doc.data();
        final Map rawReservedMap = (data['branchReservedStocks'] as Map?) ?? {};
        final double currentReserved = _safeDouble(rawReservedMap[cleanBranchId]);
        final double targetReserved = groundTruthTransferReservations[doc.id] ?? 0.0;

        if ((currentReserved - targetReserved).abs() > 0.0001) {
          updateOps.add((batch) {
            batch.update(doc.reference, {
              'branchReservedStocks.$cleanBranchId': targetReserved,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          });
        }
      }

      if (updateOps.isNotEmpty) {
        await _commitBatchChunks(updateOps);
      }

      await _logReservationAuditRecord(
        branchId: cleanBranchId,
        action: 'force_clear_all_reservations',
        actor: 'Admin',
        details: {
          'cancelledConfirmedOrdersCount': confirmedSnap.docs.length,
          'cleanedIngredientDocsCount': updateOps.length,
          'activeTransfersPreservedCount': groundTruthTransferReservations.length,
        },
      );

      return updateOps.length;
    } finally {
      _releaseLock(opKey);
    }
  }

  /// Force unlocks ingredient reservations for a specific bulk order.
  /// Cancels the order, logs an audit trail entry, and rebuilds branch locks.
  Future<void> forceUnlockBulkOrder({
    required String branchId,
    required String bulkOrderId,
    required String unlockedBy,
    String? reason,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanOrderId.isEmpty) {
      throw ArgumentError('Branch ID and Bulk Order ID are required.');
    }

    final opKey = 'force_unlock_${cleanBranchId}_$cleanOrderId';
    if (!_tryAcquireLock(opKey)) {
      throw StateError('An unlock operation is already in progress for this order.');
    }

    try {
      final orderRef = _bulkOrdersRef(cleanBranchId).doc(cleanOrderId);
      final snap = await orderRef.get();
      if (!snap.exists) {
        throw StateError('Bulk order no longer exists.');
      }
      final order = BulkOrder.fromFirestore(snap);

      await cancelBulkOrder(
        branchId: cleanBranchId,
        orderId: cleanOrderId,
        ingredientReservations: order.ingredientReservations,
        cancelledBy: unlockedBy,
        reason: reason ?? 'Admin force unlocked ingredient reservation',
      );

      // Guaranteed cleanup rebuild
      await recalculateBranchReservations(cleanBranchId);
    } finally {
      _releaseLock(opKey);
    }
  }

  /// Batch releases all stale confirmed bulk orders whose event date is past due.
  Future<int> releaseAllStalePastDueReservations({
    required String branchId,
    required String actor,
  }) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return 0;

    final opKey = 'release_stale_$cleanBranchId';
    if (!_tryAcquireLock(opKey)) {
      debugPrint('BulkOrderService: releaseAllStalePastDueReservations already running for $cleanBranchId');
      return 0;
    }

    try {
      final now = TimeUtils.nowQatar();
      final today = DateTime(now.year, now.month, now.day);

      final snap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      int releasedCount = 0;
      for (final doc in snap.docs) {
        final order = BulkOrder.fromFirestore(doc);
        final eventDay = DateTime(
          order.eventDate.year,
          order.eventDate.month,
          order.eventDate.day,
        );
        // Corrected comparison: release if event date is before today,
        // perfectly aligning with BulkOrder.needsManagerReview.
        if (eventDay.isBefore(today)) {
          try {
            await cancelBulkOrder(
              branchId: cleanBranchId,
              orderId: order.id,
              ingredientReservations: order.ingredientReservations,
              cancelledBy: actor,
              reason: 'Auto-released stale past-due bulk order reservation',
            );
            releasedCount++;
          } catch (e) {
            debugPrint('BulkOrderService: Error releasing stale order ${order.id}: $e');
          }
        }
      }

      if (releasedCount > 0) {
        await recalculateBranchReservations(cleanBranchId);
      }
      return releasedCount;
    } finally {
      _releaseLock(opKey);
    }
  }
}

String _paymentStatusFor({
  required double totalAmount,
  required double paidAmount,
}) {
  if (paidAmount <= 0) return 'unpaid';
  if (paidAmount >= totalAmount - 0.01) return 'paid';
  return 'partial';
}

// ── Internal helpers ──────────────────────────────────────────────────────────

class _IngAccum {
  String name;
  double qty;
  String unit;
  bool isPerishable;
  int? shelfLifeDays;
  _IngAccum({
    required this.name,
    required this.qty,
    required this.unit,
    this.isPerishable = false,
    this.shelfLifeDays,
  });
}

class _BomResult {
  final List<BulkIngredientReservation> reservations;
  final Map<String, double> flatMap; // Only immediate (non-deferred) items
  final List<BulkProcurementItem> procurement;
  const _BomResult({
    required this.reservations,
    required this.flatMap,
    this.procurement = const [],
  });
}

void _validateBulkInput({
  required String branchId,
  required String eventName,
  required String customerName,
  String? customerPhone,
  required int partySize,
  required DateTime eventDate,
  String? tableId,
  String? tableName,
  List<String> tableIds = const [],
  List<String> tableNames = const [],
  String? deliveryAddress,
  String? deliveryPhone,
  String? driverNotes,
  String? notes,
  required List<BulkOrderLineItem> lineItems,
  required double advanceDeposit,
}) {
  if (branchId.trim().isEmpty) {
    throw ArgumentError('Branch is required.');
  }
  if (branchId != branchId.trim() || branchId.length > 120) {
    throw ArgumentError('Branch ID is invalid.');
  }
  if (eventName.trim().isEmpty) {
    throw ArgumentError('Event name is required.');
  }
  if (eventName.length > 200) {
    throw ArgumentError('Event name cannot exceed 200 characters.');
  }
  if (customerName.trim().isEmpty) {
    throw ArgumentError('Customer name is required.');
  }
  if (customerName.length > 120) {
    throw ArgumentError('Customer name cannot exceed 120 characters.');
  }
  if (customerPhone != null && customerPhone.length > 30) {
    throw ArgumentError('Phone number cannot exceed 30 characters.');
  }
  if (partySize <= 0 || partySize > 500) {
    throw ArgumentError('Party size must be between 1 and 500.');
  }
  if (tableId != null && tableId.length > 120) {
    throw ArgumentError('Table ID cannot exceed 120 characters.');
  }
  if (tableName != null && tableName.length > 120) {
    throw ArgumentError('Table name cannot exceed 120 characters.');
  }
  if (tableIds.length > 25 || tableNames.length > 25) {
    throw ArgumentError('A booking can include at most 25 tables.');
  }
  if (tableIds.any((id) => id.trim().isEmpty || id.length > 120) ||
      tableNames.any((name) => name.length > 120)) {
    throw ArgumentError('One of the selected table IDs or names is invalid.');
  }
  if (deliveryAddress != null && deliveryAddress.length > 1000) {
    throw ArgumentError('Delivery address cannot exceed 1,000 characters.');
  }
  if (deliveryPhone != null && deliveryPhone.length > 30) {
    throw ArgumentError('Delivery phone cannot exceed 30 characters.');
  }
  if (driverNotes != null && driverNotes.length > 1000) {
    throw ArgumentError('Driver notes cannot exceed 1,000 characters.');
  }
  if (notes != null && notes.length > 2000) {
    throw ArgumentError('Notes cannot exceed 2,000 characters.');
  }
  final now = TimeUtils.nowQatar();
  if (eventDate.isBefore(now)) {
    throw ArgumentError('Event time has already passed. Choose a future time.');
  }
  if (lineItems.isEmpty || lineItems.length > 500) {
    if (lineItems.length > 500) {
      throw ArgumentError('A bulk order can contain at most 500 menu items.');
    }
    throw ArgumentError('Add at least one menu item.');
  }
  if (lineItems
      .any((item) => item.menuItemId.trim().isEmpty || item.quantity <= 0)) {
    throw ArgumentError(
        'Every bulk order line must have a valid item and quantity.');
  }
  if (lineItems.any((item) =>
      item.menuItemId.length > 200 ||
      item.menuItemName.trim().isEmpty ||
      item.menuItemName.length > 200 ||
      item.categoryName.length > 120 ||
      (item.recipeId?.length ?? 0) > 200 ||
      (item.notes?.length ?? 0) > 1000)) {
    throw ArgumentError('A menu item contains invalid or excessively long data.');
  }
  if (lineItems.any((item) =>
      item.unitPrice < 0 ||
      !item.unitPrice.isFinite ||
      !item.subtotal.isFinite)) {
    throw ArgumentError('Every bulk order line must have a valid price.');
  }
  final totalAmount = lineItems.fold<double>(
      0.0, (runningTotal, item) => runningTotal + item.subtotal);
  if (!totalAmount.isFinite || totalAmount < 0 || totalAmount > 9999999.99) {
    throw ArgumentError(
        'Bulk order total must be between QAR 0 and QAR 9,999,999.99.');
  }
  if (!advanceDeposit.isFinite || advanceDeposit < 0) {
    throw ArgumentError('Advance deposit must be a finite, non-negative amount.');
  }
}

double _safeDouble(dynamic value) {
  if (value is num) {
    final parsed = value.toDouble();
    return parsed.isFinite && parsed > 0 ? parsed : 0.0;
  }
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '').trim());
    if (parsed != null && parsed.isFinite) {
      return parsed.clamp(0.0, double.infinity).toDouble();
    }
  }
  return 0.0;
}

int? _safeIntOrNull(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
