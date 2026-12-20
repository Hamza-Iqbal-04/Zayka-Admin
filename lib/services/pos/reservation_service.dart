// lib/services/pos/reservation_service.dart
// Firestore CRUD service for table reservations.

import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../Screens/management/table_data_utils.dart';
import '../../Widgets/TimeUtils.dart';
import 'reservation_model.dart';
import 'bulk_order_model.dart';

class ReservationService {
  static const String _reservationsSubcollection = 'reservations';
  static const String _reservationLocksSubcollection = 'reservationLocks';
  static const String _branchCollection = 'Branch';
  static const Duration holdBeforeReservation = Duration(minutes: 30);
  static const Duration holdAfterReservation = Duration(minutes: 15);
  static const Duration noShowGracePeriod = Duration(minutes: 15);
  static const int defaultDurationMinutes = 90;
  static const int maxDurationMinutes = 1440;
  static const int lockSlotMinutes = 15;

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> _reservations(String branchId) =>
      _db.collection(_branchCollection).doc(branchId).collection(
            _reservationsSubcollection,
          );

  CollectionReference<Map<String, dynamic>> _reservationLocks(
          String branchId) =>
      _db.collection(_branchCollection).doc(branchId).collection(
            _reservationLocksSubcollection,
          );

  Stream<List<TableReservation>> streamTodayReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final now = TimeUtils.nowQatar();
    final start = TimeUtils.startOfRestaurantDay(now);
    final end = TimeUtils.endOfRestaurantDay(now);

    return _reservations(branchId)
        .where('dateTime', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('dateTime', isLessThanOrEqualTo: Timestamp.fromDate(end))
        .orderBy('dateTime')
        .snapshots()
        .map(_fromSnapshot);
  }

  Stream<List<TableReservation>> streamUpcomingReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final start = TimeUtils.startOfRestaurantDay(TimeUtils.nowQatar());

    return _reservations(branchId)
        .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
        .where('dateTime', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .orderBy('dateTime')
        .snapshots()
        .map(_fromSnapshot);
  }

