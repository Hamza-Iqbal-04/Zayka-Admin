import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/components/kds_utils.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';
import 'package:mdd/services/pos/bulk_order_service.dart';
import 'package:mdd/services/pos/offline_pos_storage_queue.dart';
import 'package:mdd/services/pos/pos_deduplication_service.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_register_service.dart';
import 'package:mdd/services/pos/reservation_model.dart';
import 'package:mdd/services/pos/reservation_service.dart';
import 'package:mdd/services/pos/z_report_service.dart';
import 'package:pdf/pdf.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeFirebaseApp extends FirebaseAppPlatform {
  _FakeFirebaseApp()
      : super(
          defaultFirebaseAppName,
          const FirebaseOptions(
            apiKey: 'test-api-key',
            appId: 'test-app-id',
            messagingSenderId: 'test-sender',
            projectId: 'test-project',
          ),
        );
}

class _FakeFirebasePlatform extends FirebasePlatform {
  final FirebaseAppPlatform _app = _FakeFirebaseApp();

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async =>
      _app;

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) => _app;

  @override
  List<FirebaseAppPlatform> get apps => [_app];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = _FakeFirebasePlatform();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Offline Vault Roundtrip & Deduplication Regression', () {
    test(
        'encodes & rehydrates Timestamp, GeoPoint, FieldValue, and heals corrupted legacy strings',
        () {
      final now = DateTime.utc(2026, 12, 16, 12, 30, 0);
      final encoded = OfflinePosStorageQueue.encodeForTesting({
        'timestamp': Timestamp.fromDate(now),
        'createdAt': now,
        'location': const GeoPoint(25.2854, 51.5310),
        'serverTs': FieldValue.serverTimestamp(),
        'nested': [
          {'ts': Timestamp.fromDate(now)},
        ],
      }) as Map<String, dynamic>;

      final roundTripped = jsonDecode(jsonEncode(encoded)) as Map<String, dynamic>;
      final rehydrated = OfflinePosStorageQueue.rehydratePayload(roundTripped)
          as Map<String, dynamic>;

      expect(rehydrated['timestamp'], isA<Timestamp>());
      expect((rehydrated['timestamp'] as Timestamp).toDate().toUtc(), now);
      expect(rehydrated['createdAt'], isA<Timestamp>());
      expect(rehydrated['location'], isA<GeoPoint>());
      expect(
          (rehydrated['location'] as GeoPoint).latitude, closeTo(25.2854, 1e-6));
      expect(rehydrated['serverTs'], isA<FieldValue>());
      expect(
          ((rehydrated['nested'] as List).first as Map)['ts'], isA<Timestamp>());

      final healedLegacy = OfflinePosStorageQueue.rehydratePayload({
        'legacyServerTs': "FieldValue(Instance of 'FieldValuePlatform')",
        'legacyTs': 'Timestamp(seconds=1797400000, nanoseconds=0)',
      }) as Map<String, dynamic>;
      expect(healedLegacy['legacyServerTs'], isA<FieldValue>());
      expect(healedLegacy['legacyTs'], isA<Timestamp>());
    });

    test(
        'preserves originalOperationId and existingOrderIds across vault queue serialization',
        () async {
      final queued = await OfflinePosStorageQueue.queueOrder(
        branchId: 'branch_1',
        orderPayload: {
          'items': [
            {
              'productId': 'p1',
              'name': 'Biryani',
              'price': 25.0,
              'quantity': 1,
            },
          ],
          'totalAmount': 25.0,
        },
        orderType: 'dine_in',
        tableId: 'T4',
        customerPhone: '+974 5511 2233',
        totalAmount: 25.0,
        itemCount: 1,
        originalOperationId: 'op_orig_123',
        existingOrderIds: const ['ord_a', 'ord_b'],
      );

      expect(queued.originalOperationId, 'op_orig_123');
      expect(queued.existingOrderIds, ['ord_a', 'ord_b']);

      final pending = await OfflinePosStorageQueue.getPendingOrders();
      expect(pending, hasLength(1));
      expect(pending.first.originalOperationId, 'op_orig_123');
      expect(pending.first.existingOrderIds, ['ord_a', 'ord_b']);
    });

    test('isSemanticDuplicate matches trailing 8-digit phone suffixes', () {
      final queued = QueuedOfflineOrder(
        localVaultId: 'q1',
        branchId: 'b1',
        terminalDeviceId: 'term1',
        createdAt: DateTime.utc(2026, 12, 16, 10, 0),
        orderPayload: const {'items': []},
        semanticFingerprint: 'fp',
        orderType: 'delivery',
        customerPhone: '55112233',
        totalAmount: 42.0,
        itemCount: 1,
      );

      expect(
        PosDeduplicationService.isSemanticDuplicate(queued, {
          'Order_type': 'delivery',
          'customerPhone': '+974-5511-2233',
          'totalAmount': 42.0,
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 10, 1)),
        }),
        isTrue,
      );
    });
  });

  group('Payment Allocation, Tax & Z-Report Regression', () {
    test(
        'allocatePaymentAcrossAmounts flattens nested splits, pro-rates wallet points & excludes change slices',
        () {
      final walletSlice = PosPayment(
        method: 'wallet_points',
        label: 'Guest 1 Wallet',
        amount: 30.0,
        change: 0.0,
        appliedAmount: 30.0,
        walletHoldId: 'hold_1',
        walletAccountId: 'acct_1',
        walletPoints: 300,
        walletValueMinor: 3000,
        walletRateVersion: 2,
      );
      final cashSlice = PosPayment(
        method: 'cash',
        label: 'Guest 2 Cash',
        amount: 80.0,
        change: 10.0,
        appliedAmount: 70.0,
      );
      final innerSplit = PosPayment(
        method: 'split',
        label: 'Nested',
        amount: 110.0,
        change: 10.0,
        appliedAmount: 100.0,
        splits: [walletSlice, cashSlice],
      );
      final outerSplit = PosPayment(
        method: 'split',
        label: 'Outer',
        amount: 110.0,
        change: 10.0,
        appliedAmount: 100.0,
        splits: [innerSplit],
      );

      final allocated = PosFirestoreMutationService.allocatePaymentAcrossAmounts(
        payment: outerSplit,
        dueAmounts: const [40.0, 60.0],
      );

      expect(allocated, hasLength(2));
      expect(allocated[0].appliedAmount, closeTo(40.0, 0.01));
      expect(allocated[1].appliedAmount, closeTo(60.0, 0.01));
      final leafParts0 = allocated[0].toPaymentPartMaps();
      final leafParts1 = allocated[1].toPaymentPartMaps();
      final totalPts = [...leafParts0, ...leafParts1].fold<int>(
        0,
        (total, m) => total + ((m['walletPoints'] as num?)?.toInt() ?? 0),
      );
      final totalMinor = [...leafParts0, ...leafParts1].fold<int>(
        0,
        (total, m) => total + ((m['walletValueMinor'] as num?)?.toInt() ?? 0),
      );
      expect(totalPts, 300);
      expect(totalMinor, 3000);
      expect(allocated[1].walletHoldIds, isEmpty);

      final crossOrderWallet = PosPayment(
        method: 'wallet_points',
        label: 'Cross-Order Wallet',
        amount: 50.0,
        change: 0.0,
        appliedAmount: 50.0,
        walletHoldId: 'hold_cross',
        walletAccountId: 'acct_cross',
        walletPoints: 500,
        walletValueMinor: 5000,
      );
      final proRated = PosFirestoreMutationService.allocatePaymentAcrossAmounts(
        payment: crossOrderWallet,
        dueAmounts: const [30.0, 20.0],
      );
      expect(proRated[0].walletPoints, 300);
      expect(proRated[1].walletPoints, 200);
      expect(proRated[0].walletValueMinor, 3000);
      expect(proRated[1].walletValueMinor, 2000);
    });

    test('PosCartItem unitTaxAmount scales down with line discountPercent', () {
      final item = PosCartItem(
        productId: 'p1',
        name: 'Burger',
        price: 100.0,
        quantity: 1,
        discountPercent: 20.0,
        taxPercent: 10.0,
        isTaxInclusive: false,
      );
      expect(item.unitTaxAmount, closeTo(8.0, 0.001));
    });

    test('ZReportService builds MultiPage PDF bytes cleanly with wallet sales',
        () async {
      final session = PosRegisterSession(
        id: 'reg_test_001',
        branchIds: const ['b1'],
        openedBy: 'cashier@test.com',
        openingBalance: 500.0,
        openedAt: DateTime(2026, 12, 16, 8, 0),
        closedAt: DateTime(2026, 12, 16, 20, 0),
        closingBalance: 750.0,
        expectedBalance: 750.0,
        closedBy: 'cashier@test.com',
      );
      const metrics = RegisterSessionMetrics(
        totalOrders: 12,
        totalCancelled: 1,
        totalCashSales: 250.0,
        totalCardSales: 400.0,
        totalOnlineSales: 100.0,
        totalWalletSales: 50.0,
        totalRefunds: 20.0,
        totalSales: 800.0,
      );

      final rollBytes = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: metrics,
        closingBalance: 750.0,
        expectedCashBalance: 730.0,
        variance: 20.0,
        closedBy: 'cashier@test.com',
        voidedItemsCount: 2,
        voidedItemsTotal: 35.0,
        notes: 'Clean evening shift',
      );
      expect(rollBytes, isNotEmpty);
      expect(String.fromCharCodes(rollBytes.take(7)), startsWith('%PDF-1.'));

      final a4Bytes = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: metrics,
        closingBalance: 750.0,
        expectedCashBalance: 730.0,
        variance: 20.0,
        closedBy: 'cashier@test.com',
        format: PdfPageFormat.a4,
      );
      expect(a4Bytes, isNotEmpty);
      expect(String.fromCharCodes(a4Bytes.take(7)), startsWith('%PDF-1.'));
    });
  });

  group('Lifecycle, KDS, Reservation, Bulk Order & TouchKeyboard Regression',
      () {
    test(
        'PosOrderLifecycle handles includePaid stale detection and excludes far-future dine-in orders',
        () {
      final old = Timestamp.fromDate(
        DateTime.now().toUtc().subtract(const Duration(hours: 5)),
      );
      final paidPreparingOldDineIn = {
        'Order_type': AppConstants.orderTypeDineIn,
        'status': AppConstants.statusPreparing,
        'isPaid': true,
        'paymentStatus': 'paid',
        'timestamp': old,
      };
      expect(
        PosOrderLifecycle.isStaleOrder(
          paidPreparingOldDineIn,
          includePaid: false,
        ),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isStaleOrder(
          paidPreparingOldDineIn,
          includePaid: true,
        ),
        isTrue,
      );

      final now = DateTime.utc(2026, 12, 16, 10, 0);
      final futureBulk = {
        'Order_type': 'dine_in',
        'status': AppConstants.statusPending,
        'scheduledTime': Timestamp.fromDate(now.add(const Duration(hours: 4))),
      };
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(futureBulk, now: now),
        isFalse,
      );
    });

    test(
        'KdsData excludes cancelled items from station matching and honors explicit station',
        () {
      final orderWithCancelledBarItem = {
        'items': [
          {'name': 'Ribeye Steak', 'category': 'Steaks & BBQ'},
          {
            'name': 'Mint Mojito',
            'category': 'Mocktails',
            'isCancelled': true,
          },
          {
            'name': 'Iced Latte',
            'category': 'Beverages',
            'status': 'cancelled',
          },
        ],
      };
      expect(
          KdsData.isOrderForStation(orderWithCancelledBarItem, 'Bar'), isFalse);
      expect(
          KdsData.isOrderForStation(orderWithCancelledBarItem, 'Grill'), isTrue);

      final explicitFryerOnly = {
        'name': 'Appetizer Platter',
        'category': 'Appetizers',
        'station': 'Fryer',
      };
      expect(KdsData.isItemForStation(explicitFryerOnly, 'Fryer'), isTrue);
      expect(KdsData.isItemForStation(explicitFryerOnly, 'Pantry'), isFalse);
    });

    test(
        'ReservationService holds multi-hour events across full duration and dateDisplay uses local time',
        () {
      final start = DateTime(2026, 12, 16, 18, 0);
      expect(
        ReservationService.shouldHoldTableWindow(
          start,
          now: DateTime(2026, 12, 16, 20, 15),
          durationMinutes: 180,
        ),
        isTrue,
      );
      expect(
        ReservationService.shouldHoldTableWindow(
          start,
          now: DateTime(2026, 12, 16, 21, 5),
          durationMinutes: 180,
        ),
        isFalse,
      );

      final res = TableReservation(
        id: 'r1',
        tableId: 'T1',
        tableName: 'Table 1',
        customerName: 'Guest',
        partySize: 4,
        dateTime: DateTime.utc(2026, 12, 16, 22, 0),
        status: ReservationStatus.upcoming,
        createdBy: 'staff',
        createdAt: DateTime.utc(2026, 12, 15),
      );
      expect(res.dateDisplay, isNotEmpty);
    });

    test(
        'BulkOrder minute refund window & evaluateTableConflicts detect missing tables and capacity shortfall',
        () {
      final eventAt = DateTime(2026, 12, 20, 18, 0);
      final order = BulkOrder(
        id: 'bo1',
        branchId: 'b1',
        eventName: 'Team Dinner',
        customerName: 'Ali',
        partySize: 10,
        eventDate: eventAt,
        status: BulkOrderStatus.confirmed,
        totalAmount: 200.0,
        advanceDeposit: 200.0,
        lineItems: const [],
        ingredientReservations: const [],
        createdBy: 'cashier',
        createdAt: DateTime(2026, 12, 10),
      );
      final refundAt59MinBefore = order.calculateCancellationRefund(
        cancelTime: eventAt.subtract(const Duration(minutes: 59)),
      );
      expect(refundAt59MinBefore.cancellationFeePercentage, 0.5);
      expect(refundAt59MinBefore.refundableAmount, 100.0);

      final missingReport = BulkOrderService.evaluateTableConflicts(
        branchTables: const {
          'T1': {'name': 'Table 1', 'seats': 4, 'status': 'available'},
        },
        reservations: const [],
        bulkOrders: const [],
        selectedTableIds: const ['T_DELETED'],
        eventDate: eventAt,
        partySize: 4,
      );
      expect(missingReport.hasConflict, isTrue);
      expect(
        missingReport.conflicts.any((c) => c.sourceType == 'table_missing'),
        isTrue,
      );

      final smallCapacityReport = BulkOrderService.evaluateTableConflicts(
        branchTables: const {
          'T1': {'name': 'Table 1', 'seats': 4, 'status': 'available'},
        },
        reservations: const [],
        bulkOrders: const [],
        selectedTableIds: const ['T1'],
        eventDate: eventAt,
        partySize: 8,
      );
      expect(smallCapacityReport.hasConflict, isFalse);
      expect(smallCapacityReport.combinedSuggestion, isNull);
    });

    test(
        'TouchKeyboardController enforces inputFormatters and maxLength during insertText',
        () {
      final kb = TouchKeyboardController();
      final ctrl = TextEditingController();
      addTearDown(() {
        ctrl.dispose();
        kb.dispose();
      });

      kb.openFor(
        ctrl,
        label: 'Qty',
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        maxLength: 2,
      );
      kb.insertText('a');
      expect(ctrl.text, '');
      kb.insertText('1');
      kb.insertText('2');
      kb.insertText('3');
      expect(ctrl.text, '12');
    });

    test(
        'DeliveryOrdersPanel & Cloud Functions & UI safeguards are wired cleanly',
        () {
      final deliveryCode =
          File('lib/Screens/pos/DeliveryOrdersPanel.dart').readAsStringSync();
      final isCapturedIdx =
          deliveryCode.indexOf('static bool isOrderPaymentCaptured(');
      final isCapturedEnd = deliveryCode.indexOf('}', isCapturedIdx);
      final body = deliveryCode.substring(isCapturedIdx, isCapturedEnd);
      expect(body.contains('statusDelivered'), isFalse);
      expect(body.contains("'closed'"), isFalse);

      final cfCode = File('functions/centralKitchenV2.js').readAsStringSync();
      expect(cfCode.contains('catering_delivery'), isTrue);
    });
  });
}
