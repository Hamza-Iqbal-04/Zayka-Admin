import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/DeliveryOrdersPanel.dart';
import 'package:mdd/services/pos/pos_direct_write_guard.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_order_settings_service.dart';
import 'package:mdd/services/print/printer_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PosOrderSettingsService.instance.resetForTest();
  });

  group('DineInServiceMode & PosOrderSettingsService', () {
    test('defaults safely to table_service with pager hidden', () {
      final service = PosOrderSettingsService.instance;
      expect(
        service.resolveDineInServiceMode('Abu_Sidra_Mall'),
        DineInServiceMode.tableService,
      );
      expect(service.isTableRequiredForDineIn('Abu_Sidra_Mall'), isTrue);
      expect(service.isCounterDineInAllowed('Abu_Sidra_Mall'), isFalse);
      expect(service.shouldShowFloorPlan('Abu_Sidra_Mall'), isTrue);
      expect(service.shouldShowPagerField('Abu_Sidra_Mall'), isFalse);
    });

    test('parses aliases and falls back safely on invalid values', () {
      expect(
        DineInServiceMode.parse('counter_service'),
        DineInServiceMode.counterService,
      );
      expect(
        DineInServiceMode.parse('Food Court'),
        DineInServiceMode.counterService,
      );
      expect(
        DineInServiceMode.parse('hybrid'),
        DineInServiceMode.hybrid,
      );
      expect(
        DineInServiceMode.parse('unknown_value'),
        DineInServiceMode.tableService,
      );
      expect(
        DineInServiceMode.parse(null, fallback: DineInServiceMode.hybrid),
        DineInServiceMode.hybrid,
      );
    });

    test('resolves branch overrides independently from global default', () {
      final service = PosOrderSettingsService.instance;
      service.applyConfigForTest({
        'posAutoAcceptEnabled': true,
        'posAutoAcceptSeconds': 30,
        'dineInServiceMode': 'table_service',
        'showPagerFieldInCounterMode': false,
        'branchOverrides': {
          'Abu_Sidra_Mall': {
            'dineInServiceMode': 'counter_service',
            'showPagerFieldInCounterMode': true,
          },
          'Cafe_Branch': {
            'dineInServiceMode': 'hybrid',
            'showPagerFieldInCounterMode': true,
          },
          'AutoAccept_Only_Branch': {
            'posAutoAcceptEnabled': false,
          },
        },
      });

      // Food court branch
      expect(
        service.resolveDineInServiceMode('Abu_Sidra_Mall'),
        DineInServiceMode.counterService,
      );
      expect(service.isTableRequiredForDineIn('Abu_Sidra_Mall'), isFalse);
      expect(service.isCounterDineInAllowed('Abu_Sidra_Mall'), isTrue);
      expect(service.shouldShowFloorPlan('Abu_Sidra_Mall'), isFalse);
      expect(service.shouldShowPagerField('Abu_Sidra_Mall'), isTrue);
      // Inherits auto-accept from global when omitted in override
      expect(service.resolveForBranch('Abu_Sidra_Mall').autoAcceptEnabled, isTrue);

      // Hybrid branch
      expect(
        service.resolveDineInServiceMode('Cafe_Branch'),
        DineInServiceMode.hybrid,
      );
      expect(service.isTableRequiredForDineIn('Cafe_Branch'), isFalse);
      expect(service.isCounterDineInAllowed('Cafe_Branch'), isTrue);
      expect(service.shouldShowFloorPlan('Cafe_Branch'), isTrue);
      expect(service.shouldShowPagerField('Cafe_Branch'), isTrue);

      // Partial override inherits global dine-in mode
      expect(
        service.resolveDineInServiceMode('AutoAccept_Only_Branch'),
        DineInServiceMode.tableService,
      );
      expect(service.isTableRequiredForDineIn('AutoAccept_Only_Branch'), isTrue);
      expect(service.shouldShowPagerField('AutoAccept_Only_Branch'), isFalse);
      expect(
        service.resolveForBranch('AutoAccept_Only_Branch').autoAcceptEnabled,
        isFalse,
      );
      expect(
        service.overriddenBranchIds,
        ['Abu_Sidra_Mall', 'AutoAccept_Only_Branch', 'Cafe_Branch'],
      );
    });

    test('resetForLogout clears overrides, sync status, and watching flag', () {
      final service = PosOrderSettingsService.instance;
      service.applyConfigForTest({
        'posAutoAcceptEnabled': false,
        'posAutoAcceptSeconds': 90,
        'dineInServiceMode': 'counter_service',
        'branchOverrides': {
          'Abu_Sidra_Mall': {
            'posAutoAcceptSeconds': 45,
          },
        },
      });
      expect(service.overriddenBranchIds, ['Abu_Sidra_Mall']);

      service.resetForLogout();

      expect(service.overriddenBranchIds, isEmpty);
      expect(service.isWatching, isFalse);
      expect(service.isSynced, isFalse);
      expect(service.lastSyncError, isNull);
      expect(
        service.resolveForBranch('Abu_Sidra_Mall').autoAcceptSeconds,
        PosAutoAcceptConfig.defaultSeconds,
      );
      expect(
        service.resolveDineInServiceMode('Abu_Sidra_Mall'),
        DineInServiceMode.tableService,
      );
    });

    test('PrinterConfigService workflow branch binding and logout reset work safely', () {
      final printer = PrinterConfigService.instance;
      printer.bindWorkflowBranch('Abu_Sidra_Mall');
      expect(printer.workflowBranchId, 'Abu_Sidra_Mall');
      printer.resetWorkflowSyncForLogout();
      expect(printer.workflowBranchId, isNull);
      expect(printer.isWorkflowSynced, isFalse);
      expect(printer.workflowLastSyncError, isNull);
    });

    test('partial override keeps fallback inheritance cleanly', () {
      final service = PosOrderSettingsService.instance;
      service.applyConfigForTest({
        'posAutoAcceptEnabled': true,
        'posAutoAcceptSeconds': 60,
        'dineInServiceMode': 'hybrid',
        'branchOverrides': {
          'Al_Khor': {
            'posAutoAcceptSeconds': 15,
          },
        },
      });
      expect(service.resolveForBranch('Al_Khor').autoAcceptSeconds, 15);
      expect(service.resolveDineInServiceMode('Al_Khor'), DineInServiceMode.hybrid);

      service.applyConfigForTest({
        'posAutoAcceptEnabled': true,
        'posAutoAcceptSeconds': 60,
        'dineInServiceMode': 'counter_service',
        'branchOverrides': {
          'Al_Khor': {
            'posAutoAcceptSeconds': 15,
          },
        },
      });
      expect(service.resolveForBranch('Al_Khor').autoAcceptSeconds, 15);
      expect(
        service.resolveDineInServiceMode('Al_Khor'),
        DineInServiceMode.counterService,
      );
    });
  });

  group('PosDirectWriteGuard table validation', () {
    final sampleItems = [
      {'name': 'Fried Rice', 'price': 18.0, 'quantity': 1},
    ];
    final actor = PosMutationActor(id: 'cashier_1', uid: 'uid_1', name: 'Asha');

    test('blocks table-less dine-in when dineInServiceMode is omitted or table', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'Al_Meera',
          operationId: 'op_table_missing',
          actor: actor,
          orderData: {
            'Order_type': 'dine_in',
            'items': sampleItems,
          },
        ),
        throwsStateError,
      );

      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'Al_Meera',
          operationId: 'op_table_explicit',
          actor: actor,
          orderData: {
            'Order_type': 'dine_in',
            'dineInServiceMode': 'table',
            'items': sampleItems,
          },
        ),
        throwsStateError,
      );
    });

    test('allows table-less dine-in when dineInServiceMode is counter', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'Abu_Sidra_Mall',
          operationId: 'op_counter_ok',
          actor: actor,
          orderData: {
            'Order_type': 'dine_in',
            'dineInServiceMode': 'counter',
            'pagerNumber': '12',
            'items': sampleItems,
          },
        ),
        returnsNormally,
      );
    });
  });

  group('PosOrderLifecycle counter dine-in parity', () {
    test('isCounterDineInOrder distinguishes counter, table, QR, and takeaway', () {
      expect(
        PosOrderLifecycle.isCounterDineInOrder({
          'Order_type': 'dine_in',
          'dineInServiceMode': 'counter',
        }),
        isTrue,
      );
      // Missing mode defaults conservatively to table_service (zero legacy regression)
      expect(
        PosOrderLifecycle.isCounterDineInOrder({
          'Order_type': 'dine_in',
          'source': 'pos',
        }),
        isFalse,
      );
      // Explicit table order remains table service even if table fields missing
      expect(
        PosOrderLifecycle.isCounterDineInOrder({
          'Order_type': 'dine_in',
          'dineInServiceMode': 'table',
        }),
        isFalse,
      );
      // Mid-shift mixed order with tableId stays table service
      expect(
        PosOrderLifecycle.isCounterDineInOrder({
          'Order_type': 'dine_in',
          'tableId': 'T5',
          'tableName': 'Table 5',
        }),
        isFalse,
      );
      // QR dine-in orders are never treated as counter dine-in even if tagged counter
      expect(
        PosOrderLifecycle.isCounterDineInOrder({
          'Order_type': 'dine_in',
          'source': 'qr',
          'dineInServiceMode': 'counter',
        }),
        isFalse,
      );
      // Takeaway is not dine-in
      expect(
        PosOrderLifecycle.isCounterDineInOrder({
          'Order_type': 'takeaway',
          'dineInServiceMode': 'counter',
        }),
        isFalse,
      );
    });

    test('shouldFinalizeOnPayment finalizes counter dine-in on prepared or served', () {
      final counterPrepared = {
        'Order_type': 'dine_in',
        'dineInServiceMode': 'counter',
        'status': 'prepared',
      };
      final tablePrepared = {
        'Order_type': 'dine_in',
        'dineInServiceMode': 'table',
        'tableId': 'T5',
        'status': 'prepared',
      };
      final tableServed = {
        ...tablePrepared,
        'status': 'served',
      };

      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment(counterPrepared, isFullyPaid: true),
        isTrue,
      );
      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment(counterPrepared, isFullyPaid: false),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment(tablePrepared, isFullyPaid: true),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment(tableServed, isFullyPaid: true),
        isTrue,
      );
    });

    test('shouldAutoCompleteOnKitchenUpdate handles prepaid counter vs table', () {
      final paidCounter = {
        'Order_type': 'dine_in',
        'dineInServiceMode': 'counter',
        'isPaid': true,
        'paymentStatus': 'paid',
      };
      final unpaidCounter = {
        'Order_type': 'dine_in',
        'dineInServiceMode': 'counter',
        'isPaid': false,
        'paymentStatus': 'unpaid',
      };
      final paidTable = {
        'Order_type': 'dine_in',
        'dineInServiceMode': 'table',
        'tableId': 'T5',
        'isPaid': true,
        'paymentStatus': 'paid',
      };

      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(paidCounter, 'collected'),
        isTrue,
      );
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(paidCounter, 'served'),
        isTrue,
      );
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(paidCounter, 'prepared'),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(unpaidCounter, 'collected'),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(paidTable, 'collected'),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(paidTable, 'served'),
        isTrue,
      );
    });

    test('isActiveDineInTableOccupant always returns false for counter dine-in', () {
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          {
            'Order_type': 'dine_in',
            'dineInServiceMode': 'counter',
            'status': 'preparing',
            'tableId': 'T5', // Even if stale data ever had one
          },
          tableId: 'T5',
        ),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          {
            'Order_type': 'dine_in',
            'dineInServiceMode': 'table',
            'status': 'preparing',
            'tableId': 'T5',
          },
          tableId: 'T5',
        ),
        isTrue,
      );
    });

    test('pagerNumberFromData trims, rejects blank, and clamps to 20 chars', () {
      expect(PosOrderLifecycle.pagerNumberFromData({'pagerNumber': '  12 '}), '12');
      expect(PosOrderLifecycle.pagerNumberFromData({'pagerNumber': '   '}), isNull);
      expect(PosOrderLifecycle.pagerNumberFromData({}), isNull);
      expect(
        PosOrderLifecycle.pagerNumberFromData({
          'pagerNumber': '1234567890123456789012345',
        }),
        '12345678901234567890',
      );
    });
  });

  group('displayablePosTableLabel counter dine-in guard', () {
    test('returns null for counter dine-in orders even with stale table label', () {
      expect(
        displayablePosTableLabel({
          'Order_type': 'dine_in',
          'dineInServiceMode': 'counter',
          'tableNumber': '5',
        }),
        isNull,
      );
    });
  });

  group('kdsPrimaryAction for food-court counter dine-in', () {
    test('blocks handoff when unpaid and shows HAND OVER TRAY when paid', () {
      final unpaidAction = PosOrderLifecycle.kdsPrimaryAction({
        'Order_type': 'dine_in',
        'dineInServiceMode': 'counter',
        'status': 'prepared',
        'isPaid': false,
        'paymentStatus': 'unpaid',
      });
      expect(unpaidAction?['label'], 'AWAITING PAYMENT');
      expect(unpaidAction?['nextStatus'], '');
      expect(unpaidAction?['state'], 'disabled');

      final paidAction = PosOrderLifecycle.kdsPrimaryAction({
        'Order_type': 'dine_in',
        'dineInServiceMode': 'counter',
        'status': 'prepared',
        'isPaid': true,
        'paymentStatus': 'paid',
      });
      expect(paidAction?['label'], 'HAND OVER TRAY');
      expect(paidAction?['nextStatus'], 'collected');
      expect(paidAction?['state'], 'success');

      final tableAction = PosOrderLifecycle.kdsPrimaryAction({
        'Order_type': 'dine_in',
        'dineInServiceMode': 'table',
        'tableId': 'T5',
        'status': 'prepared',
        'isPaid': false,
      });
      expect(tableAction?['label'], 'MARK SERVED');
      expect(tableAction?['nextStatus'], 'served');
    });
  });
}