  Stream<List<TableReservation>> streamAllReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    return _reservations(branchId)
        .orderBy('dateTime', descending: true)
        .limit(75)
        .snapshots()
        .map(_fromSnapshot);
  }

  Stream<List<TableReservation>> streamFloorReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final now = TimeUtils.nowQatar();
    final start = TimeUtils.startOfRestaurantDay(now);
    final end = start.add(const Duration(days: 2));

    return _reservations(branchId)
        .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
        .where('dateTime', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('dateTime', isLessThan: Timestamp.fromDate(end))
        .orderBy('dateTime')
        .snapshots()
        .map((snap) => _fromSnapshot(snap)
            .where((reservation) => reservation.effectiveTableIds.isNotEmpty)
            .toList());
  }

  Stream<List<TableReservation>> streamActiveReservationsForDate(
    String branchId,
    DateTime date,
  ) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final dayStart = TimeUtils.startOfRestaurantDay(date);
    final start =
        dayStart.subtract(const Duration(minutes: maxDurationMinutes));
    final end = TimeUtils.endOfRestaurantDay(date)
        .add(const Duration(minutes: defaultDurationMinutes));

    return _reservations(branchId)
        .where('status', whereIn: [
          ReservationStatus.upcoming.firestoreValue,
          ReservationStatus.seated.firestoreValue,
        ])
        .limit(500)
        .snapshots()
        .map((snap) => _fromSnapshot(snap).where((reservation) {
              return reservation.dateTime.isBefore(end) &&
                  reservation.endTime.isAfter(start);
            }).toList());
  }

  static bool windowsOverlap({
    required DateTime firstStart,
    required int firstDurationMinutes,
    required DateTime secondStart,
    required int secondDurationMinutes,
  }) {
    final firstEnd = firstStart.add(Duration(minutes: firstDurationMinutes));
    final secondEnd = secondStart.add(Duration(minutes: secondDurationMinutes));
    return firstStart.isBefore(secondEnd) && firstEnd.isAfter(secondStart);
  }

  static TableReservation? firstConflictForWindow({
    required Iterable<TableReservation> reservations,
    required String tableId,
    required DateTime dateTime,
    int durationMinutes = defaultDurationMinutes,
    String? excludeReservationId,
    bool includeSeated = false,
  }) {
    final cleanTableId = tableId.trim();
    if (cleanTableId.isEmpty) return null;
    final cleanExclude = excludeReservationId?.trim();
    for (final reservation in reservations) {
      if (cleanExclude != null &&
          cleanExclude.isNotEmpty &&
          reservation.id == cleanExclude) {
        continue;
      }
      final isBlockingStatus =
          reservation.isUpcoming || (includeSeated && reservation.isSeated);
      if (!isBlockingStatus ||
          !reservation.effectiveTableIds.contains(cleanTableId)) {
        continue;
      }
      if (windowsOverlap(
        firstStart: dateTime,
        firstDurationMinutes: durationMinutes,
        secondStart: reservation.dateTime,
        secondDurationMinutes: reservation.durationMinutes,
      )) {
        return reservation;
      }
    }
    return null;
  }

  bool canMarkNoShow(TableReservation reservation, {DateTime? now}) {
    if (!reservation.isUpcoming) return false;
    final current = now ?? TimeUtils.nowQatar();
    final arrivalBase = reservation.eventStartTime ?? reservation.dateTime;
    final allowedAt = arrivalBase.add(noShowGracePeriod);
    return !current.isBefore(allowedAt);
  }

  Future<String> createReservation({
    required String branchId,
    required String tableId,
    required String tableName,
    List<String>? tableIds,
    List<String>? tableNames,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime dateTime,
    String? notes,
    required String createdBy,
    int durationMinutes = defaultDurationMinutes,
    bool bypassKitchenPacing = false,
  }) async {
    final normalizedDate = TimeUtils.getRestaurantTime(dateTime);
    final normalizedDuration = durationMinutes.clamp(15, 1440).toInt();
    final effectiveTableIds = (tableIds != null && tableIds.isNotEmpty)
        ? _normalizeIds(tableIds)
        : _normalizeIds([tableId]);
    final effectiveTableNames = (tableNames != null && tableNames.isNotEmpty)
        ? tableNames
        : [tableName.trim().isEmpty ? 'Table $tableId' : tableName.trim()];

    if (effectiveTableIds.isEmpty) {
      throw ArgumentError('At least one table is required.');
    }

    _validateReservationInput(
      branchId: branchId,
      tableId: effectiveTableIds.first,
      customerName: customerName,
      partySize: partySize,
      dateTime: normalizedDate,
      durationMinutes: normalizedDuration,
    );

    // Kitchen Cover Pacing Check: throttle if covers in slot exceed limit
    if (!bypassKitchenPacing) {
      final pacing = await checkKitchenCoverPacing(
        branchId: branchId,
        slot: normalizedDate,
        partySize: partySize,
      );
      if (pacing.isThrottled) {
        throw StateError(
          'Kitchen capacity reached for this time slot (max ${pacing.maxCoversAllowed} covers). Capacity remaining: ${pacing.remainingCapacity}.',
        );
      }
    }

    final primaryTableId = effectiveTableIds.first;
    final primaryTableName = effectiveTableNames.first;

    final reservation = TableReservation(
      id: '',
      branchIds: [branchId],
      tableId: primaryTableId,
      tableName: primaryTableName,
      tableIds: effectiveTableIds,
      tableNames: effectiveTableNames,
      customerName: customerName.trim(),
      customerPhone: _cleanOptional(customerPhone),
      partySize: partySize,
      dateTime: normalizedDate,
      durationMinutes: normalizedDuration,
      notes: _cleanOptional(notes),
      status: ReservationStatus.upcoming,
      createdBy: createdBy.trim().isEmpty ? 'Staff' : createdBy.trim(),
      createdAt: TimeUtils.nowQatar(),
    );

    final reservationRef = _reservations(branchId).doc();
    final branchRef = _db.collection(_branchCollection).doc(branchId);
    final lockRefs = _reservationLockRefsForTables(
      branchId: branchId,
      tableIds: effectiveTableIds,
      dateTime: normalizedDate,
      durationMinutes: normalizedDuration,
    );
    final now = TimeUtils.nowQatar();

    await _db.runTransaction((txn) async {
      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) {
        throw StateError('Selected branch no longer exists.');
      }
      final lockSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final lockRef in lockRefs) {
        lockSnaps.add(await txn.get(lockRef));
      }
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);
      final tables = _readTables(branchData);

      // Validate all constituent tables exist & compute combined capacity
      int combinedCapacity = 0;
      for (final tid in effectiveTableIds) {
        final table = _readTable(tables[tid]);
        if (table == null) {
          throw StateError('Selected table ($tid) no longer exists.');
        }
        final seats = TableDataUtils.parseSeats(
              table['seats'] ?? table['capacity'] ?? table['seatCount'],
            ) ??
            0;
        combinedCapacity += seats;
      }

      if (combinedCapacity > 0 && partySize > combinedCapacity) {
        throw StateError(
            'Party size exceeds combined table capacity ($combinedCapacity seats).');
      }

      final shouldHold = shouldHoldTable(
        normalizedDate,
        now: now,
        durationMinutes: normalizedDuration,
      );
      if (shouldHold) {
        for (final tid in effectiveTableIds) {
          final table = _readTable(tables[tid])!;
          _validateTableCanBeHeld(table);
        }
      }
      _assertReservationLocksAvailable(
        lockSnaps,
        requestingReservationId: reservationRef.id,
      );

      txn.set(reservationRef, reservation.toMap(branchId: branchId));
      for (final lockRef in lockRefs) {
        txn.set(
            lockRef,
            {
              'branchIds': [branchId],
              'tableId': extractLockTableId(lockRef.id),
              'reservationId': reservationRef.id,
              'customerName': reservation.customerName,
              'startAtMs': reservation.startAtMs,
              'endAtMs': reservation.endAtMs,
              'status': 'active',
              'createdBy': reservation.createdBy,
              'createdAt': FieldValue.serverTimestamp(),
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
      }
      if (shouldHold) {
        final updates = <String, Object?>{};
        for (final tid in effectiveTableIds) {
          updates['$tableRoot.$tid.status'] = 'reserved';
          updates['$tableRoot.$tid.reservationId'] = reservationRef.id;
          updates['$tableRoot.$tid.reservationCustomer'] =
              reservation.customerName;
          updates['$tableRoot.$tid.reservationTime'] =
              Timestamp.fromDate(normalizedDate);
        }
        txn.update(branchRef, updates);
      }
    });

    return reservationRef.id;
  }

  Future<ReservationActionResult> seatReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? overrideTableId,
    String? overrideTableName,
    String? handledBy,
  }) async {
    return _transitionReservation(
      branchId: branchId,
      reservationId: reservationId,
      tableId: tableId,
      overrideTableId: overrideTableId,
      overrideTableName: overrideTableName,
      targetStatus: ReservationStatus.seated,
      timestampField: 'seatedAt',
      handledBy: handledBy,
    );
  }

  Future<ReservationActionResult> cancelReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
  }) async {
    return _transitionReservation(
      branchId: branchId,
      reservationId: reservationId,
      tableId: tableId,
      targetStatus: ReservationStatus.cancelled,
      timestampField: 'cancelledAt',
      handledBy: handledBy,
    );
  }

  Future<ReservationActionResult> markNoShow({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
  }) async {
    return _transitionReservation(
      branchId: branchId,
      reservationId: reservationId,
      tableId: tableId,
      targetStatus: ReservationStatus.noShow,
      timestampField: 'noShowAt',
      handledBy: handledBy,
    );
  }

  Future<ReservationActionResult> cancelSeatedReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
  }) async {
    return _transitionReservation(
      branchId: branchId,
      reservationId: reservationId,
      tableId: tableId,
      targetStatus: ReservationStatus.cancelled,
      timestampField: 'cancelledAt',
      handledBy: handledBy,
    );
  }

  /// Records that the guest has arrived and is waiting for their assigned table to become vacant or clean.
  Future<ReservationActionResult> markGuestWaiting({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
    String? note,
  }) async {
    final resRef = _reservations(branchId).doc(reservationId);
    final actor = _cleanOptional(handledBy) ?? 'Staff';
    final now = TimeUtils.nowQatar();

    await _db.runTransaction((txn) async {
      final resSnap = await txn.get(resRef);
      if (!resSnap.exists) throw StateError('Reservation no longer exists.');
      final reservation = TableReservation.fromFirestore(resSnap);
      if (reservation.isTerminal) {
        throw StateError(
          'This reservation was already handled as ${reservation.status.displayLabel}.',
        );
      }
      if (!reservation.isUpcoming) {
        throw StateError(
          'Only upcoming reservations can be marked as waiting.',
        );
      }

      txn.update(resRef, {
        'guestWaiting': true,
        'guestArrivedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': 'guest_waiting',
            'by': actor,
            'at': Timestamp.fromDate(now),
            if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
          }
        ]),
      });
    });

    return const ReservationActionResult(
      status: ReservationStatus.upcoming,
      message: 'Guest marked as waiting. Table reservation hold is maintained.',
    );
  }

  /// Clears the guest waiting flag if set in error.
  Future<ReservationActionResult> cancelGuestWaiting({
    required String branchId,
    required String reservationId,
    String? handledBy,
  }) async {
    final resRef = _reservations(branchId).doc(reservationId);
    final actor = _cleanOptional(handledBy) ?? 'Staff';
    final now = TimeUtils.nowQatar();

    await _db.runTransaction((txn) async {
      final resSnap = await txn.get(resRef);
      if (!resSnap.exists) throw StateError('Reservation no longer exists.');
      final reservation = TableReservation.fromFirestore(resSnap);
      if (reservation.isTerminal) {
        throw StateError(
          'This reservation was already handled as ${reservation.status.displayLabel}.',
        );
      }

      txn.update(resRef, {
        'guestWaiting': false,
        'guestArrivedAt': FieldValue.delete(),
        'updatedAt': FieldValue.serverTimestamp(),
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': 'guest_waiting_cancelled',
            'by': actor,
            'at': Timestamp.fromDate(now),
          }
        ]),
      });
    });

    return const ReservationActionResult(
      status: ReservationStatus.upcoming,
      message: 'Guest waiting status cleared.',
    );
  }

  /// Completes an upcoming or waiting reservation where the guest arrived, dined, and left
  /// but staff forgot to tap "Seat Now" earlier.
  Future<ReservationActionResult> completeReservationOverride({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
    String? reason,
  }) async {
    return _transitionReservation(
      branchId: branchId,
      reservationId: reservationId,
      tableId: tableId,
      targetStatus: ReservationStatus.completed,
      timestampField: 'completedAt',
      handledBy: handledBy,
      isOverride: true,
      overrideReason:
          reason ?? 'Guest arrived, dined, and left (manual override)',
    );
  }

  /// Completes a seated reservation when guest dining/payment is finalized.
  Future<ReservationActionResult> completeReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
    String? reason,
  }) async {
    return _transitionReservation(
      branchId: branchId,
      reservationId: reservationId,
      tableId: tableId,
      targetStatus: ReservationStatus.completed,
      timestampField: 'completedAt',
      handledBy: handledBy,
      overrideReason: reason,
    );
  }

  /// Real-time inspects if a table is ready for seating.
  Future<TableSeatingAvailability> checkTableAvailabilityForSeating({
    required String branchId,
    required String tableId,
    required String reservationId,
    List<String>? tableIds,
  }) async {
    final cleanBranchId = branchId.trim();
    final normalizedIds = (tableIds != null && tableIds.isNotEmpty
            ? tableIds
            : <String>[tableId])
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final cleanTableId = normalizedIds.isNotEmpty ? normalizedIds.first : '';
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) {
      return TableSeatingAvailability(
        isAvailable: false,
        status: 'unknown',
        tableName: 'Table $tableId',
        reason: 'Invalid branch or table identifier.',
      );
    }

    try {
      final branchSnap =
          await _db.collection(_branchCollection).doc(cleanBranchId).get();
      if (!branchSnap.exists) {
        return TableSeatingAvailability(
          isAvailable: false,
          status: 'unknown',
          tableName: 'Table $cleanTableId',
          reason: 'Selected branch no longer exists.',
        );
      }
      final branchData = branchSnap.data() ?? {};
      final tables = _readTables(branchData);

      var allAlreadySeated = true;
      String? firstTableName;
      for (final tid in normalizedIds) {
        final table = _readTable(tables[tid]);
        if (table == null) {
          return TableSeatingAvailability(
            isAvailable: false,
            status: 'not_found',
            tableName: 'Table $tid',
            reason: 'Selected table $tid no longer exists.',
          );
        }

        final tableName = table['name']?.toString() ?? 'Table $tid';
        firstTableName ??= tableName;
        final status = (table['status'] ?? 'available').toString().toLowerCase();
        final tableResId = table['reservationId']?.toString();
        final occupiedResId = table['occupiedReservationId']?.toString();

        if (status == 'occupied' && occupiedResId == reservationId) {
          continue;
        }
        allAlreadySeated = false;

        if (status == 'occupied') {
          final guestCount = table['guestCount']?.toString();
          return TableSeatingAvailability(
            isAvailable: false,
            status: 'occupied',
            tableName: tableName,
            reason: '$tableName is currently occupied by active diners.',
            occupantDetails:
                guestCount != null ? '$guestCount guests seated' : null,
          );
        }

        if (status == 'dirty') {
          return TableSeatingAvailability(
            isAvailable: false,
            status: 'dirty',
            tableName: tableName,
            reason: '$tableName needs bussing & cleaning before seating.',
          );
        }

        if (status == 'reserved' &&
            tableResId != null &&
            tableResId.isNotEmpty &&
            tableResId != reservationId) {
          return TableSeatingAvailability(
            isAvailable: false,
            status: 'reserved_other',
            tableName: tableName,
            reason: '$tableName is currently held for another upcoming reservation.',
          );
        }
      }

      if (allAlreadySeated) {
        return TableSeatingAvailability(
          isAvailable: true,
          status: 'already_seated',
          tableName: firstTableName ?? 'Table $cleanTableId',
        );
      }

      return TableSeatingAvailability(
        isAvailable: true,
        status: 'available',
        tableName: firstTableName ?? 'Table $cleanTableId',
      );
    } catch (e) {
      debugPrint('ReservationService: checkTableAvailability error: $e');
      return TableSeatingAvailability(
        isAvailable: true,
        status: 'available',
        tableName: 'Table $cleanTableId',
      );
    }
  }

  /// Completes any active/seated reservation associated with [tableId].
  /// Safe to call during table clearance, payment settlement, or force-clear.
  Future<void> completeSeatedReservationForTable({
    required String branchId,
    required String tableId,
    String? reservationId,
    String? actor,
    String? reason,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanTableId = tableId.trim();
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) return;

    try {
      String? targetResId = reservationId?.trim();

      // 1. If targetResId is not provided, look it up from the table in Branch document
      if (targetResId == null || targetResId.isEmpty) {
        final branchSnap =
            await _db.collection(_branchCollection).doc(cleanBranchId).get();
        if (branchSnap.exists) {
          final branchData = branchSnap.data() ?? {};
          final tables = _readTables(branchData);
          final table = _readTable(tables[cleanTableId]);
          if (table != null) {
            targetResId = table['occupiedReservationId']?.toString().trim();
          }
        }
      }

      final matchingDocs = <DocumentSnapshot<Map<String, dynamic>>>[];

      // 2. If targetResId is identified, load that specific document
      if (targetResId != null && targetResId.isNotEmpty) {
        final resRef = _reservations(cleanBranchId).doc(targetResId);
        final resSnap = await resRef.get();
        if (resSnap.exists) {
          matchingDocs.add(resSnap);
        }
      }

      // 3. Fallback: if targetResId was already cleared from branch table (e.g. during payment
      // or table dirty update), query active seated reservations specifically for this table.
      // NOTE: We strictly filter by status == 'seated' so upcoming reservations/holds are NEVER affected.
      if (matchingDocs.isEmpty) {
        final q1 = await _reservations(cleanBranchId)
            .where('tableId', isEqualTo: cleanTableId)
            .where('status', isEqualTo: ReservationStatus.seated.firestoreValue)
            .limit(5)
            .get();
        matchingDocs.addAll(q1.docs);

        final q2 = await _reservations(cleanBranchId)
            .where('tableIds', arrayContains: cleanTableId)
            .where('status', isEqualTo: ReservationStatus.seated.firestoreValue)
            .limit(5)
            .get();
        for (final doc in q2.docs) {
          if (!matchingDocs.any((d) => d.id == doc.id)) {
            matchingDocs.add(doc);
          }
        }
      }

      if (matchingDocs.isEmpty) return;

      for (final resSnap in matchingDocs) {
        final reservation = TableReservation.fromFirestore(resSnap);

        // Only complete if reservation was actually seated (never complete unseated/upcoming reservations)
        if (reservation.status != ReservationStatus.seated) continue;

        await completeReservation(
          branchId: cleanBranchId,
          reservationId: resSnap.id,
          tableId: reservation.tableId.isNotEmpty
              ? reservation.tableId
              : cleanTableId,
          handledBy: actor ?? 'System',
          reason: reason ?? 'Table dining completed and cleared',
        );
      }
    } catch (e) {
      debugPrint(
          'ReservationService: completeSeatedReservationForTable failed non-fatally: $e');
    }
  }

  Future<Map<String, dynamic>> getAvailableTables(String branchId) async {
    try {
      await syncReservationHoldsForBranch(branchId);
      final snap = await _db.collection(_branchCollection).doc(branchId).get();
      final data = snap.data() ?? {};
      return _readTables(data);
    } catch (e) {
      debugPrint('ReservationService: Error fetching tables: $e');
      return {};
    }
  }

  Future<TableReservation?> getCurrentTableHold({
    required String branchId,
    required String tableId,
  }) async {
    if (branchId.trim().isEmpty || tableId.trim().isEmpty) return null;
    await syncReservationHoldsForBranch(branchId);
    final branchSnap =
        await _db.collection(_branchCollection).doc(branchId).get();
    final branchData = branchSnap.data() ?? {};
    final table = _readTable(_readTables(branchData)[tableId]);
    if (table == null) return null;
    if ((table['status'] ?? '').toString().toLowerCase() != 'reserved') {
      return null;
    }
    final reservationId = table['reservationId']?.toString();
    if (reservationId == null || reservationId.isEmpty) return null;
    final resSnap = await _reservations(branchId).doc(reservationId).get();
    if (!resSnap.exists) return null;
    final reservation = TableReservation.fromFirestore(resSnap);
    if (!reservation.isUpcoming) return null;
    if (!shouldHoldTable(
      reservation.dateTime,
      durationMinutes: reservation.durationMinutes,
    )) {
      return null;
    }
    return reservation;
  }

  Future<void> syncReservationHoldsForBranch(String branchId) async {
    if (branchId.trim().isEmpty) return;
    try {
      final now = TimeUtils.nowQatar();
      final dayStart = TimeUtils.startOfRestaurantDay(now);
      final queryStart =
          dayStart.subtract(const Duration(minutes: maxDurationMinutes));
      final dayEnd = dayStart.add(const Duration(days: 2));
      final reservations = await _fetchUpcomingReservationsForWindow(
        branchId: branchId,
        start: queryStart,
        end: dayEnd,
      );
      final activeById = {
        for (final reservation in reservations)
          if (reservation.id.isNotEmpty) reservation.id: reservation,
      };

      final branchRef = _db.collection(_branchCollection).doc(branchId);
      await _db.runTransaction((txn) async {
        final branchSnap = await txn.get(branchRef);
        if (!branchSnap.exists) return;
        final branchData = branchSnap.data() ?? {};
        final tableRoot = _tablesRootKey(branchData);
        final tables = _readTables(branchData);
        final updates = <String, Object?>{};
        final releasedTables = <String>{};

        for (final entry in tables.entries) {
          final tableId = entry.key;
          final table = _readTable(entry.value);
          if (table == null) continue;
          final status = (table['status'] ?? '').toString().toLowerCase();
          final reservationId = table['reservationId']?.toString();
          if (status != 'reserved' || reservationId == null) continue;
          final reservation = activeById[reservationId];
          final stillHeld = reservation != null &&
              reservation.effectiveTableIds.contains(tableId) &&
              shouldHoldTable(
                reservation.dateTime,
                now: now,
                durationMinutes: reservation.durationMinutes,
              );
          if (!stillHeld) {
            releasedTables.add(tableId);
            updates['$tableRoot.$tableId.status'] =
                _statusAfterReservationRelease(table);
            updates['$tableRoot.$tableId.reservationId'] = FieldValue.delete();
            updates['$tableRoot.$tableId.reservationCustomer'] =
                FieldValue.delete();
            updates['$tableRoot.$tableId.reservationTime'] = FieldValue.delete();
          }
        }

        for (final reservation in reservations) {
          if (!shouldHoldTable(
            reservation.dateTime,
            now: now,
            durationMinutes: reservation.durationMinutes,
          )) {
            continue;
          }
          for (final tid in reservation.effectiveTableIds) {
            final table = _readTable(tables[tid]);
            if (table == null) continue;
            final wasReleased = releasedTables.contains(tid);
            final status = wasReleased
                ? _statusAfterReservationRelease(table)
                : (table['status'] ?? 'available').toString().toLowerCase();
            final reservationId =
                wasReleased ? null : table['reservationId']?.toString();
            if (status == 'occupied' || status == 'dirty') continue;
            if (status == 'reserved' &&
                reservationId != null &&
                reservationId.isNotEmpty &&
                reservationId != reservation.id) {
              continue;
            }
            updates['$tableRoot.$tid.status'] = 'reserved';
            updates['$tableRoot.$tid.reservationId'] = reservation.id;
            updates['$tableRoot.$tid.reservationCustomer'] =
                reservation.customerName;
            updates['$tableRoot.$tid.reservationTime'] =
                Timestamp.fromDate(reservation.dateTime);
          }
        }

        if (updates.isNotEmpty) {
          txn.update(branchRef, updates);
        }
      });
    } catch (e) {
      debugPrint('ReservationService: hold sync skipped: $e');
    }
  }

  static bool shouldHoldTableWindow(
    DateTime reservationTime, {
    DateTime? now,
    int durationMinutes = defaultDurationMinutes,
  }) {
    final current = now ?? TimeUtils.nowQatar();
    if (durationMinutes >= 1440) {
      final end = reservationTime.add(Duration(minutes: durationMinutes));
      return !current.isBefore(reservationTime) && !current.isAfter(end);
    }
    final start = reservationTime.subtract(holdBeforeReservation);
    // Multi-hour bulk events (> 90m) stay held across their setup + event duration;
    // standard reservations stay held until the no-show grace expires (+15m).
    final end = durationMinutes > defaultDurationMinutes
        ? reservationTime.add(Duration(minutes: durationMinutes))
        : reservationTime.add(holdAfterReservation);
    return !current.isBefore(start) && !current.isAfter(end);
  }

  bool shouldHoldTable(
    DateTime reservationTime, {
    DateTime? now,
    int durationMinutes = defaultDurationMinutes,
  }) =>
      shouldHoldTableWindow(
        reservationTime,
        now: now,
        durationMinutes: durationMinutes,
      );

  static String displayReservationError(Object? error) {
    final raw = error?.toString() ?? '';
    final stripped = raw
        .replaceFirst(
            RegExp(r'^(Bad state|Invalid argument\(s\)|Exception):\s*'), '')
        .trim();
    final message = stripped.isEmpty ? raw : stripped;
    final normalized = message.toLowerCase();

    if (normalized.contains('active reservation during that time')) {
      return 'This table is already booked for that time. Choose another slot.';
    }
    if (normalized.contains('reservation no longer exists')) {
      return 'This reservation no longer exists. Refresh reservations and try again.';
    }
    if (normalized.contains('already handled')) {
      return message;
    }
    if (normalized.contains('no show can be used')) {
      return 'No Show can be used 15 minutes after the reservation time.';
    }
    if (normalized.contains('selected branch no longer exists')) {
      return 'The selected branch changed. Refresh and try again.';
    }
    if (normalized.contains('selected table no longer exists') ||
        normalized.contains('reservation table changed')) {
      return 'This table changed. Refresh reservations and try again.';
    }
    if (normalized.contains('party size exceeds')) {
      return 'Party size exceeds this table capacity.';
    }
    if (normalized.contains('occupied')) {
      return 'This table is currently occupied. Choose another table or open the active table.';
    }
    if (normalized.contains('dirty') || normalized.contains('cleaning')) {
      return 'This table needs cleaning before it can be reserved.';
    }
    if (normalized.contains('past')) {
      return 'Reservation time cannot be in the past.';
    }
    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      return 'You do not have permission to update this reservation.';
    }
    if (message.isNotEmpty && !message.contains('package:')) return message;
    return 'Reservation could not be updated. Refresh and try again.';
  }

  List<TableReservation> _fromSnapshot(
    QuerySnapshot<Map<String, dynamic>> snap,
  ) {
    return snap.docs.map((doc) => TableReservation.fromFirestore(doc)).toList()
      ..sort((a, b) => a.dateTime.compareTo(b.dateTime));
  }

  Future<ReservationActionResult> _transitionReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? overrideTableId,
    String? overrideTableName,
    required ReservationStatus targetStatus,
    required String timestampField,
    String? handledBy,
    bool isOverride = false,
    String? overrideReason,
  }) async {
    final resRef = _reservations(branchId).doc(reservationId);
    final branchRef = _db.collection(_branchCollection).doc(branchId);
    final actor = _cleanOptional(handledBy) ?? 'Staff';
    final now = TimeUtils.nowQatar();

    await _db.runTransaction((txn) async {
      final resSnap = await txn.get(resRef);
      if (!resSnap.exists) throw StateError('Reservation no longer exists.');
      final reservation = TableReservation.fromFirestore(resSnap);
      if (reservation.isTerminal) {
        throw StateError(
          'This reservation was already handled as ${reservation.status.displayLabel}.',
        );
      }
      if (!reservation.isUpcoming &&
          !reservation.isSeated &&
          !(targetStatus == ReservationStatus.completed ||
              targetStatus == ReservationStatus.cancelled)) {
        throw StateError(
          'This reservation was already handled as ${reservation.status.displayLabel}.',
        );
      }
      if (targetStatus == ReservationStatus.noShow &&
          !canMarkNoShow(reservation, now: now)) {
        throw StateError(
          'No Show can be used 15 minutes after the reservation time.',
        );
      }
      if (reservation.effectiveTableIds.isNotEmpty &&
          !reservation.effectiveTableIds.contains(tableId) &&
          overrideTableId == null) {
        throw StateError(
            'Reservation table changed. Please refresh and retry.');
      }

      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) {
        throw StateError('Selected branch no longer exists.');
      }
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);

      final effectiveTableId =
          (overrideTableId != null && overrideTableId.trim().isNotEmpty)
              ? overrideTableId.trim()
              : tableId;

      final tables = _readTables(branchData);
      final table = _readTable(tables[effectiveTableId]);
      if (table == null) {
        throw StateError('Selected table no longer exists.');
      }
      final effectiveTableName =
          (overrideTableName != null && overrideTableName.trim().isNotEmpty)
              ? overrideTableName.trim()
              : (table['name']?.toString() ?? 'Table $effectiveTableId');

      final reservationTableIds = reservation.tableIds.isNotEmpty
          ? reservation.tableIds
          : (reservation.tableId.isNotEmpty ? [reservation.tableId] : [tableId]);

      final effectiveTableIds =
          (overrideTableId != null && overrideTableId.trim().isNotEmpty)
              ? [overrideTableId.trim()]
              : reservationTableIds;

      final lockRefs = _reservationLockRefsForTables(
        branchId: branchId,
        tableIds: reservationTableIds,
        dateTime: reservation.dateTime,
        durationMinutes: reservation.durationMinutes,
      );
      final lockSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final lockRef in lockRefs) {
        lockSnaps.add(await txn.get(lockRef));
      }

      List<DocumentReference<Map<String, dynamic>>> overrideLockRefs = const [];
      if (overrideTableId != null &&
          overrideTableId.trim().isNotEmpty &&
          targetStatus == ReservationStatus.seated) {
        overrideLockRefs = _reservationLockRefsForTables(
          branchId: branchId,
          tableIds: [effectiveTableId],
          dateTime: reservation.dateTime,
          durationMinutes: reservation.durationMinutes,
        );
        final overrideSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
        for (final ref in overrideLockRefs) {
          overrideSnaps.add(await txn.get(ref));
        }
        _assertReservationLocksAvailable(
          overrideSnaps,
          requestingReservationId: reservationId,
        );
      }

      DocumentReference<Map<String, dynamic>>? bulkOrderRef;
      bool bulkOrderExists = false;
      if (overrideTableId != null &&
          reservation.bookingType == 'bulk_order' &&
          (reservation.bookingId?.trim().isNotEmpty ?? false)) {
        bulkOrderRef = _db
            .collection(_branchCollection)
            .doc(branchId)
            .collection('bulkOrders')
            .doc(reservation.bookingId!.trim());
        final bulkSnap = await txn.get(bulkOrderRef);
        bulkOrderExists = bulkSnap.exists;
      }

      if (targetStatus == ReservationStatus.cancelled && reservation.isSeated) {
        for (final tid in effectiveTableIds) {
          final t = _readTable(tables[tid]);
          if (t != null &&
              t['occupiedReservationId']?.toString() == reservationId &&
              _hasActiveTableBlocker(t)) {
            throw StateError(
              'Table ${t['name'] ?? tid} has active POS/QR orders. Close or void the table order before cancelling this seated reservation.',
            );
          }
        }
      }

      if (targetStatus == ReservationStatus.seated) {
        if (reservation.status == ReservationStatus.seated &&
            table['occupiedReservationId']?.toString() == reservationId) {
          // Idempotent: this reservation is already seated on this table
          return;
        }
        for (final tid in effectiveTableIds) {
          final targetTable = _readTable(tables[tid]);
          if (targetTable == null) {
            throw StateError('Selected table $tid no longer exists.');
          }
          final tStatus = (targetTable['status'] ?? '').toString().toLowerCase();
          final tResId = targetTable['reservationId']?.toString();
          final isAlreadyOccupiedByThisRes = tStatus == 'occupied' &&
              targetTable['occupiedReservationId']?.toString() == reservationId;
          if (!isAlreadyOccupiedByThisRes &&
              (tStatus == 'occupied' || tStatus == 'dirty')) {
            throw StateError(tStatus == 'dirty'
                ? 'This table needs cleaning before seating this reservation.'
                : 'This table is already occupied.');
          }
          if (tStatus == 'reserved' &&
              tResId != null &&
              tResId.isNotEmpty &&
              tResId != reservationId) {
            throw StateError(
                'This table is already held for another reservation.');
          }
        }
      }

      final resUpdates = <String, dynamic>{
        'status': targetStatus.firestoreValue,
        timestampField: FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'statusChangedAt': FieldValue.serverTimestamp(),
        'statusChangedBy': actor,
        if (targetStatus == ReservationStatus.completed) 'completedBy': actor,
        if (isOverride) 'completedOverride': true,
        if (isOverride &&
            overrideReason != null &&
            overrideReason.trim().isNotEmpty)
          'completionReason': overrideReason.trim(),
        if (reservation.guestWaiting) 'guestWaiting': false,
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': isOverride
                ? 'completed_override'
                : (overrideTableId != null
                    ? 'reassigned_and_seated'
                    : targetStatus.firestoreValue),
            'by': actor,
            'at': Timestamp.fromDate(now),
            if (isOverride && overrideReason != null) 'reason': overrideReason,
            if (overrideTableId != null) 'previousTableId': tableId,
            if (overrideTableId != null) 'newTableId': effectiveTableId,
          }
        ]),
      };

      if (overrideTableId != null) {
        resUpdates['tableId'] = effectiveTableId;
        resUpdates['tableName'] = effectiveTableName;
        resUpdates['tableIds'] = [effectiveTableId];
        resUpdates['tableNames'] = [effectiveTableName];
        if (bulkOrderRef != null && bulkOrderExists) {
          txn.update(bulkOrderRef, {
            'tableId': effectiveTableId,
            'tableName': effectiveTableName,
            'tableIds': [effectiveTableId],
            'tableNames': [effectiveTableName],
            'lastUpdated': FieldValue.serverTimestamp(),
          });
        }
      }

      txn.update(resRef, resUpdates);

      final releaseLockUpdates = <DocumentReference<Map<String, dynamic>>>[];
      for (int i = 0; i < lockRefs.length; i++) {
        final lockSnap = lockSnaps[i];
        if (!lockSnap.exists) continue;
        final lockData = lockSnap.data() ?? {};
        if (lockData['reservationId']?.toString() == reservationId &&
            lockData['status']?.toString() == 'active') {
          releaseLockUpdates.add(lockRefs[i]);
        }
      }

      final updates = <String, Object?>{};
      if (targetStatus == ReservationStatus.cancelled && reservation.isSeated) {
        for (final tid in effectiveTableIds) {
          final t = _readTable(tables[tid]);
          if (t != null &&
              t['occupiedReservationId']?.toString() == reservationId &&
              _hasActiveTableBlocker(t)) {
            throw StateError(
              'Table ${t['name'] ?? tid} has active POS/QR orders. Close or void the table order before cancelling this seated reservation.',
            );
          }
        }
      }

      if (targetStatus == ReservationStatus.seated) {
        for (final tid in effectiveTableIds) {
          updates.addAll({
            '$tableRoot.$tid.status': 'occupied',
            '$tableRoot.$tid.occupiedAt': FieldValue.serverTimestamp(),
            '$tableRoot.$tid.occupiedSource': 'reservation',
            '$tableRoot.$tid.occupiedReservationId': reservationId,
            '$tableRoot.$tid.occupiedBy': actor,
            '$tableRoot.$tid.guestCount':
                tid == effectiveTableIds.first ? reservation.partySize : 0,
            '$tableRoot.$tid.reservationId': FieldValue.delete(),
            '$tableRoot.$tid.reservationCustomer': FieldValue.delete(),
            '$tableRoot.$tid.reservationTime': FieldValue.delete(),
          });
        }

        // Clean up original table holds if reassigned
        if (overrideTableId != null) {
          for (final oldId in reservationTableIds) {
            if (oldId == effectiveTableId) continue;
            final origTable = _readTable(tables[oldId]);
            if (origTable != null) {
              final origResId = origTable['reservationId']?.toString();
              final origStatus =
                  (origTable['status'] ?? '').toString().toLowerCase();
              if (origResId == reservationId) {
                updates['$tableRoot.$oldId.reservationId'] =
                    FieldValue.delete();
                updates['$tableRoot.$oldId.reservationCustomer'] =
                    FieldValue.delete();
                updates['$tableRoot.$oldId.reservationTime'] =
                    FieldValue.delete();
                if (origStatus == 'reserved') {
                  updates['$tableRoot.$oldId.status'] =
                      _statusAfterReservationRelease(origTable);
                }
              }
            }
          }
        }
      } else if (targetStatus == ReservationStatus.completed) {
        for (final tid in effectiveTableIds) {
          final t = _readTable(tables[tid]);
          if (t != null &&
              t['occupiedReservationId']?.toString() == reservationId) {
            updates['$tableRoot.$tid.occupiedReservationId'] =
                FieldValue.delete();
            if ((t['status'] ?? '').toString().toLowerCase() == 'occupied' &&
                t['occupiedSource']?.toString() == 'reservation' &&
                !_hasActiveTableBlocker(t)) {
              updates.addAll({
                '$tableRoot.$tid.status': 'dirty',
                '$tableRoot.$tid.occupiedSource': FieldValue.delete(),
                '$tableRoot.$tid.occupiedAt': FieldValue.delete(),
                '$tableRoot.$tid.occupiedBy': FieldValue.delete(),
                '$tableRoot.$tid.guestCount': FieldValue.delete(),
                '$tableRoot.$tid.dirtyAt': FieldValue.serverTimestamp(),
              });
            }
          }
          if (t != null) {
            final tResId = t['reservationId']?.toString();
            final tStatus = (t['status'] ?? '').toString().toLowerCase();
            if (tResId == reservationId ||
                (tStatus == 'reserved' &&
                    (tResId == null || tResId == reservationId))) {
              updates.addAll({
                '$tableRoot.$tid.reservationId': FieldValue.delete(),
                '$tableRoot.$tid.reservationCustomer': FieldValue.delete(),
                '$tableRoot.$tid.reservationTime': FieldValue.delete(),
              });
              if (tStatus == 'reserved') {
                updates['$tableRoot.$tid.status'] =
                    _statusAfterReservationRelease(t);
              }
            }
          }
        }
      } else if (targetStatus == ReservationStatus.cancelled &&
          reservation.isSeated) {
        for (final tid in effectiveTableIds) {
          final t = _readTable(tables[tid]);
          if (t != null &&
              t['occupiedReservationId']?.toString() == reservationId) {
            updates['$tableRoot.$tid.occupiedReservationId'] =
                FieldValue.delete();
            if ((t['status'] ?? '').toString().toLowerCase() == 'occupied' &&
                t['occupiedSource']?.toString() == 'reservation' &&
                !_hasActiveTableBlocker(t)) {
              updates.addAll({
                '$tableRoot.$tid.status': 'available',
                '$tableRoot.$tid.occupiedAt': FieldValue.delete(),
                '$tableRoot.$tid.occupiedSource': FieldValue.delete(),
                '$tableRoot.$tid.occupiedBy': FieldValue.delete(),
                '$tableRoot.$tid.guestCount': FieldValue.delete(),
              });
            }
          }
        }
      } else {
        // Cancelled (unseated) or No Show
        for (final tid in effectiveTableIds) {
          final t = _readTable(tables[tid]);
          if (t != null) {
            final tResId = t['reservationId']?.toString();
            final tStatus = (t['status'] ?? '').toString().toLowerCase();
            if (tResId == reservationId ||
                (tStatus == 'reserved' && tResId == null)) {
              updates.addAll({
                '$tableRoot.$tid.reservationId': FieldValue.delete(),
                '$tableRoot.$tid.reservationCustomer': FieldValue.delete(),
                '$tableRoot.$tid.reservationTime': FieldValue.delete(),
              });
              if (tStatus == 'reserved') {
                updates['$tableRoot.$tid.status'] =
                    _statusAfterReservationRelease(t);
              }
            }
          }
        }
      }

      for (final lockRef in releaseLockUpdates) {
        txn.set(
            lockRef,
            {
              'status': 'released',
              'releasedAt': FieldValue.serverTimestamp(),
              'releasedBy': actor,
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
      }

      if (updates.isNotEmpty) {
        txn.update(branchRef, updates);
      }
    });

    return ReservationActionResult(
      status: targetStatus,
      message: _actionSuccessMessage(targetStatus, isOverride: isOverride),
    );
  }

  void _validateReservationInput({
    required String branchId,
    required String tableId,
    required String customerName,
    required int partySize,
    required DateTime dateTime,
    required int durationMinutes,
  }) {
    if (branchId.trim().isEmpty) throw ArgumentError('Branch is required.');
    if (tableId.trim().isEmpty) throw ArgumentError('Table is required.');
    if (customerName.trim().isEmpty) {
      throw ArgumentError('Customer name is required.');
    }
    if (partySize <= 0 || partySize > 500) {
      throw ArgumentError('Party size must be between 1 and 500.');
    }
    if (durationMinutes < 15 || durationMinutes > 1440) {
      throw ArgumentError(
          'Reservation duration must be between 15 minutes and 24 hours.');
    }
    final now = TimeUtils.nowQatar();
    if (dateTime.isBefore(now.subtract(const Duration(minutes: 5)))) {
      throw ArgumentError('Reservation time cannot be in the past.');
    }
  }

  Future<List<TableReservation>> _fetchUpcomingReservationsForWindow({
    required String branchId,
    required DateTime start,
    required DateTime end,
  }) async {
    try {
      final snap = await _reservations(branchId)
          .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
          .where('dateTime', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('dateTime', isLessThan: Timestamp.fromDate(end))
          .get();
      return _fromSnapshot(snap);
    } catch (e) {
      debugPrint('ReservationService: hold query fallback: $e');
      final snap = await _reservations(branchId)
          .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
          .limit(200)
          .get();
      return _fromSnapshot(snap).where((reservation) {
        return !reservation.dateTime.isBefore(start) &&
            reservation.dateTime.isBefore(end);
      }).toList();
    }
  }

  String _tablesRootKey(Map<String, dynamic> branchData) {
    if (branchData['Tables'] is Map && (branchData['Tables'] as Map).isNotEmpty) {
      return 'Tables';
    }
    if (branchData['DineInTables'] is Map &&
        (branchData['DineInTables'] as Map).isNotEmpty) {
      return 'DineInTables';
    }
    if (branchData['tables'] is Map && (branchData['tables'] as Map).isNotEmpty) {
      return 'tables';
    }
    if (branchData['Tables'] is Map) return 'Tables';
    if (branchData['DineInTables'] is Map) return 'DineInTables';
    if (branchData['tables'] is Map) return 'tables';
    return branchData.containsKey('Tables') ? 'Tables' : 'tables';
  }

  Map<String, dynamic> _readTables(Map<String, dynamic> branchData) {
    final tables = branchData['Tables'];
    if (tables is Map && tables.isNotEmpty) {
      return tables.map((key, value) => MapEntry(key.toString(), value));
    }
    final dineIn = branchData['DineInTables'];
    if (dineIn is Map && dineIn.isNotEmpty) {
      return dineIn.map((key, value) => MapEntry(key.toString(), value));
    }
    final lower = branchData['tables'];
    if (lower is Map && lower.isNotEmpty) {
      return lower.map((key, value) => MapEntry(key.toString(), value));
    }
    final fallback = tables ?? dineIn ?? lower;
    if (fallback is Map) {
      return fallback.map((key, value) => MapEntry(key.toString(), value));
    }
    return <String, dynamic>{};
  }

  Map<String, dynamic>? _readTable(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }

  void _validateTableCanBeHeld(Map<String, dynamic> table) {
    final status = (table['status'] ?? 'available').toString().toLowerCase();
    final reservationId = table['reservationId']?.toString();
    if (status == 'occupied') {
      throw StateError('This table is occupied and cannot be reserved now.');
    }
    if (status == 'dirty') {
      throw StateError('This table needs cleaning before it can be reserved.');
    }
    if (status == 'reserved' &&
        reservationId != null &&
        reservationId.isNotEmpty) {
      throw StateError('This table is already held for another reservation.');
    }
  }

  static String _statusAfterReservationRelease(Map<String, dynamic> table) {
    final status = (table['status'] ?? 'available').toString().toLowerCase();
    if (status == 'dirty') return 'dirty';
    if (_hasActiveTableBlocker(table)) return 'occupied';
    return 'available';
  }

  static bool _hasActiveTableBlocker(Map<String, dynamic> table) {
    final currentOrderId = table['currentOrderId']?.toString().trim();
    if (currentOrderId != null && currentOrderId.isNotEmpty) return true;
    final activeOrderIds = table['activeOrderIds'];
    if (activeOrderIds is Iterable && activeOrderIds.isNotEmpty) return true;
    if (table['qrSessionActive'] == true) return true;
    final occupiedSource = table['occupiedSource']?.toString().trim();
    if (occupiedSource != null &&
        occupiedSource.isNotEmpty &&
        occupiedSource != 'reservation') {
      return true;
    }
    return false;
  }

  /// Computes branch table field updates to release reservation/seating holds
  /// owned by [reservationId], optionally skipping [keepTableIds].
  @visibleForTesting
  static Map<String, Object?> buildReleasedTableUpdates({
    required String tableRoot,
    required Map<String, dynamic> tables,
    required String reservationId,
    Set<String> keepTableIds = const {},
    bool releaseSeatedReservation = false,
    String seatedReleaseStatus = 'available',
    Object? deleteValue,
    Object? timestampValue,
  }) {
    final deleteToken = deleteValue ?? FieldValue.delete();
    final updates = <String, Object?>{};

    for (final entry in tables.entries) {
      final tId = entry.key;
      if (keepTableIds.contains(tId)) continue;
      final tData = entry.value is Map
          ? Map<String, dynamic>.from(entry.value as Map)
          : null;
      if (tData == null) continue;

      final tStatus = (tData['status'] ?? '').toString().toLowerCase();
      final holderId = tData['reservationId']?.toString();
      if (holderId == reservationId) {
        updates['$tableRoot.$tId.reservationId'] = deleteToken;
        updates['$tableRoot.$tId.reservationCustomer'] = deleteToken;
        updates['$tableRoot.$tId.reservationTime'] = deleteToken;
        if (tStatus == 'reserved') {
          updates['$tableRoot.$tId.status'] =
              _statusAfterReservationRelease(tData);
        }
      }

      if (releaseSeatedReservation &&
          tData['occupiedReservationId']?.toString() == reservationId) {
        updates['$tableRoot.$tId.occupiedReservationId'] = deleteToken;
        if (tStatus == 'occupied' &&
            tData['occupiedSource']?.toString() == 'reservation' &&
            !_hasActiveTableBlocker(tData)) {
          updates['$tableRoot.$tId.status'] = seatedReleaseStatus;
          updates['$tableRoot.$tId.occupiedSource'] = deleteToken;
          updates['$tableRoot.$tId.occupiedAt'] = deleteToken;
          updates['$tableRoot.$tId.occupiedBy'] = deleteToken;
          updates['$tableRoot.$tId.guestCount'] = deleteToken;
          if (seatedReleaseStatus == 'dirty') {
            updates['$tableRoot.$tId.dirtyAt'] =
                timestampValue ?? FieldValue.serverTimestamp();
          }
        }
      }
    }

    return updates;
  }

  String _actionSuccessMessage(ReservationStatus status, {bool isOverride = false}) {
    if (isOverride) {
      return 'Reservation marked as completed (guest dined and departed).';
    }
    switch (status) {
      case ReservationStatus.seated:
        return 'Reservation seated. Table is ready for ordering.';
      case ReservationStatus.completed:
        return 'Reservation completed. Table has been cleared.';
      case ReservationStatus.cancelled:
        return 'Reservation cancelled. The slot is available again.';
      case ReservationStatus.noShow:
        return 'Reservation marked as No Show. The slot is available again.';
      case ReservationStatus.upcoming:
        return 'Reservation updated.';
    }
  }

  String? _cleanOptional(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  List<String> _normalizeIds(Iterable<dynamic> ids) {
    return ids
        .map((id) => id?.toString().trim() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }

  List<DocumentReference<Map<String, dynamic>>> _reservationLockRefsForTables({
    required String branchId,
    required List<String> tableIds,
    required DateTime dateTime,
    required int durationMinutes,
  }) {
    final refs = <DocumentReference<Map<String, dynamic>>>[];
    final slots = _reservationSlotStarts(dateTime, durationMinutes);
    for (final tid in tableIds) {
      final cleanTid = tid.trim();
      if (cleanTid.isEmpty) continue;
      for (final slotStart in slots) {
        refs.add(_reservationLocks(branchId).doc(
          _reservationLockId(tableId: cleanTid, slotStart: slotStart),
        ));
      }
    }
    return refs;
  }

  List<DateTime> _reservationSlotStarts(
      DateTime dateTime, int durationMinutes) {
    final normalizedDuration =
        durationMinutes.clamp(15, maxDurationMinutes).toInt();
    final start = TimeUtils.restaurantDateTime(
      dateTime.year,
      dateTime.month,
      dateTime.day,
      dateTime.hour,
      (dateTime.minute ~/ lockSlotMinutes) * lockSlotMinutes,
    );
    final end = dateTime.add(Duration(minutes: normalizedDuration));
    final slots = <DateTime>[];
    var cursor = start;
    while (cursor.isBefore(end)) {
      slots.add(cursor);
      cursor = cursor.add(const Duration(minutes: lockSlotMinutes));
    }
    return slots;
  }

  /// Extracts the decoded table ID from a reservation lock document ID.
  @visibleForTesting
  static String extractLockTableId(String lockId) {
    final idx = lockId.lastIndexOf('_');
    final raw = idx > 0 ? lockId.substring(0, idx) : lockId;
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }

  String _reservationLockId({
    required String tableId,
    required DateTime slotStart,
  }) {
    final encodedTable = Uri.encodeComponent(tableId.trim());
    return '${encodedTable}_${slotStart.millisecondsSinceEpoch}';
  }

  void _assertReservationLocksAvailable(
    Iterable<DocumentSnapshot<Map<String, dynamic>>> lockSnaps, {
    required String requestingReservationId,
  }) {
    for (final snap in lockSnaps) {
      if (!snap.exists) continue;
      final data = snap.data() ?? {};
      final status = data['status']?.toString();
      final reservationId = data['reservationId']?.toString();
      if (status == 'active' &&
          reservationId != null &&
          reservationId.isNotEmpty &&
          reservationId != requestingReservationId) {
        final holder = data['customerName']?.toString().trim();
        final startMs = (data['startAtMs'] as num?)?.toInt();
        final endMs = (data['endAtMs'] as num?)?.toInt();
        String windowNote = '';
        if (startMs != null && endMs != null && endMs > startMs) {
          final startDt = TimeUtils.getRestaurantTime(
            DateTime.fromMillisecondsSinceEpoch(startMs),
          );
          final endDt = TimeUtils.getRestaurantTime(
            DateTime.fromMillisecondsSinceEpoch(endMs),
          );
          windowNote =
              ' (${ReservationTimeSlots.formatSlot(startDt)} – ${ReservationTimeSlots.formatSlot(endDt)})';
        }
        final holderNote =
            (holder != null && holder.isNotEmpty) ? ' by $holder' : '';
        throw StateError(
          'This table already has an active reservation$holderNote$windowNote.',
        );
      }
    }
  }

  Future<void> syncBulkOrderReservation({
    required String branchId,
    required String bulkOrderId,
    String? eventName,
    required String? tableId,
    required String? tableName,
    List<String> tableIds = const [],
    List<String> tableNames = const [],
    required String customerName,
    required String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    required BulkOrderStatus bulkOrderStatus,
    required String createdBy,
    int setupBufferMinutes = 0,
    int eventDurationMinutes = 180,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanBulkOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanBulkOrderId.isEmpty) return;
    if (cleanBranchId.length > 120 || cleanBulkOrderId.length > 200) {
      throw ArgumentError('Branch or booking ID exceeds the supported limit.');
    }

    final effectiveTableIds = (tableIds.isNotEmpty
            ? tableIds
            : (tableId != null && tableId.trim().isNotEmpty
                ? [tableId.trim()]
                : <String>[]))
        .where((id) => id.trim().isNotEmpty)
        .map((id) => id.trim())
        .toSet()
        .toList();

    final effectiveTableNames = (tableNames.isNotEmpty
            ? tableNames
            : (tableName != null && tableName.trim().isNotEmpty
                ? [tableName.trim()]
                : <String>[]))
        .where((name) => name.trim().isNotEmpty)
        .map((name) => name.trim())
        .toList();

    final primaryTableId =
        effectiveTableIds.isNotEmpty ? effectiveTableIds.first : '';
    final primaryTableName = effectiveTableNames.isNotEmpty
        ? effectiveTableNames.first
        : (tableName?.trim() ?? '');
    final resolvedPrimaryTableName = primaryTableName.isEmpty
        ? (primaryTableId.isEmpty ? 'Table' : 'Table $primaryTableId')
        : primaryTableName;

    if (effectiveTableIds.length > 25 ||
        effectiveTableIds.any((id) => id.length > 120) ||
        effectiveTableNames.any((name) => name.length > 120) ||
        resolvedPrimaryTableName.length > 120) {
      throw ArgumentError('One of the selected tables exceeds the supported limit.');
    }

    // 1. Query existing active reservation locks for this bulkOrderId
    final locksQuery = await _reservationLocks(cleanBranchId)
        .where('reservationId', isEqualTo: cleanBulkOrderId)
        .where('status', isEqualTo: 'active')
        .get();

    final oldLockRefs = locksQuery.docs.map((doc) => doc.reference).toList();

    // Determine the reservation status
    ReservationStatus resStatus = ReservationStatus.upcoming;
    if (bulkOrderStatus == BulkOrderStatus.cancelled) {
      resStatus = ReservationStatus.cancelled;
    } else if (bulkOrderStatus == BulkOrderStatus.fulfilled) {
      resStatus = ReservationStatus.completed;
    }

    final hasTable = effectiveTableIds.isNotEmpty &&
        bulkOrderStatus != BulkOrderStatus.cancelled;

    final resRef = _reservations(cleanBranchId).doc(cleanBulkOrderId);
    final branchRef = _db.collection(_branchCollection).doc(cleanBranchId);
    final now = TimeUtils.nowQatar();

    if (eventName != null && eventName.trim().length > 200) {
      throw ArgumentError('Event name cannot exceed 200 characters.');
    }
    if (customerName.length > 120 ||
        (customerPhone?.length ?? 0) > 30 ||
        partySize < 1 ||
        partySize > 500) {
      throw ArgumentError('Reservation details exceed the supported limits.');
    }
    final normalizedBuffer = setupBufferMinutes.clamp(0, 360);
    final normalizedEventDuration = eventDurationMinutes.clamp(15, 720);
    if (setupBufferMinutes < 0 ||
        eventDurationMinutes < 15 ||
        normalizedBuffer + normalizedEventDuration > maxDurationMinutes) {
      throw ArgumentError('Reservation duration is outside the supported range.');
    }

    final normalizedEventDate = TimeUtils.getRestaurantTime(eventDate);
    final lockStartDate =
        normalizedEventDate.subtract(Duration(minutes: normalizedBuffer));
    final totalDurationMinutes = normalizedBuffer + normalizedEventDuration;
    final startAtMs = lockStartDate.millisecondsSinceEpoch;
    final endAtMs =
        lockStartDate.add(Duration(minutes: totalDurationMinutes)).millisecondsSinceEpoch;

    final List<DocumentReference<Map<String, dynamic>>> newLockRefs;
    if (hasTable && resStatus == ReservationStatus.upcoming) {
      newLockRefs = _reservationLockRefsForTables(
        branchId: cleanBranchId,
        tableIds: effectiveTableIds,
        dateTime: lockStartDate,
        durationMinutes: totalDurationMinutes,
      );
    } else {
      newLockRefs = const [];
    }
    if (newLockRefs.length > 200 ||
        oldLockRefs.length + newLockRefs.length > 400) {
      throw ArgumentError(
        'This booking includes too many tables or time slots. Reduce the table count or event duration and try again.',
      );
    }

    await _db.runTransaction((txn) async {
      // If we don't have a table or the bulk order is cancelled, we cancel or delete the reservation.
      // Firestore transactions require all reads before any writes.
      if (!hasTable) {
        final resSnap = await txn.get(resRef);
        final branchSnap = await txn.get(branchRef);

        if (resSnap.exists) {
          if (bulkOrderStatus == BulkOrderStatus.cancelled) {
            txn.update(resRef, {
              'status': ReservationStatus.cancelled.firestoreValue,
              'updatedAt': FieldValue.serverTimestamp(),
              'statusChangedAt': FieldValue.serverTimestamp(),
              'statusChangedBy': createdBy,
            });
          } else {
            txn.delete(resRef);
          }
        }

        // Release old locks
        for (final lockRef in oldLockRefs) {
          txn.set(
              lockRef,
              {
                'status': 'released',
                'releasedAt': FieldValue.serverTimestamp(),
                'releasedBy': createdBy,
                'updatedAt': FieldValue.serverTimestamp(),
              },
              SetOptions(merge: true));
        }

        // Release reserved/seated holds from Branch doc for all tables holding this order
        if (branchSnap.exists) {
          final branchData = branchSnap.data() ?? {};
          final tableRoot = _tablesRootKey(branchData);
          final tables = _readTables(branchData);
          final releaseUpdates = buildReleasedTableUpdates(
            tableRoot: tableRoot,
            tables: tables,
            reservationId: cleanBulkOrderId,
            releaseSeatedReservation: true,
            seatedReleaseStatus: bulkOrderStatus == BulkOrderStatus.fulfilled
                ? 'dirty'
                : 'available',
          );
          if (releaseUpdates.isNotEmpty) {
            txn.update(branchRef, releaseUpdates);
          }
        }
        return;
      }

      // If we have tables:
      final resSnap = await txn.get(resRef);
      final existingReservation =
          resSnap.exists ? TableReservation.fromFirestore(resSnap) : null;
      final effectiveResStatus = (resStatus == ReservationStatus.upcoming &&
              existingReservation?.status == ReservationStatus.seated)
          ? ReservationStatus.seated
          : resStatus;

      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) {
        throw StateError('Selected branch no longer exists.');
      }
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);
      final tables = _readTables(branchData);

      for (final tid in effectiveTableIds) {
        final t = _readTable(tables[tid]);
        if (t == null) {
          throw StateError('Selected table $tid no longer exists.');
        }
      }

      // Check if new locks are available (only if status is upcoming, not seated)
      if (effectiveResStatus == ReservationStatus.upcoming) {
        final lockSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
        for (final lockRef in newLockRefs) {
          lockSnaps.add(await txn.get(lockRef));
        }
        _assertReservationLocksAvailable(
          lockSnaps,
          requestingReservationId: cleanBulkOrderId,
        );
      }

      // Prepare TableReservation object preserving seated/audit/createdAt state
      final eventEndDate =
          normalizedEventDate.add(Duration(minutes: normalizedEventDuration));
      final reservation = TableReservation(
        id: cleanBulkOrderId,
        branchIds: [cleanBranchId],
        bookingId: cleanBulkOrderId,
        bookingType: 'bulk_order',
        eventName: eventName?.trim().isEmpty == true ? null : eventName?.trim(),
        tableId: primaryTableId,
        tableName: resolvedPrimaryTableName,
        tableIds: effectiveTableIds,
        tableNames: effectiveTableNames,
        customerName: customerName,
        customerPhone: customerPhone,
        partySize: partySize,
        dateTime: lockStartDate,
        durationMinutes: totalDurationMinutes,
        eventStartTime: normalizedEventDate,
        setupBufferMinutes: normalizedBuffer,
        notes:
            'Bulk order${eventName?.trim().isNotEmpty == true ? ' · ${eventName!.trim()}' : ''} · Event ${ReservationTimeSlots.formatSlot(normalizedEventDate)} – ${ReservationTimeSlots.formatSlot(eventEndDate)}',
        status: effectiveResStatus,
        guestWaiting: existingReservation?.guestWaiting ?? false,
        seatedAt: existingReservation?.seatedAt,
        createdBy: existingReservation?.createdBy ?? createdBy,
        createdAt: existingReservation?.createdAt ?? now,
      );

      // Write reservation document preserving existing auditTrail
      final resPayload = reservation.toMap(branchId: cleanBranchId);
      if (resSnap.exists) {
        resPayload.remove('createdAt');
      }
      txn.set(resRef, resPayload, SetOptions(merge: true));

      // Release old locks
      for (final lockRef in oldLockRefs) {
        txn.set(
            lockRef,
            {
              'status': 'released',
              'releasedAt': FieldValue.serverTimestamp(),
              'releasedBy': createdBy,
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
      }

      // Write new locks across all effective tables when upcoming
      if (effectiveResStatus == ReservationStatus.upcoming) {
        for (final lockRef in newLockRefs) {
          txn.set(
              lockRef,
              {
                'branchIds': [cleanBranchId],
                'tableId': extractLockTableId(lockRef.id),
                'tableIds': effectiveTableIds,
                'reservationId': cleanBulkOrderId,
                'customerName': customerName,
                'startAtMs': startAtMs,
                'endAtMs': endAtMs,
                'status': 'active',
                'createdBy': createdBy,
                'createdAt': FieldValue.serverTimestamp(),
                'updatedAt': FieldValue.serverTimestamp(),
              },
              SetOptions(merge: true));
        }
      }

      // Update table statuses in Branch doc
      final shouldHold = shouldHoldTable(lockStartDate,
          now: now, durationMinutes: totalDurationMinutes);
      if (shouldHold && resStatus == ReservationStatus.upcoming) {
        for (final tid in effectiveTableIds) {
          final table = _readTable(tables[tid])!;
          final tStatus = (table['status'] ?? 'available').toString().toLowerCase();
          final holderId = table['reservationId']?.toString();
          final occupiedResId = table['occupiedReservationId']?.toString();
          if (tStatus == 'occupied' && occupiedResId != cleanBulkOrderId) {
            final tName = table['name']?.toString() ?? 'Table $tid';
            throw StateError('$tName is currently occupied and cannot be held now.');
          }
          if (tStatus == 'dirty') {
            final tName = table['name']?.toString() ?? 'Table $tid';
            throw StateError('$tName needs cleaning before it can be reserved now.');
          }
          if (tStatus == 'reserved' &&
              holderId != null &&
              holderId.isNotEmpty &&
              holderId != cleanBulkOrderId) {
            final tName = table['name']?.toString() ?? 'Table $tid';
            final holderName = table['reservationCustomer']?.toString().trim();
            throw StateError(
              '$tName is currently held${holderName != null && holderName.isNotEmpty ? ' for $holderName' : ' for another reservation'}.',
            );
          }
        }
      }
      final branchUpdates = <String, Object?>{};
      final shouldReleaseAllForCompletion =
          resStatus == ReservationStatus.completed;
      final shouldReleaseAllForCancellation =
          resStatus == ReservationStatus.cancelled;
      if (shouldReleaseAllForCompletion || shouldReleaseAllForCancellation) {
        branchUpdates.addAll(
          buildReleasedTableUpdates(
            tableRoot: tableRoot,
            tables: tables,
            reservationId: cleanBulkOrderId,
            releaseSeatedReservation: true,
            seatedReleaseStatus:
                shouldReleaseAllForCompletion ? 'dirty' : 'available',
          ),
        );
      } else {
        // Release any previously attached tables that were removed during an edit
        branchUpdates.addAll(
          buildReleasedTableUpdates(
            tableRoot: tableRoot,
            tables: tables,
            reservationId: cleanBulkOrderId,
            keepTableIds: effectiveTableIds.toSet(),
          ),
        );
        for (final tid in effectiveTableIds) {
          final table = _readTable(tables[tid]) ?? {};
          if (shouldHold) {
            if (resStatus == ReservationStatus.upcoming) {
              branchUpdates.addAll({
                '$tableRoot.$tid.status': 'reserved',
                '$tableRoot.$tid.reservationId': cleanBulkOrderId,
                '$tableRoot.$tid.reservationCustomer': customerName,
                '$tableRoot.$tid.reservationTime':
                    Timestamp.fromDate(normalizedEventDate),
              });
            } else if (resStatus == ReservationStatus.seated) {
              branchUpdates.addAll({
                '$tableRoot.$tid.status': 'occupied',
                '$tableRoot.$tid.occupiedAt': FieldValue.serverTimestamp(),
                '$tableRoot.$tid.occupiedSource': 'reservation',
                '$tableRoot.$tid.occupiedReservationId': cleanBulkOrderId,
                '$tableRoot.$tid.occupiedBy': createdBy,
                '$tableRoot.$tid.guestCount': partySize,
                '$tableRoot.$tid.reservationId': FieldValue.delete(),
                '$tableRoot.$tid.reservationCustomer': FieldValue.delete(),
                '$tableRoot.$tid.reservationTime': FieldValue.delete(),
              });
            }
          } else {
            final tableStatus =
                (table['status'] ?? '').toString().toLowerCase();
            if (tableStatus == 'reserved' &&
                table['reservationId']?.toString() == cleanBulkOrderId) {
              branchUpdates.addAll({
                '$tableRoot.$tid.status': _statusAfterReservationRelease(table),
                '$tableRoot.$tid.reservationId': FieldValue.delete(),
                '$tableRoot.$tid.reservationCustomer': FieldValue.delete(),
                '$tableRoot.$tid.reservationTime': FieldValue.delete(),
              });
            }
          }
        }
      }
      if (branchUpdates.isNotEmpty) {
        txn.update(branchRef, branchUpdates);
      }
    });
  }

  // ─── IMPENDING RESERVATIONS & COLLISION GUARDS ─────────────────────────────

  /// Checks if a table has an upcoming reservation within [buffer] (default 90 mins).
  Future<TableReservation?> checkImpendingReservationForTable({
    required String branchId,
    required String tableId,
    Duration buffer = const Duration(minutes: 90),
    DateTime? now,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanTableId = tableId.trim();
    if (cleanBranchId.isEmpty || cleanTableId.isEmpty) return null;
    final current = now ?? TimeUtils.nowQatar();
    final windowEnd = current.add(buffer);
    try {
      final upcoming = await _fetchUpcomingReservationsForWindow(
        branchId: cleanBranchId,
        start: current,
        end: windowEnd,
      );
      for (final res in upcoming) {
        if (res.tableIds.contains(cleanTableId) ||
            res.tableId == cleanTableId) {
          return res;
        }
      }
      return null;
    } catch (e) {
      debugPrint('ReservationService: checkImpendingReservation error: $e');
      return null;
    }
  }

  // ─── KITCHEN COVER PACING ──────────────────────────────────────────────────

  static const int defaultMaxCoversPerSlot = 16;

  /// Validates whether kitchen capacity for [slot] allows [partySize] covers.
  Future<KitchenCoverPacingStatus> checkKitchenCoverPacing({
    required String branchId,
    required DateTime slot,
    required int partySize,
    int? customMaxCovers,
  }) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      return KitchenCoverPacingStatus(
        slot: slot,
        bookedCovers: 0,
        maxCoversAllowed: defaultMaxCoversPerSlot,
        isThrottled: false,
        remainingCapacity: defaultMaxCoversPerSlot,
        message: 'Normal pacing',
      );
    }

    int maxAllowed = customMaxCovers ?? defaultMaxCoversPerSlot;
    try {
      final branchSnap =
          await _db.collection(_branchCollection).doc(cleanBranchId).get();
      if (branchSnap.exists) {
        final data = branchSnap.data() ?? {};
        final configuredMax =
            (data['maxReservationCoversPerSlot'] as num?)?.toInt();
        if (configuredMax != null && configuredMax > 0) {
          maxAllowed = configuredMax;
        }
      }
    } catch (_) {}

    final slotStart = slot.subtract(const Duration(minutes: 7, seconds: 30));
    final slotEnd = slot.add(const Duration(minutes: 7, seconds: 30));

    final upcoming = await _fetchUpcomingReservationsForWindow(
      branchId: cleanBranchId,
      start: slotStart,
      end: slotEnd,
    );

    int totalBooked = 0;
    for (final res in upcoming) {
      totalBooked += res.partySize;
    }

    final projectedTotal = totalBooked + partySize;
    final remaining = max(0, maxAllowed - totalBooked);
    final throttled = projectedTotal > maxAllowed;

    return KitchenCoverPacingStatus(
      slot: slot,
      bookedCovers: totalBooked,
      maxCoversAllowed: maxAllowed,
      isThrottled: throttled,
      remainingCapacity: remaining,
      message: throttled
          ? 'Kitchen slot over capacity: $totalBooked covers already booked (max $maxAllowed per slot).'
          : 'Kitchen pacing normal ($totalBooked/$maxAllowed booked).',
    );
  }

  // ─── CAMPER & OVERSTAY TURN RISK ASSESSMENT ────────────────────────────────

  /// Real-time turn progress and overstay risk analysis for a specific table.
  Future<TableTurnRiskAssessment> checkTableTurnRisk({
    required String branchId,
    required String tableId,
    DateTime? now,
    int standardTurnMinutes = defaultDurationMinutes,
  }) async {
    final cleanBranch = branchId.trim();
    final cleanTable = tableId.trim();
    final currentTime = now ?? TimeUtils.nowQatar();

    try {
      final branchSnap =
          await _db.collection(_branchCollection).doc(cleanBranch).get();
      if (!branchSnap.exists) {
        return TableTurnRiskAssessment(
          tableId: cleanTable,
          tableName: 'Table $cleanTable',
          level: TableTurnRiskLevel.safe,
          minutesOccupied: 0,
          standardTurnMinutes: standardTurnMinutes,
          message: 'Branch not found',
        );
      }
      final tables = _readTables(branchSnap.data() ?? {});
      final table = _readTable(tables[cleanTable]);
      if (table == null) {
        return TableTurnRiskAssessment(
          tableId: cleanTable,
          tableName: 'Table $cleanTable',
          level: TableTurnRiskLevel.safe,
          minutesOccupied: 0,
          standardTurnMinutes: standardTurnMinutes,
          message: 'Table not found',
        );
      }

      final tableName = table['name']?.toString() ?? 'Table $cleanTable';
      final status = (table['status'] ?? 'available').toString().toLowerCase();

      final upcomingOnTable = await checkImpendingReservationForTable(
        branchId: cleanBranch,
        tableId: cleanTable,
        buffer: const Duration(minutes: 90),
        now: currentTime,
      );

      int? minutesUntilNext;
      if (upcomingOnTable != null) {
        minutesUntilNext = max(
            0, upcomingOnTable.dateTime.difference(currentTime).inMinutes);
      }

      if (status != 'occupied') {
        return TableTurnRiskAssessment(
          tableId: cleanTable,
          tableName: tableName,
          level: TableTurnRiskLevel.safe,
          minutesOccupied: 0,
          standardTurnMinutes: standardTurnMinutes,
          minutesUntilNextReservation: minutesUntilNext,
          upcomingReservation: upcomingOnTable,
          message: upcomingOnTable != null
              ? 'Available. Next reservation in $minutesUntilNext min.'
              : 'Available.',
        );
      }

      final occupiedAtRaw = table['occupiedAt'] ?? table['seatingHoldAt'];
      DateTime occupiedAt = currentTime;
      if (occupiedAtRaw is Timestamp) {
        occupiedAt = occupiedAtRaw.toDate();
      } else if (occupiedAtRaw is DateTime) {
        occupiedAt = occupiedAtRaw;
      }

      final minutesOccupied =
          max(0, currentTime.difference(occupiedAt).inMinutes);

      if (minutesOccupied > (standardTurnMinutes + 20)) {
        return TableTurnRiskAssessment(
          tableId: cleanTable,
          tableName: tableName,
          level: TableTurnRiskLevel.criticalOverstay,
          minutesOccupied: minutesOccupied,
          standardTurnMinutes: standardTurnMinutes,
          minutesUntilNextReservation: minutesUntilNext,
          upcomingReservation: upcomingOnTable,
          message:
              'Critical overstay: seated for $minutesOccupied min (exceeds $standardTurnMinutes min target).',
        );
      }

      if (upcomingOnTable != null &&
          minutesUntilNext != null &&
          minutesUntilNext <= 30) {
        return TableTurnRiskAssessment(
          tableId: cleanTable,
          tableName: tableName,
          level: TableTurnRiskLevel.warning,
          minutesOccupied: minutesOccupied,
          standardTurnMinutes: standardTurnMinutes,
          minutesUntilNextReservation: minutesUntilNext,
          upcomingReservation: upcomingOnTable,
          message:
              'At-risk turn: Table occupied for $minutesOccupied min with reservation in $minutesUntilNext min.',
        );
      }

      if (minutesOccupied >= standardTurnMinutes) {
        return TableTurnRiskAssessment(
          tableId: cleanTable,
          tableName: tableName,
          level: TableTurnRiskLevel.warning,
          minutesOccupied: minutesOccupied,
          standardTurnMinutes: standardTurnMinutes,
          minutesUntilNextReservation: minutesUntilNext,
          upcomingReservation: upcomingOnTable,
          message:
              'Turn window reached ($minutesOccupied min). Check if guests are ready for bill.',
        );
      }

      return TableTurnRiskAssessment(
        tableId: cleanTable,
        tableName: tableName,
        level: TableTurnRiskLevel.safe,
        minutesOccupied: minutesOccupied,
        standardTurnMinutes: standardTurnMinutes,
        minutesUntilNextReservation: minutesUntilNext,
        upcomingReservation: upcomingOnTable,
        message: 'On pace ($minutesOccupied/$standardTurnMinutes min).',
      );
    } catch (e) {
      debugPrint('ReservationService: checkTableTurnRisk error: $e');
      return TableTurnRiskAssessment(
        tableId: cleanTable,
        tableName: 'Table $cleanTable',
        level: TableTurnRiskLevel.safe,
        minutesOccupied: 0,
        standardTurnMinutes: standardTurnMinutes,
        message: 'Assessment unavailable',
      );
    }
  }

  /// Assess turn risks for all tables across the branch.
  Future<Map<String, TableTurnRiskAssessment>> assessAllTablesTurnRisk({
    required String branchId,
    DateTime? now,
  }) async {
    final cleanBranch = branchId.trim();
    if (cleanBranch.isEmpty) return const {};
    try {
      final branchSnap =
          await _db.collection(_branchCollection).doc(cleanBranch).get();
      if (!branchSnap.exists) return const {};
      final tables = _readTables(branchSnap.data() ?? {});
      final results = <String, TableTurnRiskAssessment>{};
      for (final tableId in tables.keys) {
        results[tableId] = await checkTableTurnRisk(
          branchId: cleanBranch,
          tableId: tableId,
          now: now,
        );
      }
      return results;
    } catch (e) {
      debugPrint('ReservationService: assessAllTablesTurnRisk error: $e');
      return const {};
    }
  }

  // ─── CRM CUSTOMER RESERVATION ANALYTICS ────────────────────────────────────

  /// Historical no-show and dining frequency analytics for a customer's phone number.
  Future<CustomerReservationProfile> getCustomerReservationProfile({
    required String branchId,
    required String phone,
  }) async {
    final cleanBranch = branchId.trim();
    final cleanPhone = phone.replaceAll(RegExp(r'[^0-9+]'), '').trim();
    if (cleanPhone.isEmpty || cleanBranch.isEmpty) {
      return CustomerReservationProfile.empty(phone);
    }

    try {
      final query = await _reservations(cleanBranch)
          .where('customerPhone', isEqualTo: cleanPhone)
          .limit(50)
          .get();

      if (query.docs.isEmpty) {
        return CustomerReservationProfile.empty(cleanPhone);
      }

      int completed = 0;
      int noShow = 0;
      int cancelled = 0;
      DateTime? latestDate;

      for (final doc in query.docs) {
        final res = TableReservation.fromFirestore(doc);
        if (latestDate == null || res.dateTime.isAfter(latestDate)) {
          latestDate = res.dateTime;
        }
        switch (res.status) {
          case ReservationStatus.completed:
            completed++;
            break;
          case ReservationStatus.noShow:
            noShow++;
            break;
          case ReservationStatus.cancelled:
            cancelled++;
            break;
          default:
            break;
        }
      }

      final total = query.docs.length;
      final finishedCount = completed + noShow + cancelled;
      final double noShowRate =
          finishedCount > 0 ? (noShow / finishedCount) : 0.0;
      final bool isVip = completed >= 3 && noShowRate < 0.15;
      final bool isHighRisk = finishedCount >= 2 && noShowRate >= 0.33;

      return CustomerReservationProfile(
        phone: cleanPhone,
        totalBookings: total,
        completedCount: completed,
        noShowCount: noShow,
        cancelledCount: cancelled,
        lastBookingDate: latestDate,
        noShowRate: noShowRate,
        isVip: isVip,
        isHighRiskNoShow: isHighRisk,
      );
    } catch (e) {
      debugPrint('ReservationService: getCustomerReservationProfile error: $e');
      return CustomerReservationProfile.empty(cleanPhone);
    }
  }

  // ─── TABLE EVACUATION / OUT-OF-ORDER REASSIGNMENT ──────────────────────────

  /// Emergency bulk reassignment for a damaged or out-of-order table.
  Future<TableEvacuationPlan> evacuateTableReservations({
    required String branchId,
    required String defectiveTableId,
    required String reason,
    required String handledBy,
  }) async {
    final cleanBranch = branchId.trim();
    final cleanDefectiveId = defectiveTableId.trim();
    final now = TimeUtils.nowQatar();
    final endOfDay = TimeUtils.endOfRestaurantDay(now);

    final branchSnap =
        await _db.collection(_branchCollection).doc(cleanBranch).get();
    final branchData = branchSnap.data() ?? {};
    final tables = _readTables(branchData);
    final defectiveTable = _readTable(tables[cleanDefectiveId]);
    final sourceName =
        defectiveTable?['name']?.toString() ?? 'Table $cleanDefectiveId';

    final upcoming = await _fetchUpcomingReservationsForWindow(
      branchId: cleanBranch,
      start: now.subtract(const Duration(minutes: 15)),
      end: endOfDay,
    );

    final targetReservations = upcoming
        .where((r) =>
            r.tableIds.contains(cleanDefectiveId) ||
            r.tableId == cleanDefectiveId)
        .toList();

    final reassignments = <TableReservationReassignment>[];
    final unresolvable = <TableReservation>[];

    final candidateTables = tables.entries
        .where((e) => e.key != cleanDefectiveId)
        .map((e) => MapEntry(e.key, _readTable(e.value)))
        .where((e) => e.value != null)
        .toList();

    for (final res in targetReservations) {
      String? bestCandidateId;
      String? bestCandidateName;

      for (final entry in candidateTables) {
        final candId = entry.key;
        final candTable = entry.value!;
        final seats = TableDataUtils.parseSeats(
              candTable['seats'] ??
                  candTable['capacity'] ??
                  candTable['seatCount'],
            ) ??
            0;
        if (seats > 0 && res.partySize > seats) continue;

        final conflict = firstConflictForWindow(
          reservations: upcoming.where((r) => r.id != res.id),
          tableId: candId,
          dateTime: res.dateTime,
          durationMinutes: res.durationMinutes,
        );

        if (conflict == null) {
          bestCandidateId = candId;
          bestCandidateName =
              candTable['name']?.toString() ?? 'Table $candId';
          break;
        }
      }

      if (bestCandidateId != null) {
        try {
          await _reassignReservationTable(
            branchId: cleanBranch,
            reservation: res,
            newTableId: bestCandidateId,
            newTableName: bestCandidateName!,
            actor: handledBy,
            reason: 'Table evacuation ($sourceName): $reason',
          );
          reassignments.add(TableReservationReassignment(
            reservation: res,
            suggestedTableId: bestCandidateId,
            suggestedTableName: bestCandidateName,
            isSuccess: true,
          ));
        } catch (e) {
          unresolvable.add(res);
          reassignments.add(TableReservationReassignment(
            reservation: res,
            suggestedTableId: bestCandidateId,
            suggestedTableName: bestCandidateName!,
            isSuccess: false,
            error: e.toString(),
          ));
        }
      } else {
        unresolvable.add(res);
      }
    }

    return TableEvacuationPlan(
      sourceTableId: cleanDefectiveId,
      sourceTableName: sourceName,
      reassignments: reassignments,
      unresolvableReservations: unresolvable,
      summary:
          'Evacuated ${reassignments.where((r) => r.isSuccess).length}/${targetReservations.length} reservations.',
    );
  }

  Future<void> _reassignReservationTable({
    required String branchId,
    required TableReservation reservation,
    required String newTableId,
    required String newTableName,
    required String actor,
    String? reason,
  }) async {
    final resRef = _reservations(branchId).doc(reservation.id);
    final branchRef = _db.collection(_branchCollection).doc(branchId);
    final now = TimeUtils.nowQatar();

    final oldLockRefs = _reservationLockRefsForTables(
      branchId: branchId,
      tableIds: reservation.tableIds.isNotEmpty
          ? reservation.tableIds
          : [reservation.tableId],
      dateTime: reservation.dateTime,
      durationMinutes: reservation.durationMinutes,
    );

    final newLockRefs = _reservationLockRefsForTables(
      branchId: branchId,
      tableIds: [newTableId],
      dateTime: reservation.dateTime,
      durationMinutes: reservation.durationMinutes,
    );

    await _db.runTransaction((txn) async {
      final resSnap = await txn.get(resRef);
      if (!resSnap.exists) throw StateError('Reservation not found.');
      final currentRes = TableReservation.fromFirestore(resSnap);
      if (currentRes.isTerminal) {
        throw StateError('Cannot reassign completed/cancelled reservation.');
      }

      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) throw StateError('Branch not found.');
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);
      final tables = _readTables(branchData);

      final newTable = _readTable(tables[newTableId]);
      if (newTable == null) throw StateError('New table does not exist.');

      final newLockSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in newLockRefs) {
        newLockSnaps.add(await txn.get(ref));
      }
      _assertReservationLocksAvailable(
        newLockSnaps,
        requestingReservationId: reservation.id,
      );

      for (final oldRef in oldLockRefs) {
        txn.set(
            oldRef,
            {
              'status': 'released',
              'releasedAt': FieldValue.serverTimestamp(),
              'releasedBy': actor,
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
      }

      for (final newRef in newLockRefs) {
        txn.set(
            newRef,
            {
              'branchIds': [branchId],
              'tableId': newTableId,
              'reservationId': reservation.id,
              'customerName': reservation.customerName,
              'startAtMs': reservation.startAtMs,
              'endAtMs': reservation.endAtMs,
              'status': 'active',
              'createdBy': actor,
              'createdAt': FieldValue.serverTimestamp(),
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
      }

      txn.update(resRef, {
        'tableId': newTableId,
        'tableName': newTableName,
        'tableIds': [newTableId],
        'tableNames': [newTableName],
        'updatedAt': FieldValue.serverTimestamp(),
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': 'evacuation_reassigned',
            'fromTableId': reservation.tableId,
            'toTableId': newTableId,
            'by': actor,
            'at': Timestamp.fromDate(now),
            if (reason != null) 'reason': reason,
          }
        ]),
      });

      final shouldHold = shouldHoldTable(
        reservation.dateTime,
        now: now,
        durationMinutes: reservation.durationMinutes,
      );

      final updates = <String, Object?>{};
      for (final oldId in (reservation.tableIds.isNotEmpty
          ? reservation.tableIds
          : [reservation.tableId])) {
        final oldT = _readTable(tables[oldId]);
        if (oldT != null &&
            oldT['reservationId']?.toString() == reservation.id) {
          updates['$tableRoot.$oldId.reservationId'] = FieldValue.delete();
          updates['$tableRoot.$oldId.reservationCustomer'] =
              FieldValue.delete();
          updates['$tableRoot.$oldId.reservationTime'] = FieldValue.delete();
          if ((oldT['status'] ?? '').toString().toLowerCase() == 'reserved') {
            updates['$tableRoot.$oldId.status'] =
                _statusAfterReservationRelease(oldT);
          }
        }
      }

      if (shouldHold) {
        updates['$tableRoot.$newTableId.status'] = 'reserved';
        updates['$tableRoot.$newTableId.reservationId'] = reservation.id;
        updates['$tableRoot.$newTableId.reservationCustomer'] =
            reservation.customerName;
        updates['$tableRoot.$newTableId.reservationTime'] =
            Timestamp.fromDate(reservation.dateTime);
      }

      if (updates.isNotEmpty) {
        txn.update(branchRef, updates);
      }
    });
  }

  // ─── MID-MEAL SEATED TABLE RELOCATION ─────────────────────────────────────

  /// Moves a currently seated reservation to a new table with conflict guards.
  Future<ReservationActionResult> relocateSeatedReservation({
    required String branchId,
    required String reservationId,
    required String fromTableId,
    required String toTableId,
    required String handledBy,
    String? reason,
  }) async {
    final cleanBranch = branchId.trim();
    final cleanFrom = fromTableId.trim();
    final cleanTo = toTableId.trim();
    if (cleanFrom == cleanTo) {
      throw StateError('Choose a different destination table.');
    }
    final actor = handledBy.trim().isEmpty ? 'Staff' : handledBy.trim();
    final now = TimeUtils.nowQatar();

    final impending = await checkImpendingReservationForTable(
      branchId: cleanBranch,
      tableId: cleanTo,
      buffer: const Duration(minutes: 60),
      now: now,
    );
    if (impending != null && impending.id != reservationId) {
      throw StateError(
        'Destination table $cleanTo has an upcoming reservation for ${impending.customerName} at ${impending.timeDisplay}. Choose another table.',
      );
    }

    final resRef = _reservations(cleanBranch).doc(reservationId);
    final branchRef = _db.collection(_branchCollection).doc(cleanBranch);

    String resolvedTableName = cleanTo;
    await _db.runTransaction((txn) async {
      final resSnap = await txn.get(resRef);
      if (!resSnap.exists) throw StateError('Reservation not found.');
      final res = TableReservation.fromFirestore(resSnap);
      if (res.status != ReservationStatus.seated) {
        throw StateError('Only seated reservations can be relocated.');
      }

      DocumentReference<Map<String, dynamic>>? bulkOrderRef;
      bool bulkOrderExists = false;
      if (res.bookingType == 'bulk_order' &&
          (res.bookingId?.trim().isNotEmpty ?? false)) {
        bulkOrderRef = _db
            .collection(_branchCollection)
            .doc(cleanBranch)
            .collection('bulkOrders')
            .doc(res.bookingId!.trim());
        final bulkSnap = await txn.get(bulkOrderRef);
        bulkOrderExists = bulkSnap.exists;
      }

      final branchSnap = await txn.get(branchRef);
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);
      final tables = _readTables(branchData);

      final toTable = _readTable(tables[cleanTo]);
      if (toTable == null) {
        throw StateError('Destination table does not exist.');
      }
      final toStatus =
          (toTable['status'] ?? 'available').toString().toLowerCase();
      final toHolderId = toTable['reservationId']?.toString();
      if (toStatus == 'occupied' ||
          toStatus == 'dirty' ||
          _hasActiveTableBlocker(toTable)) {
        throw StateError(
            'Destination table is not available (status: $toStatus).');
      }
      if (toStatus == 'reserved' &&
          toHolderId != null &&
          toHolderId.isNotEmpty &&
          toHolderId != reservationId) {
        throw StateError(
          'Destination table is currently held for another reservation.',
        );
      }

      final toSeats = TableDataUtils.parseSeats(
            toTable['seats'] ?? toTable['capacity'] ?? toTable['seatCount'],
          ) ??
          0;
      if (toSeats > 0 && res.partySize > toSeats) {
        throw StateError(
          'Party size (${res.partySize}) exceeds destination table capacity ($toSeats seats).',
        );
      }

      final toTableName = toTable['name']?.toString() ?? 'Table $cleanTo';
      resolvedTableName = toTableName;

      final updates = <String, Object?>{
        ...buildReleasedTableUpdates(
          tableRoot: tableRoot,
          tables: tables,
          reservationId: reservationId,
          keepTableIds: {cleanTo},
          releaseSeatedReservation: true,
          seatedReleaseStatus: 'dirty',
        ),
        '$tableRoot.$cleanTo.status': 'occupied',
        '$tableRoot.$cleanTo.occupiedAt': FieldValue.serverTimestamp(),
        '$tableRoot.$cleanTo.occupiedSource': 'reservation',
        '$tableRoot.$cleanTo.occupiedReservationId': reservationId,
        '$tableRoot.$cleanTo.occupiedBy': actor,
        '$tableRoot.$cleanTo.guestCount': res.partySize,
      };

      txn.update(branchRef, updates);

      txn.update(resRef, {
        'tableId': cleanTo,
        'tableName': toTableName,
        'tableIds': [cleanTo],
        'tableNames': [toTableName],
        'updatedAt': FieldValue.serverTimestamp(),
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': 'relocated',
            'fromTableId': cleanFrom,
            'toTableId': cleanTo,
            'by': actor,
            'at': Timestamp.fromDate(now),
            if (reason != null && reason.trim().isNotEmpty)
              'reason': reason.trim(),
          }
        ]),
      });

      if (bulkOrderRef != null && bulkOrderExists) {
        txn.update(bulkOrderRef, {
          'tableId': cleanTo,
          'tableName': toTableName,
          'tableIds': [cleanTo],
          'tableNames': [toTableName],
          'lastUpdated': FieldValue.serverTimestamp(),
        });
      }
    });

    return ReservationActionResult(
      status: ReservationStatus.seated,
      message:
          'Reservation relocated to ${TableReservation.formatTableHeading(resolvedTableName)}. Previous table marked for cleaning.',
    );
  }
}
