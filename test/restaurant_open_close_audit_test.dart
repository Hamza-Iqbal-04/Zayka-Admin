import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/RestaurantStatusService.dart';
import 'package:mdd/Widgets/timings/working_hours_utils.dart';

void main() {
  group('RestaurantStatusService holiday & boundary alignment', () {
    final dailySchedule = {
      'monday': {
        'isOpen': true,
        'slots': [
          {'open': '09:00', 'close': '22:00'},
        ],
      },
      'tuesday': {
        'isOpen': true,
        'slots': [
          {'open': '09:00', 'close': '22:00'},
        ],
      },
    };

    test('exact opening minute is open and exact closing minute is closed', () {
      // 2026-04-06 is a Monday (Asia/Qatar = UTC+3)
      final atOpenUtc = DateTime.utc(2026, 4, 6, 6, 0); // 09:00 Doha
      final atCloseUtc = DateTime.utc(2026, 4, 6, 19, 0); // 22:00 Doha

      expect(
        RestaurantStatusService.checkDayScheduleStatic(
          workingHours: dailySchedule,
          targetTime: atOpenUtc,
          timeZoneName: 'Asia/Qatar',
        ),
        isTrue,
      );
      expect(
        RestaurantStatusService.checkDayScheduleStatic(
          workingHours: dailySchedule,
          targetTime: atCloseUtc,
          timeZoneName: 'Asia/Qatar',
        ),
        isFalse,
      );
    });

    test('holidayClosures supports date field written by RestaurantTimingScreenLarge', () {
      final middayUtc = DateTime.utc(2026, 4, 6, 9, 0); // 12:00 Doha (Monday)
      expect(
        RestaurantStatusService.checkDayScheduleStatic(
          workingHours: dailySchedule,
          targetTime: middayUtc,
          timeZoneName: 'Asia/Qatar',
          holidayClosures: [
            {
              'name': 'National Holiday',
              'date': '2026-04-06T00:00:00.000+03:00',
              'type': 'Fully Closed',
            },
          ],
        ),
        isFalse,
      );
    });

    test('Short Hours holiday overrides regular schedule slots', () {
      final at11DohaUtc = DateTime.utc(2026, 4, 6, 8, 0); // 11:00 Doha
      final at16DohaUtc = DateTime.utc(2026, 4, 6, 13, 0); // 16:00 Doha
      final holidays = [
        {
          'name': 'Ramadan Short Hours',
          'date': '2026-04-06T00:00:00.000+03:00',
          'type': 'Short Hours',
          'slots': [
            {'open': '10:00', 'close': '14:00'},
          ],
        },
      ];

      expect(
        RestaurantStatusService.checkDayScheduleStatic(
          workingHours: dailySchedule,
          targetTime: at11DohaUtc,
          timeZoneName: 'Asia/Qatar',
          holidayClosures: holidays,
        ),
        isTrue,
      );
      expect(
        RestaurantStatusService.checkDayScheduleStatic(
          workingHours: dailySchedule,
          targetTime: at16DohaUtc,
          timeZoneName: 'Asia/Qatar',
          holidayClosures: holidays,
        ),
        isFalse,
      );
    });

    test('Special Event open all day opens a closed weekday', () {
      // 2026-04-08 is a Wednesday (not in dailySchedule -> normally closed)
      final wednesdayUtc = DateTime.utc(2026, 4, 8, 12, 0);
      expect(
        RestaurantStatusService.checkDayScheduleStatic(
          workingHours: dailySchedule,
          targetTime: wednesdayUtc,
          timeZoneName: 'Asia/Qatar',
          holidayClosures: [
            {
              'name': 'Private Gala',
              'date': '2026-04-08T00:00:00.000+03:00',
              'type': 'Special Event',
              'isOpenAllDay': true,
              'forceOpen': true,
            },
          ],
        ),
        isTrue,
      );
    });
  });

  group('WorkingHoursUtils zero-duration guard', () {
    test('rejects identical open and close time unless is24Hours is true', () {
      final invalid = WorkingHoursUtils.validateWorkingHours({
        'monday': {
          'isOpen': true,
          'slots': [
            {'open': '09:00', 'close': '09:00'},
          ],
        },
      });
      expect(invalid.isValid, isFalse);
      expect(
        invalid.issues.any((i) => i.code == 'zero_duration_slot'),
        isTrue,
      );

      final explicit24h = WorkingHoursUtils.validateWorkingHours({
        'monday': {
          'isOpen': true,
          'slots': [
            {'open': '00:00', 'close': '00:00', 'is24Hours': true},
          ],
        },
      });
      expect(
        explicit24h.issues.any((i) => i.code == 'zero_duration_slot'),
        isFalse,
      );
    });
  });

  group('Opening/closing static safety guardrails', () {
    test('client & backend retain critical sync and gate protections', () {
      final statusSvc =
          File('lib/Widgets/RestaurantStatusService.dart').readAsStringSync();
      final mainScreen =
          File('lib/Screens/core/MainScreen.dart').readAsStringSync();
      final branchLarge =
          File('lib/Screens/large/BranchManagementScreenLarge.dart')
              .readAsStringSync();
      final functionsIndex = File('functions/index.js').readAsStringSync();
      final recovered =
          File('functions/recoveredFunctions.js').readAsStringSync();

      expect(statusSvc, contains('_shouldAllowDirectFallback'));
      expect(statusSvc, contains("error.code == 'unimplemented'"));
      expect(statusSvc, contains('_nextStatusTransitionOpen != true'));
      expect(statusSvc, contains('onError: (Object error)'));
      expect(mainScreen, contains('_openTimingSettingsScreen'));
      expect(mainScreen, contains('RestaurantTimingScreenLarge'));
      expect(branchLarge, contains('checkBranchScheduleStatus(id)'));
      expect(branchLarge, contains('actorName: actorName'));
      expect(functionsIndex, contains("where('nextStatusTransitionAt', '==', null)"));
      expect(recovered, contains('effectiveNowChanged'));
    });
  });
}
