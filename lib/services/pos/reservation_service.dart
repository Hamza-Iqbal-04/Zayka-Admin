// lib/services/pos/reservation_service.dart
// Firestore CRUD service for table reservations.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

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
        .map(_fromSnapshot)
        .handleError((Object e) {
      debugPrint('ReservationService: today stream error: $e');
    });
  }

  Stream<List<TableReservation>> streamUpcomingReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final start = TimeUtils.startOfRestaurantDay(TimeUtils.nowQatar());

    return _reservations(branchId)
        .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
        .where('dateTime', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .orderBy('dateTime')
        .snapshots()
        .map(_fromSnapshot)
        .handleError((Object e) {
      debugPrint('ReservationService: upcoming stream error: $e');
    });
  }

  Stream<List<TableReservation>> streamAllReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    return _reservations(branchId)
        .orderBy('dateTime', descending: true)
        .limit(75)
        .snapshots()
        .map(_fromSnapshot)
        .handleError((Object e) {
      debugPrint('ReservationService: all stream error: $e');
    });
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
            .where((reservation) => reservation.tableId.trim().isNotEmpty)
            .toList())
        .handleError((Object e) {
      debugPrint('ReservationService: floor stream error: $e');
    });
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
        .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
        .limit(500)
        .snapshots()
        .map((snap) => _fromSnapshot(snap).where((reservation) {
              return reservation.dateTime.isBefore(end) &&
                  reservation.endTime.isAfter(start);
            }).toList())
        .handleError((Object e) {
      debugPrint('ReservationService: date availability stream error: $e');
    });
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
  }) {
    final cleanTableId = tableId.trim();
    if (cleanTableId.isEmpty) return null;
    for (final reservation in reservations) {
      if (!reservation.isUpcoming || reservation.tableId != cleanTableId) {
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
    final allowedAt = reservation.dateTime.add(noShowGracePeriod);
    return !current.isBefore(allowedAt);
  }

  Future<String> createReservation({
    required String branchId,
    required String tableId,
    required String tableName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime dateTime,
    String? notes,
    required String createdBy,
    int durationMinutes = defaultDurationMinutes,
  }) async {
    final normalizedDate = TimeUtils.getRestaurantTime(dateTime);
    final normalizedDuration = durationMinutes.clamp(15, 1440).toInt();
    _validateReservationInput(
      branchId: branchId,
      tableId: tableId,
      customerName: customerName,
      partySize: partySize,
      dateTime: normalizedDate,
      durationMinutes: normalizedDuration,
    );

    final reservation = TableReservation(
      id: '',
      branchIds: [branchId],
      tableId: tableId,
      tableName: tableName.trim().isEmpty ? 'Table $tableId' : tableName.trim(),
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
    final lockRefs = _reservationLockRefs(
      branchId: branchId,
      tableId: tableId,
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
      final table = _readTable(tables[tableId]);
      if (table == null) {
        throw StateError('Selected table no longer exists.');
      }

      _validateTableCapacity(table, partySize);
      final shouldHold = shouldHoldTable(
        normalizedDate,
        now: now,
        durationMinutes: normalizedDuration,
      );
      if (shouldHold) {
        _validateTableCanBeHeld(table);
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
              'tableId': tableId,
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
        txn.update(branchRef, {
          '$tableRoot.$tableId.status': 'reserved',
          '$tableRoot.$tableId.reservationId': reservationRef.id,
          '$tableRoot.$tableId.reservationCustomer': reservation.customerName,
          '$tableRoot.$tableId.reservationTime':
              Timestamp.fromDate(normalizedDate),
        });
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
    );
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

      // If targetResId is not provided, look it up from the table in Branch document
      if (targetResId == null || targetResId.isEmpty) {
        final branchSnap =
            await _db.collection(_branchCollection).doc(cleanBranchId).get();
        if (!branchSnap.exists) return;
        final branchData = branchSnap.data() ?? {};
        final tables = _readTables(branchData);
        final table = _readTable(tables[cleanTableId]);
        if (table != null) {
          targetResId = table['occupiedReservationId']?.toString().trim();
          if (targetResId == null || targetResId.isEmpty) {
            targetResId = table['reservationId']?.toString().trim();
          }
        }
      }

      if (targetResId == null || targetResId.isEmpty) return;

      final resRef = _reservations(cleanBranchId).doc(targetResId);
      final resSnap = await resRef.get();
      if (!resSnap.exists) return;
      final reservation = TableReservation.fromFirestore(resSnap);

      // Only complete if not already terminal
      if (reservation.isTerminal) return;

      await completeReservation(
        branchId: cleanBranchId,
        reservationId: targetResId,
        tableId: reservation.tableId.isNotEmpty
            ? reservation.tableId
            : cleanTableId,
        handledBy: actor ?? 'System',
        reason: reason ?? 'Table dining completed and cleared',
      );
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
      final dayEnd = dayStart.add(const Duration(days: 2));
      final reservations = await _fetchUpcomingReservationsForWindow(
        branchId: branchId,
        start: dayStart,
        end: dayEnd,
      );
      final activeById = {
        for (final reservation in reservations)
          if (reservation.id.isNotEmpty) reservation.id: reservation,
      };

      final branchRef = _db.collection(_branchCollection).doc(branchId);
      final branchSnap = await branchRef.get();
      if (!branchSnap.exists) return;
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);
      final tables = _readTables(branchData);
      final updates = <String, Object?>{};

      for (final entry in tables.entries) {
        final tableId = entry.key;
        final table = _readTable(entry.value);
        if (table == null) continue;
        final status = (table['status'] ?? '').toString().toLowerCase();
        final reservationId = table['reservationId']?.toString();
        if (status != 'reserved' || reservationId == null) continue;
        final reservation = activeById[reservationId];
        final stillHeld = reservation != null &&
            reservation.tableId == tableId &&
            shouldHoldTable(
              reservation.dateTime,
              now: now,
              durationMinutes: reservation.durationMinutes,
            );
        if (!stillHeld) {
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
        final table = _readTable(tables[reservation.tableId]);
        if (table == null) continue;
        final status =
            (table['status'] ?? 'available').toString().toLowerCase();
        final reservationId = table['reservationId']?.toString();
        if (status == 'occupied' || status == 'dirty') continue;
        if (status == 'reserved' &&
            reservationId != null &&
            reservationId.isNotEmpty &&
            reservationId != reservation.id) {
          continue;
        }
        updates['$tableRoot.${reservation.tableId}.status'] = 'reserved';
        updates['$tableRoot.${reservation.tableId}.reservationId'] =
            reservation.id;
        updates['$tableRoot.${reservation.tableId}.reservationCustomer'] =
            reservation.customerName;
        updates['$tableRoot.${reservation.tableId}.reservationTime'] =
            Timestamp.fromDate(reservation.dateTime);
      }

      if (updates.isNotEmpty) {
        await branchRef.update(updates);
      }
    } catch (e) {
      debugPrint('ReservationService: hold sync skipped: $e');
    }
  }

  bool shouldHoldTable(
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
    final end = reservationTime.add(holdAfterReservation);
    return !current.isBefore(start) && !current.isAfter(end);
  }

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
      if (reservation.tableId.isNotEmpty &&
          reservation.tableId != tableId &&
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

      final lockRefs = _reservationLockRefs(
        branchId: branchId,
        tableId: tableId,
        dateTime: reservation.dateTime,
        durationMinutes: reservation.durationMinutes,
      );
      final lockSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final lockRef in lockRefs) {
        lockSnaps.add(await txn.get(lockRef));
      }

      final status = (table['status'] ?? '').toString().toLowerCase();
      final tableReservationId = table['reservationId']?.toString();
      if (targetStatus == ReservationStatus.seated) {
        if (status == 'occupied' || status == 'dirty') {
          throw StateError(status == 'dirty'
              ? 'This table needs cleaning before seating this reservation.'
              : 'This table is already occupied.');
        }
        if (status == 'reserved' &&
            tableReservationId != null &&
            tableReservationId.isNotEmpty &&
            tableReservationId != reservationId) {
          throw StateError(
              'This table is already held for another reservation.');
        }
      }

      final resUpdates = <String, dynamic>{
        'status': targetStatus.firestoreValue,
        timestampField: FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'statusChangedAt': FieldValue.serverTimestamp(),
        'statusChangedBy': actor,
        if (targetStatus == ReservationStatus.completed) 'completedBy': actor,
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': overrideTableId != null
                ? 'reassigned_and_seated'
                : targetStatus.firestoreValue,
            'by': actor,
            'at': Timestamp.fromDate(now),
            if (overrideTableId != null) 'previousTableId': tableId,
            if (overrideTableId != null) 'newTableId': effectiveTableId,
          }
        ]),
      };

      if (overrideTableId != null) {
        resUpdates['tableId'] = effectiveTableId;
        resUpdates['tableName'] = effectiveTableName;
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
      if (targetStatus == ReservationStatus.seated) {
        updates.addAll({
          '$tableRoot.$effectiveTableId.status': 'occupied',
          '$tableRoot.$effectiveTableId.occupiedAt':
              FieldValue.serverTimestamp(),
          '$tableRoot.$effectiveTableId.occupiedSource': 'reservation',
          '$tableRoot.$effectiveTableId.occupiedReservationId': reservationId,
          '$tableRoot.$effectiveTableId.occupiedBy': actor,
          '$tableRoot.$effectiveTableId.guestCount': reservation.partySize,
          '$tableRoot.$effectiveTableId.reservationId': FieldValue.delete(),
          '$tableRoot.$effectiveTableId.reservationCustomer':
              FieldValue.delete(),
          '$tableRoot.$effectiveTableId.reservationTime': FieldValue.delete(),
        });

        // Clean up original table hold if different
        if (overrideTableId != null && tableId != effectiveTableId) {
          final origTable = _readTable(tables[tableId]);
          if (origTable != null) {
            final origResId = origTable['reservationId']?.toString();
            final origStatus =
                (origTable['status'] ?? '').toString().toLowerCase();
            if (origResId == reservationId || origStatus == 'reserved') {
              updates['$tableRoot.$tableId.reservationId'] =
                  FieldValue.delete();
              updates['$tableRoot.$tableId.reservationCustomer'] =
                  FieldValue.delete();
              updates['$tableRoot.$tableId.reservationTime'] =
                  FieldValue.delete();
              if (origStatus == 'reserved') {
                updates['$tableRoot.$tableId.status'] =
                    _statusAfterReservationRelease(origTable);
              }
            }
          }
        }
      } else if (targetStatus == ReservationStatus.completed) {
        // When completing a reservation, clean up reservation markers from the table
        if (table['occupiedReservationId']?.toString() == reservationId) {
          updates['$tableRoot.$effectiveTableId.occupiedReservationId'] =
              FieldValue.delete();
          // If the table was occupied strictly by this reservation and has no active orders, free/dirty it
          if (status == 'occupied' &&
              table['occupiedSource']?.toString() == 'reservation' &&
              !_hasActiveTableBlocker(table)) {
            updates.addAll({
              '$tableRoot.$effectiveTableId.status': 'dirty',
              '$tableRoot.$effectiveTableId.occupiedSource': FieldValue.delete(),
              '$tableRoot.$effectiveTableId.occupiedAt': FieldValue.delete(),
              '$tableRoot.$effectiveTableId.occupiedBy': FieldValue.delete(),
              '$tableRoot.$effectiveTableId.guestCount': FieldValue.delete(),
              '$tableRoot.$effectiveTableId.dirtyAt':
                  FieldValue.serverTimestamp(),
            });
          }
        }
      } else if (targetStatus == ReservationStatus.cancelled &&
          reservation.isSeated) {
        if (status == 'occupied' &&
            table['occupiedReservationId']?.toString() == reservationId) {
          updates.addAll({
            '$tableRoot.$effectiveTableId.status': 'available',
            '$tableRoot.$effectiveTableId.occupiedAt': FieldValue.delete(),
            '$tableRoot.$effectiveTableId.occupiedSource': FieldValue.delete(),
            '$tableRoot.$effectiveTableId.occupiedReservationId':
                FieldValue.delete(),
            '$tableRoot.$effectiveTableId.occupiedBy': FieldValue.delete(),
            '$tableRoot.$effectiveTableId.guestCount': FieldValue.delete(),
          });
        }
      } else if (tableReservationId == reservationId ||
          (status == 'reserved' && tableReservationId == null)) {
        updates.addAll({
          '$tableRoot.$effectiveTableId.reservationId': FieldValue.delete(),
          '$tableRoot.$effectiveTableId.reservationCustomer':
              FieldValue.delete(),
          '$tableRoot.$effectiveTableId.reservationTime': FieldValue.delete(),
        });
        if (status == 'reserved') {
          updates['$tableRoot.$effectiveTableId.status'] =
              _statusAfterReservationRelease(table);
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
      message: _actionSuccessMessage(targetStatus),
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
    return branchData.containsKey('Tables') ? 'Tables' : 'tables';
  }

  Map<String, dynamic> _readTables(Map<String, dynamic> branchData) {
    final raw = branchData['Tables'] ?? branchData['tables'];
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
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

  void _validateTableCapacity(Map<String, dynamic> table, int partySize) {
    final seats = int.tryParse(table['seats']?.toString() ?? '');
    if (seats != null && seats > 0 && partySize > seats) {
      throw StateError('Party size exceeds this table capacity.');
    }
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

  String _statusAfterReservationRelease(Map<String, dynamic> table) {
    final status = (table['status'] ?? 'available').toString().toLowerCase();
    if (status == 'dirty') return 'dirty';
    if (_hasActiveTableBlocker(table)) return 'occupied';
    return 'available';
  }

  bool _hasActiveTableBlocker(Map<String, dynamic> table) {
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

  String _actionSuccessMessage(ReservationStatus status) {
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

  List<DocumentReference<Map<String, dynamic>>> _reservationLockRefs({
    required String branchId,
    required String tableId,
    required DateTime dateTime,
    required int durationMinutes,
  }) {
    return _reservationSlotStarts(dateTime, durationMinutes)
        .map((slotStart) => _reservationLocks(branchId).doc(
              _reservationLockId(tableId: tableId, slotStart: slotStart),
            ))
        .toList(growable: false);
  }

  List<DateTime> _reservationSlotStarts(
      DateTime dateTime, int durationMinutes) {
    final normalizedDuration =
        durationMinutes.clamp(15, maxDurationMinutes).toInt();
    final start = DateTime(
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
        throw StateError(
          'This table already has an active reservation during that time.',
        );
      }
    }
  }

  Future<void> syncBulkOrderReservation({
    required String branchId,
    required String bulkOrderId,
    required String? tableId,
    required String? tableName,
    required String customerName,
    required String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    required BulkOrderStatus bulkOrderStatus,
    required String createdBy,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanBulkOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanBulkOrderId.isEmpty) return;

    final cleanTableId = tableId?.trim() ?? '';
    final cleanTableName = tableName?.trim() ?? '';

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

    final hasTable = cleanTableId.isNotEmpty &&
        bulkOrderStatus != BulkOrderStatus.cancelled;

    final resRef = _reservations(cleanBranchId).doc(cleanBulkOrderId);
    final branchRef = _db.collection(_branchCollection).doc(cleanBranchId);
    final now = TimeUtils.nowQatar();

    // If we have a table and the reservation is upcoming, prepare new locks
    final List<DocumentReference<Map<String, dynamic>>> newLockRefs;
    final int durationMinutes = 1440; // 24 hours lock for bulk order events (lock for the whole day)
    final dayStartDate = TimeUtils.startOfRestaurantDay(eventDate);
    final startAtMs = dayStartDate.millisecondsSinceEpoch;
    final endAtMs = dayStartDate.add(Duration(minutes: durationMinutes)).millisecondsSinceEpoch;

    if (hasTable && resStatus == ReservationStatus.upcoming) {
      newLockRefs = _reservationLockRefs(
        branchId: cleanBranchId,
        tableId: cleanTableId,
        dateTime: dayStartDate,
        durationMinutes: durationMinutes,
      );
    } else {
      newLockRefs = const [];
    }

    await _db.runTransaction((txn) async {
      // If we don't have a table or the bulk order is cancelled, we cancel or delete the reservation
      if (!hasTable) {
        // Delete or cancel reservation document
        final resSnap = await txn.get(resRef);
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

        // If the table was held, release it from the branch document
        final branchSnap = await txn.get(branchRef);
        if (branchSnap.exists) {
          final branchData = branchSnap.data() ?? {};
          final tableRoot = _tablesRootKey(branchData);
          final tables = _readTables(branchData);
          
          // Find if any table was holding this reservation
          for (final entry in tables.entries) {
            final tId = entry.key;
            final tData = _readTable(entry.value);
            if (tData != null && tData['reservationId']?.toString() == cleanBulkOrderId) {
              txn.update(branchRef, {
                '$tableRoot.$tId.status': _statusAfterReservationRelease(tData),
                '$tableRoot.$tId.reservationId': FieldValue.delete(),
                '$tableRoot.$tId.reservationCustomer': FieldValue.delete(),
                '$tableRoot.$tId.reservationTime': FieldValue.delete(),
              });
            }
          }
        }
        return;
      }

      // If we have a table:
      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) {
        throw StateError('Selected branch no longer exists.');
      }
      final branchData = branchSnap.data() ?? {};
      final tableRoot = _tablesRootKey(branchData);
      final tables = _readTables(branchData);
      final table = _readTable(tables[cleanTableId]);
      if (table == null) {
        throw StateError('Selected table no longer exists.');
      }

      // Check if new locks are available (only if status is upcoming)
      if (resStatus == ReservationStatus.upcoming) {
        final lockSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
        for (final lockRef in newLockRefs) {
          lockSnaps.add(await txn.get(lockRef));
        }
        _assertReservationLocksAvailable(
          lockSnaps,
          requestingReservationId: cleanBulkOrderId,
        );
      }

      // Prepare TableReservation object
      final reservation = TableReservation(
        id: cleanBulkOrderId,
        branchIds: [cleanBranchId],
        tableId: cleanTableId,
        tableName: cleanTableName.isEmpty ? 'Table $cleanTableId' : cleanTableName,
        customerName: customerName,
        customerPhone: customerPhone,
        partySize: partySize,
        dateTime: dayStartDate,
        durationMinutes: durationMinutes,
        notes: 'Bulk Order reservation - Event Time: ${ReservationTimeSlots.formatSlot(TimeUtils.getRestaurantTime(eventDate))}',
        status: resStatus,
        createdBy: createdBy,
        createdAt: now,
      );

      // Write reservation document
      txn.set(resRef, reservation.toMap(branchId: cleanBranchId));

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

      // Write new locks
      if (resStatus == ReservationStatus.upcoming) {
        for (final lockRef in newLockRefs) {
          txn.set(
              lockRef,
              {
                'branchIds': [cleanBranchId],
                'tableId': cleanTableId,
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

      // Update table status in Branch doc if we need to hold it now
      final shouldHold = shouldHoldTable(dayStartDate, now: now, durationMinutes: durationMinutes);
      if (shouldHold) {
        if (resStatus == ReservationStatus.upcoming) {
          txn.update(branchRef, {
            '$tableRoot.$cleanTableId.status': 'reserved',
            '$tableRoot.$cleanTableId.reservationId': cleanBulkOrderId,
            '$tableRoot.$cleanTableId.reservationCustomer': customerName,
            '$tableRoot.$cleanTableId.reservationTime': Timestamp.fromDate(TimeUtils.getRestaurantTime(eventDate)),
          });
        } else if (resStatus == ReservationStatus.seated) {
          // Seat reservation
          txn.update(branchRef, {
            '$tableRoot.$cleanTableId.status': 'occupied',
            '$tableRoot.$cleanTableId.occupiedAt': FieldValue.serverTimestamp(),
            '$tableRoot.$cleanTableId.occupiedSource': 'reservation',
            '$tableRoot.$cleanTableId.occupiedReservationId': cleanBulkOrderId,
            '$tableRoot.$cleanTableId.occupiedBy': createdBy,
            '$tableRoot.$cleanTableId.guestCount': partySize,
            '$tableRoot.$cleanTableId.reservationId': FieldValue.delete(),
            '$tableRoot.$cleanTableId.reservationCustomer': FieldValue.delete(),
            '$tableRoot.$cleanTableId.reservationTime': FieldValue.delete(),
          });
        }
      } else {
        // If not holding, ensure table status doesn't have old reservation reference
        final tableStatus = (table['status'] ?? '').toString().toLowerCase();
        if (tableStatus == 'reserved' && table['reservationId']?.toString() == cleanBulkOrderId) {
          txn.update(branchRef, {
            '$tableRoot.$cleanTableId.status': _statusAfterReservationRelease(table),
            '$tableRoot.$cleanTableId.reservationId': FieldValue.delete(),
            '$tableRoot.$cleanTableId.reservationCustomer': FieldValue.delete(),
            '$tableRoot.$cleanTableId.reservationTime': FieldValue.delete(),
          });
        }
      }
    });
  }
}
