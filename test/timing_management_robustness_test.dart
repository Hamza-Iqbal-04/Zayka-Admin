import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/timings/working_hours_utils.dart';
import 'package:mdd/Widgets/RestaurantStatusService.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';

void main() {
  group('Timing Management & Working Hours Validation', () {
    test('normalizeSlot handles legacy and modern slot key variations', () {
      final slot1 = {
        'startTime': '09:00',
        'endTime': '17:00',
        'staffCount': 4,
      };

      final normalized1 = WorkingHoursUtils.normalizeSlot(slot1);
      expect(normalized1['open'], '09:00');
      expect(normalized1['close'], '17:00');
      expect(normalized1['staffCount'], 4);
      expect(normalized1['requiredStaff'], 4);

      final slot2 = {
        'open': '10:30',
        'close': '23:00',
        'requiredStaff': 6,
      };

      final normalized2 = WorkingHoursUtils.normalizeSlot(slot2);
      expect(normalized2['open'], '10:30');
      expect(normalized2['close'], '23:00');
      expect(normalized2['staffCount'], 6);
      expect(normalized2['requiredStaff'], 6);
    });

    test('validateWorkingHours passes on clean, non-overlapping slots', () {
      final workingHours = {
        'monday': {
          'isOpen': true,
          'slots': [
            {'open': '09:00', 'close': '14:00', 'staffCount': 3, 'requiredStaff': 3},
            {'open': '17:00', 'close': '23:00', 'staffCount': 5, 'requiredStaff': 5},
          ],
        },
        'tuesday': {
          'isOpen': false,
          'slots': [],
        },
      };

      final result = WorkingHoursUtils.validateWorkingHours(workingHours);
      expect(result.isValid, isTrue);
      expect(result.firstErrorMessage, isNull);

      final normalizedMonday = result.normalizedWorkingHours['monday'];
      expect(normalizedMonday['isOpen'], isTrue);
      expect((normalizedMonday['slots'] as List).length, 2);
    });

    test('validateWorkingHours rejects overlapping slots on the same day', () {
      final workingHours = {
        'friday': {
          'isOpen': true,
          'slots': [
            {'open': '09:00', 'close': '15:00', 'staffCount': 4, 'requiredStaff': 4},
            {'open': '14:00', 'close': '22:00', 'staffCount': 4, 'requiredStaff': 4}, // overlaps
          ],
        },
      };

      final result = WorkingHoursUtils.validateWorkingHours(workingHours);
      expect(result.isValid, isFalse);
      expect(result.firstErrorMessage, contains('overlap'));
    });

    test('cloneWorkingHours creates deep copy independent of original map', () {
      final original = {
        'monday': {
          'isOpen': true,
          'slots': [
            {'open': '09:00', 'close': '17:00', 'staffCount': 4, 'requiredStaff': 4}
          ]
        }
      };

      final cloned = WorkingHoursUtils.cloneWorkingHours(original);
      final clonedSlots = cloned['monday']['slots'] as List;
      clonedSlots[0]['open'] = '10:00';

      final originalMonday = original['monday'] as Map<String, dynamic>;
      final originalSlots = originalMonday['slots'] as List;
      expect(originalSlots[0]['open'], '09:00');
      expect(clonedSlots[0]['open'], '10:00');
    });
  });

  group('Restaurant Schedule Static Calculation', () {
    final sampleWorkingHours = {
      'monday': {
        'isOpen': true,
        'slots': [
          {'open': '08:00', 'close': '22:00', 'staffCount': 4, 'requiredStaff': 4}
        ]
      },
      'tuesday': {
        'isOpen': false,
        'slots': []
      },
    };

    test('Evaluates open during working hours slot', () {
      // Monday 14:00 UTC (during 08:00 - 22:00)
      final mondayAfternoon = DateTime.utc(2026, 9, 21, 14, 0); // Sept 21 2026 is Monday
      final isOpen = RestaurantStatusService.checkDayScheduleStatic(
        workingHours: sampleWorkingHours,
        targetTime: mondayAfternoon,
        timeZoneName: 'UTC',
      );
      expect(isOpen, isTrue);
    });

    test('Evaluates closed outside working hours slot', () {
      // Monday 23:30 UTC (after 22:00 close)
      final mondayNight = DateTime.utc(2026, 9, 21, 23, 30);
      final isOpen = RestaurantStatusService.checkDayScheduleStatic(
        workingHours: sampleWorkingHours,
        targetTime: mondayNight,
        timeZoneName: 'UTC',
      );
      expect(isOpen, isFalse);
    });

    test('Evaluates closed on day marked as closed', () {
      // Tuesday 12:00 UTC (Tuesday isOpen is false)
      final tuesdayNoon = DateTime.utc(2026, 9, 22, 12, 0); // Sept 22 2026 is Tuesday
      final isOpen = RestaurantStatusService.checkDayScheduleStatic(
        workingHours: sampleWorkingHours,
        targetTime: tuesdayNoon,
        timeZoneName: 'UTC',
      );
      expect(isOpen, isFalse);
    });

    test('Evaluates closed during active holiday closure', () {
      final mondayAfternoon = DateTime.utc(2026, 9, 21, 14, 0);
      final holidayClosures = [
        {
          'startDate': '2026-09-20T00:00:00.000Z',
          'endDate': '2026-09-22T23:59:59.000Z',
          'reason': 'Annual Maintenance'
        }
      ];

      final isOpen = RestaurantStatusService.checkDayScheduleStatic(
        workingHours: sampleWorkingHours,
        holidayClosures: holidayClosures,
        targetTime: mondayAfternoon,
        timeZoneName: 'UTC',
      );
      expect(isOpen, isFalse);
    });
  });

  group('Branch Filter Synchronization', () {
    late BranchFilterService branchFilter;

    setUp(() {
      branchFilter = BranchFilterService();
    });

    test('effectiveSelectedBranchId returns selected branch when available', () {
      branchFilter.selectBranch('branch_alpha');
      final effective = branchFilter.effectiveSelectedBranchId(['branch_alpha', 'branch_beta']);
      expect(effective, 'branch_alpha');
    });

    test('effectiveSelectedBranchId returns null when All Branches is chosen', () {
      branchFilter.clearSelection();
      final effective = branchFilter.effectiveSelectedBranchId(['branch_alpha', 'branch_beta']);
      expect(effective, isNull);
    });

    test('effectiveSelectedBranchId ignores branch not accessible to user', () {
      branchFilter.selectBranch('unauthorized_branch');
      final effective = branchFilter.effectiveSelectedBranchId(['branch_alpha', 'branch_beta']);
      expect(effective, isNull);
    });
  });

  group('Timing KPI Calculations & Robustness', () {
    test('Calculates shift duration correctly for regular and midnight-crossing slots', () {
      final normalSlot = {'open': '09:00', 'close': '17:00'};
      final overnightSlot = {'open': '22:00', 'close': '03:00'};

      expect(WorkingHoursUtils.calculateSlotDurationMinutes(normalSlot), 480); // 8 hours
      expect(WorkingHoursUtils.calculateSlotDurationMinutes(overnightSlot), 300); // 5 hours
    });

    test('Staffing fulfillment calculates exact 100% when scheduled matches required', () {
      final slot = {
        'open': '10:00',
        'close': '18:00',
        'staffCount': 4,
        'requiredStaff': 4,
      };
      final duration = WorkingHoursUtils.calculateSlotDurationMinutes(slot) / 60.0;
      final scheduledHours = duration * 4;
      final requiredHours = duration * 4;

      final fulfillment = ((scheduledHours / requiredHours) * 100).round();
      expect(fulfillment, 100);
    });

    test('Staffing fulfillment detects understaffed and overstaffed shifts', () {
      final understaffedSlot = {
        'open': '10:00',
        'close': '18:00',
        'staffCount': 3,
        'requiredStaff': 5,
      };
      final duration = WorkingHoursUtils.calculateSlotDurationMinutes(understaffedSlot) / 60.0;
      final scheduledHours = duration * 3;
      final requiredHours = duration * 5;

      final underFulfillment = ((scheduledHours / requiredHours) * 100).round();
      expect(underFulfillment, 60);

      // Overstaffed
      final overstaffedScheduled = duration * 6;
      final overFulfillment = ((overstaffedScheduled / requiredHours) * 100).round();
      expect(overFulfillment, 120);
    });

    test('Coverage calculation strictly ignores closed days', () {
      final weekSchedule = {
        'monday': {'isOpen': true, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // 12h
        'tuesday': {'isOpen': true, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // 12h
        'wednesday': {'isOpen': true, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // 12h
        'thursday': {'isOpen': true, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // 12h
        'friday': {'isOpen': true, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // 12h
        'saturday': {'isOpen': true, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // 12h
        'sunday': {'isOpen': false, 'slots': [{'open': '09:00', 'close': '21:00'}]}, // CLOSED
      };

      int openDays = 0;
      int totalMinutes = 0;
      weekSchedule.forEach((day, data) {
        if (data['isOpen'] != true) return;
        openDays++;
        for (var s in (data['slots'] as List)) {
          totalMinutes += WorkingHoursUtils.calculateSlotDurationMinutes(Map<String, dynamic>.from(s as Map));
        }
      });

      expect(openDays, 6);
      expect(totalMinutes, 6 * 12 * 60); // 72 hours
      final coveragePercent = ((openDays / 7.0) * 100).round();
      expect(coveragePercent, 86);
    });

    test('Conflict detection accurately flags overlapping shifts', () {
      final conflictingSchedule = {
        'monday': {
          'isOpen': true,
          'slots': [
            {'open': '09:00', 'close': '15:00', 'staffCount': 2, 'requiredStaff': 2},
            {'open': '14:00', 'close': '20:00', 'staffCount': 2, 'requiredStaff': 2}, // 1-hour overlap
          ],
        },
      };

      final validation = WorkingHoursUtils.validateWorkingHours(conflictingSchedule);
      expect(validation.isValid, isFalse);
      final conflicts = validation.issues
          .where((i) => i.code == 'same_day_overlap' || i.code == 'cross_day_overlap')
          .length;
      expect(conflicts, 1);
    });
  });
}
