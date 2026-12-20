import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/main.dart';
import 'package:mdd/Screens/pos/pos_payment_dialog.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/core/critical_modal_service.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';
import 'package:mdd/services/pos/offline_pos_storage_queue.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_register_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/services/pos/reservation_model.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestAppFeatureService extends ChangeNotifier implements AppFeatureService {
  @override
  Map<String, bool> get operationalModules => const {
        'pos': true,
        'split_billing': true,
        'wallet_loyalty': true,
      };

  @override
  bool isEnabled(String featureKey) => true;

  @override
  bool isSubFeatureEnabled(String parentKey, String childKey) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestBranchFilterService extends BranchFilterService {
  _TestBranchFilterService() : super();
}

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

  group('PosRegisterService Web Error & Cash Audit', () {
    test('displayError translates Web converted-Future and permission errors clearly', () {
      expect(
        PosRegisterService.displayError(
          Exception('Dart exception thrown from converted Future'),
        ),
        contains('connection or permission sync issue'),
      );
      expect(
        PosRegisterService.displayError(
          StateError('Register is already open for this branch.'),
        ),
        'Register is already open for this branch.',
      );
      expect(
        PosRegisterService.displayError(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
            message: 'Missing or insufficient permissions.',
          ),
        ),
        contains('Permission denied'),
      );
    });

    test('PosRegisterSession.fromFirestore falls back cleanly from branchId to branchIds', () {
      final session = PosRegisterSession.fromFirestore(
        PosOptimisticDocumentSnapshot('reg_legacy_1', {
          'branchId': 'b_legacy',
          'openedBy': 'cashier@test.com',
          'openedAt': Timestamp.fromDate(DateTime(2026, 12, 15, 8, 0)),
          'openingBalance': 250.0,
          'status': 'open',
        }),
      );
      expect(session.branchIds, ['b_legacy']);
      expect(session.openingBalance, 250.0);
      expect(session.isOpen, isTrue);
    });
  });

  group('PosOrderLifecycle Partial Payments & Finalization', () {
    test('outstandingAmount subtracts paidAmount or payments array sum accurately', () {
      final partialOrder = <String, dynamic>{
        'totalAmount': 120.0,
        'paidAmount': 45.0,
        'paymentStatus': 'partial',
        'isPaid': false,
      };
      expect(PosOrderLifecycle.outstandingAmount(partialOrder), 75.0);

      final splitPaymentsFallbackOrder = <String, dynamic>{
        'totalAmount': 90.0,
        'payments': [
          {'method': 'cash', 'appliedAmount': 30.0},
          {'method': 'card', 'appliedAmount': 20.0},
        ],
        'paymentStatus': 'partial',
        'isPaid': false,
      };
      expect(PosOrderLifecycle.paidAmountFromData(splitPaymentsFallbackOrder), 50.0);
      expect(PosOrderLifecycle.outstandingAmount(splitPaymentsFallbackOrder), 40.0);
    });

    test('shouldFinalizeOnPayment handles served takeaway/pickup while keeping preparing open', () {
      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment({
          'Order_type': 'takeaway',
          'status': 'served',
        }),
        isTrue,
      );
      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment({
          'Order_type': 'takeaway',
          'status': 'preparing',
        }),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldFinalizeOnPayment({
          'Order_type': 'dine_in',
          'status': 'served',
        }),
        isTrue,
      );
    });

    test('isStaleOrder ignores orders that already have payment captured', () {
      expect(
        PosOrderLifecycle.isStaleOrder({
          'status': 'preparing',
          'isPaid': true,
          'paymentStatus': 'paid',
          'timestamp': Timestamp.fromDate(
            DateTime.now().subtract(const Duration(days: 2)),
          ),
        }),
        isFalse,
      );
    });
  });

  group('PosService Discount/Tax Scaling & Session Hygiene', () {
    test('total scales exclusive tax proportionally when orderDiscount is applied', () {
      final pos = PosService();
      addTearDown(pos.dispose);

      pos.addItem(
        PosCartItem(
          productId: 'p1',
          name: 'Burger',
          price: 100.0,
          quantity: 1,
          taxPercent: 10.0,
          isTaxInclusive: false,
        ),
      );
      // Pre-discount: subtotal = 100, tax = 10 -> total = 110
      expect(pos.total, 110.0);

      // 20% order discount: discounted net = 80, scaled exclusive tax = 8 -> total = 88
      pos.setOrderDiscount(20.0);
      expect(pos.discountAmount, 20.0);
      expect(pos.total, 88.0);
    });

    test('reset clears orderType, registerSessionId, selectedReservationId, and optimistic tables', () {
      final pos = PosService();
      addTearDown(pos.dispose);

      pos.setOrderType(PosOrderType.delivery);
      pos.setRegisterSessionId('reg_1');
      pos.setSelectedReservationId('res_1');
      pos.setOptimisticTableStatus('t1', 'dirty');

      pos.reset();

      expect(pos.orderType, PosOrderType.dineIn);
      expect(pos.registerSessionId, isNull);
      expect(pos.selectedReservationId, isNull);
      expect(pos.getOptimisticTableStatus('t1'), isNull);
    });
  });

  group('OfflinePosStorageQueue Normalization & Status Filtering', () {
    test('semantic fingerprint normalizes int and double quantities identically', () {
      final fpInt = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_a',
        tableId: 'T1',
        customerPhone: '55123456',
        items: [
          {'productId': 'item_1', 'quantity': 2},
        ],
        totalAmount: 50.0,
      );
      final fpDouble = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_a',
        tableId: 'T1',
        customerPhone: '55123456',
        items: [
          {'productId': 'item_1', 'quantity': 2.0},
        ],
        totalAmount: 50.0,
      );
      expect(fpInt, equals(fpDouble));
    });

    test('concurrent queueOrder writes preserve all queued orders cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      await OfflinePosStorageQueue.clearVault();

      await Future.wait([
        OfflinePosStorageQueue.queueOrder(
          branchId: 'b1',
          orderPayload: {'items': []},
          orderType: 'takeaway',
          totalAmount: 10.0,
          itemCount: 1,
        ),
        OfflinePosStorageQueue.queueOrder(
          branchId: 'b1',
          orderPayload: {'items': []},
          orderType: 'takeaway',
          totalAmount: 20.0,
          itemCount: 2,
        ),
        OfflinePosStorageQueue.queueOrder(
          branchId: 'b1',
          orderPayload: {'items': []},
          orderType: 'takeaway',
          totalAmount: 30.0,
          itemCount: 3,
        ),
      ]);

      final pending = await OfflinePosStorageQueue.getPendingOrders(branchId: 'b1');
      expect(pending, hasLength(3));
      await OfflinePosStorageQueue.clearVault();
    });
  });

  group('ReservationModel String-Typed Numerics Safety', () {
    test('TableReservation.fromFirestore handles string partySize and durationMinutes', () {
      final snap = PosOptimisticDocumentSnapshot('res_str_1', {
        'branchId': 'b1',
        'tableId': 't1',
        'tableName': 'T1',
        'customerName': 'Tariq',
        'partySize': '6',
        'durationMinutes': '120',
        'status': 'upcoming',
        'dateTime': Timestamp.fromDate(DateTime(2026, 12, 16, 19, 0)),
        'createdBy': 'cashier',
        'createdAt': Timestamp.fromDate(DateTime(2026, 12, 15, 10, 0)),
      });

      final res = TableReservation.fromFirestore(snap);
      expect(res.partySize, 6);
      expect(res.durationMinutes, 120);
      expect(res.branchIds, ['b1']);
    });
  });

  group('PosPaymentDialog useExplicitOrdersOnly & Split Safety Widget Tests', () {
    testWidgets('useExplicitOrdersOnly ignores unrelated PosService cartItems and displays explicit order', (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pos = PosService();
      addTearDown(pos.dispose);
      pos.addItem(
        PosCartItem(productId: 'cart_only', name: 'Unrelated Cart Item', price: 99.0, quantity: 1),
      );

      final explicitOrder = PosOptimisticDocumentSnapshot('explicit_ord_1', {
        'Order_type': 'takeaway',
        'status': 'prepared',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'subtotal': 40.0,
        'totalAmount': 40.0,
        'items': [
          {'name': 'Explicit Shawarma', 'price': 20.0, 'quantity': 2, 'total': 40.0},
        ],
      });

      final criticalModal = CriticalModalService();
      addTearDown(criticalModal.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PosService>.value(value: pos),
            ChangeNotifierProvider<UserScopeService>(create: (_) => UserScopeService()),
            ChangeNotifierProvider<AppFeatureService>(create: (_) => _TestAppFeatureService()),
            ChangeNotifierProvider<BranchFilterService>(create: (_) => _TestBranchFilterService()),
            ChangeNotifierProvider<CriticalModalService>.value(value: criticalModal),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: PosPaymentDialog(
              totalAmount: 0.0,
              existingTableTotal: 40.0,
              existingOrders: [explicitOrder],
              branchIds: const ['b1'],
              returnPaymentOnly: true,
              useExplicitOrdersOnly: true,
              onPaymentComplete: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Explicit Shawarma'), findsOneWidget);
      expect(find.text('Unrelated Cart Item'), findsNothing);

      // Unmount dialog and flush post-frame lease release before teardown
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Source-Level Regression Guards for Bulk Orders & Rules', () {
    test('BulkOrderService does not wipe branch bulk portions on fulfillment and uses firestoreValue', () {
      final bulkSvc = File('lib/services/pos/bulk_order_service.dart').readAsStringSync();
      final fulfillIdx = bulkSvc.indexOf('Future<Map<String, dynamic>> fulfillBulkOrder(');
      final updateIdx = bulkSvc.indexOf('Future<List<BulkIngredientReservation>> updateBulkOrder(');
      expect(fulfillIdx, greaterThan(0));
      expect(updateIdx, greaterThan(fulfillIdx));

      final fulfillBody = bulkSvc.substring(fulfillIdx, updateIdx);
      expect(
        fulfillBody.contains('releaseBulkOrderPortionsForBranch'),
        isFalse,
        reason: 'Fulfilling one bulk order must not release portions of other bulk orders on the branch',
      );
      expect(
        bulkSvc.contains("'fulfillmentType': fulfillmentType.name"),
        isFalse,
        reason: 'BulkOrder update must serialize fulfillmentType.firestoreValue',
      );
      expect(bulkSvc.contains("'fulfillmentType': fulfillmentType.firestoreValue"), isTrue);
    });

    test('DishStockService only force-releases when both activeBulkOrderIds and fulfilledBulkOrderIds are null', () {
      final stockSvc = File('lib/services/inventory/dish_stock_service.dart').readAsStringSync();
      expect(
        stockSvc.contains('activeBulkOrderIds == null && fulfilledBulkOrderIds == null'),
        isTrue,
      );
    });

    testWidgets('TouchDialogKeyboardHost opens QWERTY and symbol keyboards on input tap', (tester) async {
      final nameCtrl = TextEditingController();
      final phoneCtrl = TextEditingController();
      String lastChanged = '';
      addTearDown(() {
        nameCtrl.dispose();
        phoneCtrl.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
          ),
          home: Scaffold(
            body: SizedBox(
              height: 600,
              child: TouchDialogKeyboardHost(
                child: Builder(
                  builder: (kbCtx) => Column(
                    children: [
                      TextField(
                        key: const Key('touch_name_field'),
                        controller: nameCtrl,
                        onTap: () => TouchKeyboardScope.openFor(
                          kbCtx,
                          nameCtrl,
                          label: 'Customer Name',
                          onChanged: (v) => lastChanged = v,
                        ),
                      ),
                      TextField(
                        key: const Key('touch_phone_field'),
                        controller: phoneCtrl,
                        onTap: () => TouchKeyboardScope.openFor(
                          kbCtx,
                          phoneCtrl,
                          label: 'Phone',
                          initialSymbols: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.byType(PosTouchQwertyKeyboard), findsNothing);

      await tester.tap(find.byKey(const Key('touch_name_field')));
      await tester.pumpAndSettle();

      expect(find.byType(PosTouchQwertyKeyboard), findsOneWidget);
      expect(find.text('Typing: Customer Name'), findsOneWidget);

      await tester.tap(find.text('a'));
      await tester.pump();
      expect(nameCtrl.text, 'a');
      expect(lastChanged, 'a');

      await tester.tap(find.byKey(const Key('touch_phone_field')));
      await tester.pumpAndSettle();

      expect(find.text('Typing: Phone'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      await tester.tap(find.text('5'));
      await tester.pump();
      expect(phoneCtrl.text, '5');
    });

    test('PosService writes nested timestamps map rather than dotted key in _buildOrderDataWithParams', () {
      final posSvc = File('lib/services/pos/pos_service.dart').readAsStringSync();
      expect(posSvc.contains("'timestamps.\$status'"), isFalse);
      expect(posSvc.contains("'timestamps': {status: createdTimestamp}"), isTrue);
    });

    test('PosService forwards seatingHoldId when building dine-in order payloads', () {
      final posSvc = File('lib/services/pos/pos_service.dart').readAsStringSync();
      expect(posSvc.contains("'seatingHoldId': seatingHoldId.trim()"), isTrue);
      expect(
        RegExp(r'seatingHoldId:\s*savedSeatingHoldId').allMatches(posSvc).length,
        greaterThanOrEqualTo(3),
      );
    });
  });
}
