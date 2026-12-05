import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/RestaurantStatusService.dart';

void main() {
  group('RestaurantStatusService.buildStatusUpdateData', () {
    test('opening during active schedule is not a manual override', () {
      final updateData =
          RestaurantStatusService.buildStatusUpdateData(true, true);
      expect(updateData['isOpen'], isTrue);
      expect(updateData['manuallyOpened'], isFalse);
      expect(updateData['manuallyClosed'], isFalse);
    });

    test('closing during active schedule creates a manual override', () {
      final updateData =
          RestaurantStatusService.buildStatusUpdateData(false, true);
      expect(updateData['isOpen'], isFalse);
      expect(updateData['manuallyOpened'], isFalse);
      expect(updateData['manuallyClosed'], isTrue);
    });

    test('opening during off-hours creates a manual override', () {
      final updateData =
          RestaurantStatusService.buildStatusUpdateData(true, false);
      expect(updateData['isOpen'], isTrue);
      expect(updateData['manuallyOpened'], isTrue);
      expect(updateData['manuallyClosed'], isFalse);
    });

    test('closing during off-hours clears manual overrides', () {
      final updateData =
          RestaurantStatusService.buildStatusUpdateData(false, false);
      expect(updateData['isOpen'], isFalse);
      expect(updateData['manuallyOpened'], isFalse);
      expect(updateData['manuallyClosed'], isFalse);
    });
  });

  group('RestaurantStatusService.displayError', () {
    test('formats known function failure reasons gracefully', () {
      final error = FirebaseFunctionsException(
        message: 'Internal error',
        code: 'failed-precondition',
        details: {'reason': 'timing_management_disabled'},
      );
      expect(
        RestaurantStatusService.displayError(error),
        'Timing Management is not enabled for this tier.',
      );
    });

    test('masks raw JavaScript ReferenceError from end-user display', () {
      final error = FirebaseFunctionsException(
        message: 'nextStatusTransitionAt is not defined',
        code: 'internal',
      );
      expect(
        RestaurantStatusService.displayError(error),
        'Branch status could not be updated. Please retry.',
      );
    });

    test('formats network errors cleanly', () {
      final error = Exception('network request failed or unavailable');
      expect(
        RestaurantStatusService.displayError(error),
        'Network is unavailable. Reconnect and try again.',
      );
    });
  });
}
