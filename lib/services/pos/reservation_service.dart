// lib/services/pos/reservation_service.dart
// Firestore CRUD service for table reservations

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'reservation_model.dart';

class ReservationService {
  static const String _reservationsSubcollection = 'reservations';
  static const String _branchCollection = 'Branch';

  // ── Stream: Today's reservations for a branch ─────────────────────────
  Stream<List<TableReservation>> streamTodayReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayEnd = todayStart.add(const Duration(days: 1));

    return FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .where('dateTime',
            isGreaterThanOrEqualTo: Timestamp.fromDate(todayStart))
        .where('dateTime', isLessThan: Timestamp.fromDate(todayEnd))
        .orderBy('dateTime')
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => TableReservation.fromFirestore(d)).toList());
  }

  // ── Stream: Upcoming reservations (today + future) ────────────────────
  Stream<List<TableReservation>> streamUpcomingReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);

    return FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
        .where('dateTime',
            isGreaterThanOrEqualTo: Timestamp.fromDate(todayStart))
        .orderBy('dateTime')
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => TableReservation.fromFirestore(d)).toList());
  }

  // ── Stream: All reservations (paginated, most recent first) ───────────
  Stream<List<TableReservation>> streamAllReservations(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(const []);
    return FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .orderBy('dateTime', descending: true)
        .limit(50)
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => TableReservation.fromFirestore(d)).toList());
  }

  // ── Create Reservation ──────────────────────────────────────────────────
  /// Creates a reservation and marks the table as "reserved" in the floor plan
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
  }) async {
    _validateReservationInput(
      branchId: branchId,
      tableId: tableId,
      customerName: customerName,
      partySize: partySize,
      dateTime: dateTime,
    );
    await _ensureNoReservationConflict(
      branchId: branchId,
      tableId: tableId,
      dateTime: dateTime,
    );

    final reservation = TableReservation(
      id: '', // will be set by Firestore
      tableId: tableId,
      tableName: tableName,
      customerName: customerName,
      customerPhone: customerPhone,
      partySize: partySize,
      dateTime: dateTime,
      notes: notes,
      status: ReservationStatus.upcoming,
      createdBy: createdBy,
      createdAt: DateTime.now(),
    );

    final resRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .doc();
    final branchRef =
        FirebaseFirestore.instance.collection(_branchCollection).doc(branchId);

    await FirebaseFirestore.instance.runTransaction((txn) async {
      final branchSnap = await txn.get(branchRef);
      if (!branchSnap.exists) {
        throw StateError('Selected branch no longer exists.');
      }
      final branchData = branchSnap.data() ?? {};
      final tables = (branchData['Tables'] as Map?) ??
          (branchData['tables'] as Map?) ??
          const {};
      if (!tables.containsKey(tableId)) {
        throw StateError('Selected table no longer exists.');
      }

      txn.set(resRef, reservation.toMap());

      final now = DateTime.now();
      final isToday = dateTime.year == now.year &&
          dateTime.month == now.month &&
          dateTime.day == now.day;

      if (isToday) {
        txn.update(branchRef, {
          'Tables.$tableId.status': 'reserved',
          'Tables.$tableId.reservationId': resRef.id,
          'Tables.$tableId.reservationCustomer': customerName.trim(),
          'Tables.$tableId.reservationTime': Timestamp.fromDate(dateTime),
        });
      }
    });

    return resRef.id;
  }

  // ── Seat a Reservation ──────────────────────────────────────────────────
  /// Marks reservation as seated and sets table to occupied
  Future<void> seatReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
  }) async {
    final resRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .doc(reservationId);
    final branchRef =
        FirebaseFirestore.instance.collection(_branchCollection).doc(branchId);

    await FirebaseFirestore.instance.runTransaction((txn) async {
      final resSnap = await txn.get(resRef);
      if (!resSnap.exists) throw StateError('Reservation no longer exists.');
      final reservation = TableReservation.fromFirestore(resSnap);
      if (!reservation.isUpcoming) {
        throw StateError('Only upcoming reservations can be seated.');
      }
      await txn.get(branchRef);

      txn.update(resRef, {
        'status': ReservationStatus.seated.firestoreValue,
        'seatedAt': FieldValue.serverTimestamp(),
      });
      // Table status will be set to 'occupied' by PosService when order is created.
      txn.update(branchRef, {
        'Tables.$tableId.status': 'available',
        'Tables.$tableId.reservationId': FieldValue.delete(),
        'Tables.$tableId.reservationCustomer': FieldValue.delete(),
        'Tables.$tableId.reservationTime': FieldValue.delete(),
      });
    });
  }

  // ── Cancel Reservation ──────────────────────────────────────────────────
  Future<void> cancelReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
  }) async {
    final batch = FirebaseFirestore.instance.batch();

    final resRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .doc(reservationId);

    batch.update(resRef, {
      'status': ReservationStatus.cancelled.firestoreValue,
      'cancelledAt': FieldValue.serverTimestamp(),
    });

    // Free the table if it was marked reserved
    final branchRef =
        FirebaseFirestore.instance.collection(_branchCollection).doc(branchId);
    batch.update(branchRef, {
      'Tables.$tableId.status': 'available',
      'Tables.$tableId.reservationId': FieldValue.delete(),
      'Tables.$tableId.reservationCustomer': FieldValue.delete(),
      'Tables.$tableId.reservationTime': FieldValue.delete(),
    });

    await batch.commit();
  }

  // ── Mark No Show ────────────────────────────────────────────────────────
  Future<void> markNoShow({
    required String branchId,
    required String reservationId,
    required String tableId,
  }) async {
    final batch = FirebaseFirestore.instance.batch();

    final resRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .doc(reservationId);

    batch.update(resRef, {
      'status': ReservationStatus.noShow.firestoreValue,
      'noShowAt': FieldValue.serverTimestamp(),
    });

    final branchRef =
        FirebaseFirestore.instance.collection(_branchCollection).doc(branchId);
    batch.update(branchRef, {
      'Tables.$tableId.status': 'available',
      'Tables.$tableId.reservationId': FieldValue.delete(),
      'Tables.$tableId.reservationCustomer': FieldValue.delete(),
      'Tables.$tableId.reservationTime': FieldValue.delete(),
    });

    await batch.commit();
  }

  // ── Fetch available tables for a branch ─────────────────────────────────
  Future<Map<String, dynamic>> getAvailableTables(String branchId) async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(_branchCollection)
          .doc(branchId)
          .get();
      final data = snap.data() ?? {};
      final tables = (data['Tables'] as Map?)?.cast<String, dynamic>() ??
          (data['tables'] as Map?)?.cast<String, dynamic>() ??
          <String, dynamic>{};
      return tables;
    } catch (e) {
      debugPrint('ReservationService: Error fetching tables: $e');
      return {};
    }
  }

  void _validateReservationInput({
    required String branchId,
    required String tableId,
    required String customerName,
    required int partySize,
    required DateTime dateTime,
  }) {
    if (branchId.trim().isEmpty) throw ArgumentError('Branch is required.');
    if (tableId.trim().isEmpty) throw ArgumentError('Table is required.');
    if (customerName.trim().isEmpty) {
      throw ArgumentError('Customer name is required.');
    }
    if (partySize <= 0) {
      throw ArgumentError('Party size must be greater than zero.');
    }
    final now = DateTime.now();
    if (dateTime.isBefore(now.subtract(const Duration(minutes: 5)))) {
      throw ArgumentError('Reservation time cannot be in the past.');
    }
  }

  Future<void> _ensureNoReservationConflict({
    required String branchId,
    required String tableId,
    required DateTime dateTime,
  }) async {
    final start = dateTime.subtract(const Duration(minutes: 90));
    final end = dateTime.add(const Duration(minutes: 90));
    final collection = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection);
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
    try {
      final snap = await collection
          .where('tableId', isEqualTo: tableId)
          .where('status', isEqualTo: ReservationStatus.upcoming.firestoreValue)
          .where('dateTime', isGreaterThan: Timestamp.fromDate(start))
          .where('dateTime', isLessThan: Timestamp.fromDate(end))
          .limit(1)
          .get();
      docs = snap.docs;
    } catch (e) {
      debugPrint('ReservationService: conflict index fallback: $e');
      final snap = await collection
          .where('dateTime', isGreaterThan: Timestamp.fromDate(start))
          .where('dateTime', isLessThan: Timestamp.fromDate(end))
          .get();
      docs = snap.docs.where((doc) {
        final data = doc.data();
        return data['tableId']?.toString() == tableId &&
            data['status']?.toString() ==
                ReservationStatus.upcoming.firestoreValue;
      }).toList();
    }
    if (docs.isNotEmpty) {
      throw StateError(
        'This table already has an active reservation near that time.',
      );
    }
  }
}
