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

    // Write reservation doc + mark table as reserved (if date is today)
    final batch = FirebaseFirestore.instance.batch();
    final resRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId)
        .collection(_reservationsSubcollection)
        .doc();

    batch.set(resRef, reservation.toMap());

    // Only mark table as reserved if the reservation is for today
    final now = DateTime.now();
    final isToday = dateTime.year == now.year &&
        dateTime.month == now.month &&
        dateTime.day == now.day;

    if (isToday) {
      final branchRef = FirebaseFirestore.instance
          .collection(_branchCollection)
          .doc(branchId);
      batch.update(branchRef, {
        'Tables.$tableId.status': 'reserved',
        'Tables.$tableId.reservationId': resRef.id,
        'Tables.$tableId.reservationCustomer': customerName,
        'Tables.$tableId.reservationTime': Timestamp.fromDate(dateTime),
      });
    }

    await batch.commit();
    return resRef.id;
  }

  // ── Seat a Reservation ──────────────────────────────────────────────────
  /// Marks reservation as seated and sets table to occupied
  Future<void> seatReservation({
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
      'status': ReservationStatus.seated.firestoreValue,
      'seatedAt': FieldValue.serverTimestamp(),
    });

    // Table status will be set to 'occupied' by PosService when order is created
    // We just clear the reservation metadata from the table
    final branchRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId);
    batch.update(branchRef, {
      'Tables.$tableId.status': 'available', // PosService will set 'occupied'
      'Tables.$tableId.reservationId': FieldValue.delete(),
      'Tables.$tableId.reservationCustomer': FieldValue.delete(),
      'Tables.$tableId.reservationTime': FieldValue.delete(),
    });

    await batch.commit();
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
    final branchRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId);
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

    final branchRef = FirebaseFirestore.instance
        .collection(_branchCollection)
        .doc(branchId);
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
}
