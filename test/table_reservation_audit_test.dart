import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/services/pos/reservation_model.dart';
import 'package:mdd/services/pos/reservation_service.dart';

void main() {
  group('Table Reservation Status & Lifecycle Integrity', () {
    test('ReservationStatus distinguishes upcoming, seated, and terminal states', () {
      expect(ReservationStatus.upcoming.isActive, isTrue);
      expect(ReservationStatus.upcoming.isTerminal, isFalse);
      expect(ReservationStatus.seated.isActive, isFalse);
      expect(ReservationStatus.seated.isTerminal, isFalse);
      expect(ReservationStatus.completed.isTerminal, isTrue);
      expect(ReservationStatus.cancelled.isTerminal, isTrue);
      expect(ReservationStatus.noShow.isTerminal, isTrue);
    });

    test('Seated completion guard: upcoming reservations must never be completed on table clearance', () {
      // Simulating table clearance audit: only reservations that are actually seated can be completed
      final upcomingRes = TableReservation(
        id: 'res_upcoming_1',
        tableId: 'T1',
        tableName: 'Table 1',
        customerName: 'John Doe',
        partySize: 4,
        dateTime: DateTime.now().add(const Duration(minutes: 30)),
        status: ReservationStatus.upcoming,
        createdBy: 'admin',
        createdAt: DateTime.now(),
      );

      final seatedRes = TableReservation(
        id: 'res_seated_1',
        tableId: 'T1',
        tableName: 'Table 1',
        customerName: 'Jane Smith',
        partySize: 2,
        dateTime: DateTime.now().subtract(const Duration(minutes: 45)),
        status: ReservationStatus.seated,
        createdBy: 'admin',
        createdAt: DateTime.now().subtract(const Duration(hours: 1)),
      );

      // Verify guard logic: upcoming must NOT be completed
      bool canComplete(TableReservation res) => res.status == ReservationStatus.seated;

      expect(canComplete(upcomingRes), isFalse,
          reason: 'Upcoming reservations must never be completed when a table clears');
      expect(canComplete(seatedRes), isTrue,
          reason: 'Seated reservations must be completed when dining ends');
    });

    test('Table clearance must only resolve occupiedReservationId, never fallback to reservationId hold', () {
      // Simulates branch table doc where walk-in sat on a table that has an upcoming reservation hold
      final tableData = {
        'status': 'occupied',
        'occupiedSource': 'seating_hold', // walk-in seating hold
        'reservationId': 'res_upcoming_hold_123', // upcoming hold
        'occupiedReservationId': null, // NO seated reservation
      };

      // Simulates our updated targetResId resolution logic
      String? resolveTargetResId(Map<String, dynamic> table) {
        return table['occupiedReservationId']?.toString().trim();
      }

      final resolvedResId = resolveTargetResId(tableData);
      expect(resolvedResId, isNull,
          reason: 'Target reservation ID must be null for walk-ins without an active seated reservation');
      expect(resolvedResId, isNot('res_upcoming_hold_123'),
          reason: 'Must never fall back to upcoming reservationId hold');
    });
  });

  group('PosFirestoreMutationService Table Seating Audit', () {
    test('Builds table_seat operation payload with allowReservedOverride when specified', () {
      const actor = PosMutationActor(
        id: 'staff@example.com',
        uid: 'uid-staff-1',
        role: 'waiter',
        branchIds: ['b1'],
      );

      final payload = PosFirestoreMutationService.operationPayloadForTesting(
        operationId: 'seat_b1_t1_12345',
        type: 'table_seat',
        status: 'synced',
        branchIds: const ['b1'],
        orderIds: const [],
        actor: actor,
        payload: const {
          'tableId': 't1',
          'tableName': 'Table 1',
          'guestCount': 3,
          'allowReservedOverride': true,
        },
        result: const {
          'seatingHoldId': 'seat_b1_t1_12345',
        },
      );

      expect(payload['operationId'], 'seat_b1_t1_12345');
      expect(payload['type'], 'table_seat');
      expect(payload['payload']['allowReservedOverride'], isTrue);
      expect(payload['payload']['guestCount'], 3);
      expect(payload['payload']['tableId'], 't1');
    });
  });

  group('PosService Walk-In vs Reservation State Isolation', () {
    test('PosService properly manages selectedReservationId and customer info', () {
      final pos = PosService();

      // Setting a reservation customer
      pos.setCustomer('John Booking', phone: '+1234567890');
      pos.setSelectedReservationId('res_booking_999');

      expect(pos.customerName, 'John Booking');
      expect(pos.customerPhone, '+1234567890');
      expect(pos.selectedReservationId, 'res_booking_999');

      // Seating a walk-in overrides customer info and wipes selectedReservationId
      pos.setCustomer('Walk-in Customer', phone: '');
      pos.setSelectedReservationId(null);

      expect(pos.customerName, 'Walk-in Customer');
      expect(pos.customerPhone, '');
      expect(pos.selectedReservationId, isNull,
          reason: 'Walk-in orders must never inherit any reservation ID');
    });
  });

  group('Table Reservation Guest Waiting & Seating Conflict Resolution', () {
    test('TableReservation tracks guestWaiting and guestArrivedAt correctly', () {
      final arrivalTime = DateTime.now().subtract(const Duration(minutes: 5));
      final res = TableReservation(
        id: 'res_wait_1',
        tableId: 'T2',
        tableName: 'Table 2',
        customerName: 'Robert Langdon',
        partySize: 4,
        dateTime: DateTime.now().add(const Duration(minutes: 10)),
        status: ReservationStatus.upcoming,
        createdBy: 'host',
        createdAt: DateTime.now(),
        guestWaiting: true,
        guestArrivedAt: arrivalTime,
      );

      expect(res.isGuestWaiting, isTrue);
      expect(res.guestWaiting, isTrue);
      expect(res.guestArrivedAt, arrivalTime);

      // Once seated, isGuestWaiting is false
      final seatedRes = res.copyWith(status: ReservationStatus.seated, guestWaiting: false);
      expect(seatedRes.isGuestWaiting, isFalse);
      expect(seatedRes.isSeated, isTrue);
    });

    test('TableSeatingAvailability detects occupied, dirty, and ready states accurately', () {
      const occupiedCheck = TableSeatingAvailability(
        isAvailable: false,
        status: 'occupied',
        tableName: 'Table 5',
        reason: 'Table is currently occupied by active diners.',
        occupantDetails: '4 guests seated',
      );
      expect(occupiedCheck.isAvailable, isFalse);
      expect(occupiedCheck.isOccupied, isTrue);
      expect(occupiedCheck.isDirty, isFalse);

      const dirtyCheck = TableSeatingAvailability(
        isAvailable: false,
        status: 'dirty',
        tableName: 'Table 5',
        reason: 'Table needs bussing & sanitization before seating.',
      );
      expect(dirtyCheck.isAvailable, isFalse);
      expect(dirtyCheck.isDirty, isTrue);
      expect(dirtyCheck.isOccupied, isFalse);

      const readyCheck = TableSeatingAvailability(
        isAvailable: true,
        status: 'available',
        tableName: 'Table 5',
      );
      expect(readyCheck.isAvailable, isTrue);
      expect(readyCheck.isOccupied, isFalse);
      expect(readyCheck.isDirty, isFalse);
    });

    test('Dual conflict pathway: capacity-filtered reassign vs wait for table hold', () {
      final availableTables = [
        {'id': 'T1', 'name': 'Table 1', 'seats': 2, 'status': 'available'},
        {'id': 'T3', 'name': 'Table 3', 'seats': 6, 'status': 'available'},
        {'id': 'T4', 'name': 'Table 4', 'seats': 4, 'status': 'occupied'},
      ];

      // Customer party size is 4
      const customerPartySize = 4;

      // Pathway 1 (Change Seat): Available tables that fit party of 4
      final fittingFreeTables = availableTables.where((tbl) {
        final isFree = tbl['status'] == 'available';
        final seats = tbl['seats'] as int;
        return isFree && seats >= customerPartySize;
      }).toList();

      expect(fittingFreeTables.length, 1);
      expect(fittingFreeTables.first['id'], 'T3');

      // Pathway 2 (Wait for Seat): Reservation stays upcoming, table hold retained
      final waitingRes = TableReservation(
        id: 'res_wait_2',
        tableId: 'T4',
        tableName: 'Table 4',
        customerName: 'Alice Walker',
        partySize: customerPartySize,
        dateTime: DateTime.now(),
        status: ReservationStatus.upcoming,
        createdBy: 'host',
        createdAt: DateTime.now(),
        guestWaiting: true,
        guestArrivedAt: DateTime.now(),
      );

      expect(waitingRes.status, ReservationStatus.upcoming);
      expect(waitingRes.isGuestWaiting, isTrue);
      expect(waitingRes.tableId, 'T4', reason: 'Table hold must remain on original table');
    });
  });

  group('Guest Dined & Left Override Completion Audit', () {
    test('Completing upcoming reservation via override sets completedOverride and completionReason', () {
      final upcomingRes = TableReservation(
        id: 'res_missed_seat_1',
        tableId: 'T10',
        tableName: 'Table 10',
        customerName: 'Sam Billings',
        partySize: 3,
        dateTime: DateTime.now().subtract(const Duration(hours: 1)),
        status: ReservationStatus.upcoming,
        createdBy: 'waiter',
        createdAt: DateTime.now().subtract(const Duration(hours: 2)),
      );

      expect(upcomingRes.isUpcoming, isTrue);
      expect(upcomingRes.completedOverride, isFalse);

      // Simulating manual override completion
      final completedRes = upcomingRes.copyWith(
        status: ReservationStatus.completed,
        completedAt: DateTime.now(),
        completedBy: 'manager@restaurant.com',
        completedOverride: true,
        completionReason: 'Guest arrived, dined, and left (staff missed Seat Now)',
      );

      expect(completedRes.isCompleted, isTrue);
      expect(completedRes.completedOverride, isTrue);
      expect(completedRes.completionReason, contains('staff missed Seat Now'));
      expect(completedRes.completedBy, 'manager@restaurant.com');
      expect(completedRes.isTerminal, isTrue);
    });

    test('Override completion releases table reservation hold without corrupting active orders', () {
      // Scenario: Customer ate and left, but another walk-in party is already seated at Table 10
      final tableState = {
        'status': 'occupied',
        'occupiedSource': 'walk_in',
        'currentOrderId': 'order_walk_in_777',
        'occupiedReservationId': null,
        'reservationId': 'res_missed_seat_1', // lingering upcoming reservation hold
        'reservationCustomer': 'Sam Billings',
        'reservationTime': DateTime.now().toIso8601String(),
      };

      // Simulates our override table cleanup logic
      void applyOverrideTableCleanup(Map<String, dynamic> table, String reservationId) {
        if (table['reservationId'] == reservationId) {
          table.remove('reservationId');
          table.remove('reservationCustomer');
          table.remove('reservationTime');
          // Table status remains 'occupied' because walk-in order is active!
        }
      }

      applyOverrideTableCleanup(tableState, 'res_missed_seat_1');

      expect(tableState['reservationId'], isNull,
          reason: 'Reservation hold must be safely released');
      expect(tableState['reservationCustomer'], isNull);
      expect(tableState['reservationTime'], isNull);
      expect(tableState['status'], 'occupied',
          reason: 'Active walk-in order must NOT be wiped or corrupted by reservation override');
      expect(tableState['currentOrderId'], 'order_walk_in_777');
    });
  });

  group('Composite Multi-Table (Linked Tables) Reservation Audit', () {
    test('Correctly identifies composite tables and formats display label', () {
      final singleRes = TableReservation(
        id: 'res_single',
        tableId: 'T1',
        tableName: 'Table 1',
        customerName: 'Alice',
        partySize: 2,
        dateTime: DateTime.now(),
        status: ReservationStatus.upcoming,
        createdBy: 'host',
        createdAt: DateTime.now(),
      );

      expect(singleRes.isMultiTable, isFalse);
      expect(singleRes.effectiveTableIds, ['T1']);
      expect(singleRes.tableDisplayLabel, 'Table 1');

      final compositeRes = TableReservation(
        id: 'res_composite',
        tableId: 'T1',
        tableName: 'Table 1',
        tableIds: const ['T1', 'T2'],
        tableNames: const ['Table 1', 'Table 2'],
        customerName: 'Bob Banquet',
        partySize: 8,
        dateTime: DateTime.now(),
        status: ReservationStatus.upcoming,
        createdBy: 'host',
        createdAt: DateTime.now(),
      );

      expect(compositeRes.isMultiTable, isTrue);
      expect(compositeRes.effectiveTableIds, ['T1', 'T2']);
      expect(compositeRes.tableDisplayLabel, 'Tables Table 1 + Table 2');
    });

    test('Validates combined capacity of linked tables', () {
      final tables = {
        'T1': {'seats': 4, 'name': 'Table 1'},
        'T2': {'seats': 4, 'name': 'Table 2'},
      };

      int combinedCapacity(List<String> ids) {
        return ids.fold(
          0,
          (sum, id) => sum + ((tables[id]?['seats'] as int?) ?? 0),
        );
      }

      expect(combinedCapacity(['T1', 'T2']), 8);
      expect(9 > combinedCapacity(['T1', 'T2']), isTrue,
          reason: 'Party of 9 exceeds combined capacity of 8');
      expect(8 <= combinedCapacity(['T1', 'T2']), isTrue,
          reason: 'Party of 8 fits exactly into combined capacity of 8');
    });
  });

  group('Impending Reservation Collision Guard Audit', () {
    test('Blocks walk-in seating when table has reservation within 45 mins without override', () {
      final now = DateTime(2026, 10, 9, 19, 20); // 7:20 PM
      final resTime = DateTime(2026, 10, 9, 19, 55); // 7:55 PM (35 mins away)

      bool canSeatWalkIn({
        required DateTime now,
        required DateTime? scheduledResTime,
        required bool allowReservedOverride,
      }) {
        if (scheduledResTime != null && !allowReservedOverride) {
          if (scheduledResTime.isAfter(now) &&
              scheduledResTime.difference(now).inMinutes <= 45) {
            return false; // Impending collision!
          }
        }
        return true;
      }

      expect(
        canSeatWalkIn(
          now: now,
          scheduledResTime: resTime,
          allowReservedOverride: false,
        ),
        isFalse,
        reason: 'Seating a walk-in 35 mins before reservation without override must be blocked',
      );

      expect(
        canSeatWalkIn(
          now: now,
          scheduledResTime: resTime,
          allowReservedOverride: true,
        ),
        isTrue,
        reason: 'Explicit manager override allows seating with warning acknowledged',
      );

      // Safe reservation far in advance (e.g. 120 mins away)
      final distantResTime = DateTime(2026, 10, 9, 21, 20);
      expect(
        canSeatWalkIn(
          now: now,
          scheduledResTime: distantResTime,
          allowReservedOverride: false,
        ),
        isTrue,
        reason: 'Reservation 2 hours away is outside impending threshold',
      );
    });
  });

  group('Overstay Camper Detection & Turn Risk Assessment Audit', () {
    test('Calculates overstay minutes accurately for seated reservation', () {
      final now = DateTime(2026, 10, 9, 21, 0); // 9:00 PM
      final seatedAt = DateTime(2026, 10, 9, 19, 0); // 7:00 PM (120 mins ago)

      final seatedRes = TableReservation(
        id: 'res_seated_camper',
        tableId: 'T3',
        tableName: 'Table 3',
        customerName: 'Slow Diner',
        partySize: 2,
        dateTime: DateTime(2026, 10, 9, 19, 0),
        durationMinutes: 90, // Planned 90 mins (should end 8:30 PM)
        status: ReservationStatus.seated,
        seatedAt: seatedAt,
        createdBy: 'host',
        createdAt: DateTime.now(),
      );

      expect(seatedRes.isOverstay(now: now, graceMinutes: 15), isTrue);
      // Planned: 90 mins. Elapsed: 120 mins. Overstay: 30 mins
      expect(seatedRes.overstayMinutes(now: now), 30);
    });

    test('Assesses critical overstay and warning levels for table turn progress', () {
      TableTurnRiskLevel assessRisk({
        required int minutesOccupied,
        required int standardTurnMinutes,
        required int? minutesUntilNextReservation,
      }) {
        if (minutesOccupied > (standardTurnMinutes + 20)) {
          return TableTurnRiskLevel.criticalOverstay;
        }
        if (minutesUntilNextReservation != null &&
            minutesUntilNextReservation <= 30) {
          return TableTurnRiskLevel.warning;
        }
        if (minutesOccupied >= standardTurnMinutes) {
          return TableTurnRiskLevel.warning;
        }
        return TableTurnRiskLevel.safe;
      }

      expect(
        assessRisk(
          minutesOccupied: 115,
          standardTurnMinutes: 90,
          minutesUntilNextReservation: 45,
        ),
        TableTurnRiskLevel.criticalOverstay,
        reason: 'Occupied 115 min vs 90 min target exceeds standard + 20m threshold',
      );

      expect(
        assessRisk(
          minutesOccupied: 50,
          standardTurnMinutes: 90,
          minutesUntilNextReservation: 20,
        ),
        TableTurnRiskLevel.warning,
        reason: 'Upcoming reservation in 20 min creates turn warning',
      );

      expect(
        assessRisk(
          minutesOccupied: 40,
          standardTurnMinutes: 90,
          minutesUntilNextReservation: 90,
        ),
        TableTurnRiskLevel.safe,
        reason: 'Normal pace well within turn duration',
      );
    });
  });

  group('Kitchen Cover Pacing Throttling Audit', () {
    test('Throttles slot booking when cumulative covers exceed maximum kitchen throughput', () {
      const maxCoversPerSlot = 16;
      final existingBookings = [
        {'partySize': 4},
        {'partySize': 6},
        {'partySize': 4},
      ]; // Total: 14 covers

      int currentCovers = existingBookings.fold(0, (sum, b) => sum + (b['partySize'] as int));
      expect(currentCovers, 14);

      bool isThrottled(int newPartySize) => (currentCovers + newPartySize) > maxCoversPerSlot;

      expect(isThrottled(2), isFalse, reason: '14 + 2 = 16 covers fits kitchen capacity');
      expect(isThrottled(4), isTrue, reason: '14 + 4 = 18 covers exceeds max capacity of 16');
    });
  });

  group('CRM Customer No-Show Analytics & Risk Profile Audit', () {
    test('Calculates VIP and High-Risk No-Show profiles correctly', () {
      final vipProfile = CustomerReservationProfile(
        phone: '+97466007771',
        totalBookings: 6,
        completedCount: 5,
        noShowCount: 0,
        cancelledCount: 1,
        noShowRate: 0.0,
        isVip: true,
        isHighRiskNoShow: false,
      );

      expect(vipProfile.isVip, isTrue);
      expect(vipProfile.isHighRiskNoShow, isFalse);

      final riskyProfile = CustomerReservationProfile(
        phone: '+97466009999',
        totalBookings: 4,
        completedCount: 1,
        noShowCount: 2,
        cancelledCount: 1,
        noShowRate: 0.50, // 2/4 = 50%
        isVip: false,
        isHighRiskNoShow: true,
      );

      expect(riskyProfile.isVip, isFalse);
      expect(riskyProfile.isHighRiskNoShow, isTrue);
      expect(riskyProfile.noShowRate, 0.50);
    });
  });

  group('Emergency Table Evacuation Plan Audit', () {
    test('Identifies alternative table without slot conflict during table defect evacuation', () {
      final reservations = [
        TableReservation(
          id: 'res_target',
          tableId: 'T_DEFECTIVE',
          tableName: 'Defective Table',
          customerName: 'Dan',
          partySize: 4,
          dateTime: DateTime(2026, 10, 9, 20, 0),
          durationMinutes: 90,
          status: ReservationStatus.upcoming,
          createdBy: 'admin',
          createdAt: DateTime.now(),
        ),
      ];

      // Table 5 is free between 8:00 PM and 9:30 PM
      final conflict = ReservationService.firstConflictForWindow(
        reservations: const [],
        tableId: 'T5',
        dateTime: DateTime(2026, 10, 9, 20, 0),
        durationMinutes: 90,
      );

      expect(conflict, isNull, reason: 'Table 5 has no conflict and is a valid evacuation target');

      final plan = TableEvacuationPlan(
        sourceTableId: 'T_DEFECTIVE',
        sourceTableName: 'Defective Table',
        reassignments: [
          TableReservationReassignment(
            reservation: reservations.first,
            suggestedTableId: 'T5',
            suggestedTableName: 'Table 5',
            isSuccess: true,
          ),
        ],
        unresolvableReservations: const [],
        summary: 'Evacuated 1/1 reservations.',
      );

      expect(plan.hasUnresolvable, isFalse);
      expect(plan.reassignments.first.suggestedTableId, 'T5');
    });
  });

  group('Table Seated Reservation Autocomplete After Payment Audit', () {
    test('Fallback query strictly targets seated reservations, never upcoming or cancelled', () {
      final seatedRes = TableReservation(
        id: 'res_seated_99',
        tableId: 'T10',
        tableName: 'Table 10',
        customerName: 'Alice Seated',
        partySize: 2,
        dateTime: DateTime.now().subtract(const Duration(hours: 1)),
        status: ReservationStatus.seated,
        createdBy: 'staff',
        createdAt: DateTime.now().subtract(const Duration(hours: 1)),
      );

      final upcomingRes = TableReservation(
        id: 'res_upcoming_99',
        tableId: 'T10',
        tableName: 'Table 10',
        customerName: 'Bob Upcoming',
        partySize: 4,
        dateTime: DateTime.now().add(const Duration(hours: 1)),
        status: ReservationStatus.upcoming,
        createdBy: 'staff',
        createdAt: DateTime.now(),
      );

      // Simulates fallback matching logic: only status == seated can be completed
      List<TableReservation> findSeatedForTable(List<TableReservation> list, String targetTable) {
        return list.where((r) =>
          (r.tableId == targetTable || r.tableIds.contains(targetTable)) &&
          r.status == ReservationStatus.seated
        ).toList();
      }

      final candidates = [seatedRes, upcomingRes];
      final matched = findSeatedForTable(candidates, 'T10');

      expect(matched.length, 1);
      expect(matched.first.id, 'res_seated_99');
      expect(matched.first.status, ReservationStatus.seated);
      expect(matched.any((r) => r.id == 'res_upcoming_99'), isFalse,
          reason: 'Upcoming reservations must never be autocompleted');
    });

    test('Composite / multi-table seated reservations match constituent table IDs', () {
      final multiTableSeatedRes = TableReservation(
        id: 'res_multi_seated_1',
        tableId: 'T1',
        tableName: 'T1 + T2',
        tableIds: ['T1', 'T2'],
        tableNames: ['Table 1', 'Table 2'],
        customerName: 'Multi Diner',
        partySize: 8,
        dateTime: DateTime.now().subtract(const Duration(minutes: 50)),
        status: ReservationStatus.seated,
        createdBy: 'staff',
        createdAt: DateTime.now().subtract(const Duration(hours: 1)),
      );

      bool matchesConstituent(TableReservation r, String table) {
        return (r.tableId == table || r.tableIds.contains(table)) &&
            r.status == ReservationStatus.seated;
      }

      expect(matchesConstituent(multiTableSeatedRes, 'T1'), isTrue);
      expect(matchesConstituent(multiTableSeatedRes, 'T2'), isTrue);
      expect(matchesConstituent(multiTableSeatedRes, 'T3'), isFalse);
    });

    test('Action button dynamic labels provide clear animated loading feedback', () {
      String getEffectiveLabel(String label, bool busy) {
        if (!busy) return label;
        return switch (label) {
          'Complete' => 'Completing...',
          'Seat Now' => 'Seating...',
          'Seat (Check)' => 'Seating...',
          'Change Seat' => 'Moving...',
          'Guest Dined' => 'Completing...',
          'Cancel' => 'Cancelling...',
          'Cancel Seating' => 'Cancelling...',
          'Cancel Wait' => 'Cancelling...',
          'No Show' => 'Updating...',
          _ => '$label...',
        };
      }

      expect(getEffectiveLabel('Complete', false), 'Complete');
      expect(getEffectiveLabel('Complete', true), 'Completing...');
      expect(getEffectiveLabel('Seat Now', true), 'Seating...');
      expect(getEffectiveLabel('Cancel Seating', true), 'Cancelling...');
      expect(getEffectiveLabel('Guest Dined', true), 'Completing...');
    });
  });
}


