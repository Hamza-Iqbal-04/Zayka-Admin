import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/settings/rider_assignment_config_service.dart';
import 'package:mdd/utils/rider_status_utils.dart';

void main() {
  group('Delivery Order Lifecycle & Mid-Flight Payment', () {
    test('mid-flight payment does NOT finalize delivery order during active stages', () {
      const activeStages = [
        AppConstants.statusPending,
        AppConstants.statusPreparing,
        AppConstants.statusPrepared,
        AppConstants.statusNeedsAssignment,
        AppConstants.statusRiderAssigned,
        AppConstants.statusPickedUp,
      ];

      for (final stage in activeStages) {
        final orderData = {
          'orderType': AppConstants.orderTypeDelivery,
          'status': stage,
          'orderStatus': stage,
          'isPaid': true,
          'paymentStatus': PosOrderLifecycle.paymentPaid,
          'totalAmount': 25.0,
          'paidAmount': 25.0,
        };

        final shouldFinalize = PosOrderLifecycle.shouldFinalizeOnPayment(orderData);
        expect(
          shouldFinalize,
          isFalse,
          reason: 'Delivery order at stage "$stage" must NOT finalize on mid-flight payment.',
        );
      }
    });

    test('payment finalizes delivery order when doorstep delivered status is reached', () {
      final deliveredOrder = {
        'orderType': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusDelivered,
        'orderStatus': AppConstants.statusDelivered,
        'isPaid': true,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
        'totalAmount': 25.0,
        'paidAmount': 25.0,
      };

      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment(deliveredOrder),
        isTrue,
        reason: 'Delivered order must finalize when payment is captured.',
      );
    });

    test('isDeliveryPrepaid and isDeliveryCashOnDelivery correctly distinguish payment status', () {
      final unpaidCodOrder = {
        'orderType': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPreparing,
        'paymentStatus': PosOrderLifecycle.paymentUnpaid,
        'isPaid': false,
        'totalAmount': 30.0,
      };

      expect(PosOrderLifecycle.isDeliveryPrepaid(unpaidCodOrder), isFalse);
      expect(PosOrderLifecycle.isDeliveryCashOnDelivery(unpaidCodOrder), isTrue);

      final paidOnlineOrder = {
        'orderType': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPreparing,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
        'isPaid': true,
        'totalAmount': 30.0,
        'paidAmount': 30.0,
      };

      expect(PosOrderLifecycle.isDeliveryPrepaid(paidOnlineOrder), isTrue);
      expect(PosOrderLifecycle.isDeliveryCashOnDelivery(paidOnlineOrder), isFalse);
    });

    test('non-delivery orders follow their distinct finalization rules', () {
      // Takeaway: finalizes on payment when food is prepared
      final readyTakeaway = {
        'orderType': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusPrepared,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(readyTakeaway), isTrue);

      // Dine-in: finalizes on payment only after being served to table
      final preparingDineIn = {
        'orderType': AppConstants.orderTypeDineIn,
        'status': AppConstants.statusPreparing,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(preparingDineIn), isFalse);

      final servedDineIn = {
        'orderType': AppConstants.orderTypeDineIn,
        'status': AppConstants.statusServed,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(servedDineIn), isTrue);

      // Pickup: finalizes on payment when food is prepared
      final readyPickup = {
        'orderType': AppConstants.orderTypePickup,
        'status': AppConstants.statusPrepared,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(readyPickup), isTrue);
    });
  });

  group('Rider Document State & Lock/Unlock Verification', () {
    test('available online rider can receive orders', () {
      final availableRider = {
        'name': 'Ahmed Rider',
        'status': 'online',
        'driverStatus': 'online',
        'isAvailable': true,
        'isActive': true,
        'assignedOrderId': '',
      };

      expect(RiderStatusUtils.canReceiveOrders(availableRider), isTrue);
      expect(RiderStatusUtils.isBusy(availableRider), isFalse);
      expect(RiderStatusUtils.label(availableRider), 'Available');
    });

    test('rider on delivery or with assigned order is busy and cannot receive orders', () {
      final busyRiderWithOrder = {
        'name': 'John Rider',
        'status': 'online',
        'driverStatus': 'online',
        'isAvailable': false,
        'isActive': true,
        'assignedOrderId': 'order_abc_123',
      };

      expect(RiderStatusUtils.canReceiveOrders(busyRiderWithOrder), isFalse);
      expect(RiderStatusUtils.isBusy(busyRiderWithOrder), isTrue);
      expect(RiderStatusUtils.label(busyRiderWithOrder), 'Assigned');

      final riderOnDelivery = {
        'name': 'John Rider',
        'status': 'on_delivery',
        'driverStatus': 'on_delivery',
        'isAvailable': false,
        'isActive': true,
        'assignedOrderId': 'order_abc_123',
      };

      expect(RiderStatusUtils.canReceiveOrders(riderOnDelivery), isFalse);
      expect(RiderStatusUtils.isBusy(riderOnDelivery), isTrue);
      expect(RiderStatusUtils.label(riderOnDelivery), 'On Delivery');
    });

    test('released rider after delivery or cancellation becomes available again', () {
      // Simulating the standardized release document written on doorstep completion or cancellation
      final releasedRiderDoc = {
        'status': 'online',
        'driverStatus': 'online',
        'isAvailable': true,
        'isActive': true,
        'assignedOrderId': '',
        'currentOrderId': null,
        'currentOfferOrderId': null,
      };

      expect(RiderStatusUtils.canReceiveOrders(releasedRiderDoc), isTrue);
      expect(RiderStatusUtils.isBusy(releasedRiderDoc), isFalse);
      expect(RiderStatusUtils.label(releasedRiderDoc), 'Available');
    });

    test('offline rider is identified correctly', () {
      final offlineRider = {
        'status': 'offline',
        'isAvailable': false,
        'isActive': true,
        'assignedOrderId': '',
      };

      expect(RiderStatusUtils.canReceiveOrders(offlineRider), isFalse);
      expect(RiderStatusUtils.label(offlineRider), 'Offline');
    });
  });

  group('RiderAssignmentConfig & Settings Hierarchy', () {
    test('defaultConfig provides safe fallbacks', () {
      final config = RiderAssignmentConfig.defaultConfig();
      expect(config.maxTriedRiders, 5);
      expect(config.assignmentTimeoutSeconds, 45);
      expect(config.autoAssignEnabled, isTrue);
      expect(config.triggerPoint, 'on_accept');
      expect(config.fallbackToManual, isTrue);
      expect(config.useRafeeqPrimary, isFalse);
    });

    test('fromJson handles snake_case and camelCase field variations', () {
      final config = RiderAssignmentConfig.fromJson({
        'max_tried_riders': 8,
        'assignment_timeout_seconds': 45,
        'auto_assign_enabled': false,
        'trigger_point': 'on_prepared',
        'fallback_to_manual': true,
        'use_rafeeq_primary': true,
      });

      expect(config.maxTriedRiders, 8);
      expect(config.assignmentTimeoutSeconds, 45);
      expect(config.autoAssignEnabled, isFalse);
      expect(config.triggerPoint, 'on_prepared');
      expect(config.useRafeeqPrimary, isTrue);
    });

    test('toJson outputs complete settings payload', () {
      final config = RiderAssignmentConfig(
        maxTriedRiders: 4,
        assignmentTimeoutSeconds: 25,
        useRafeeqPrimary: false,
        autoAssignEnabled: true,
        triggerPoint: 'on_accept',
      );

      final json = config.toJson(branchId: 'branch_salmiya');
      expect(json['branchId'], 'branch_salmiya');
      expect(json['maxTriedRiders'], 4);
      expect(json['assignmentTimeoutSeconds'], 25);
      expect(json['autoAssignEnabled'], isTrue);
      expect(json['triggerPoint'], 'on_accept');
    });
  });
}
