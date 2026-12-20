// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/DeliveryOrdersPanel.dart';
import 'package:mdd/Screens/pos/components/BulkOrderDialog.dart';
import 'package:mdd/Screens/pos/itemized_split_bill_dialog.dart';
import 'package:mdd/Screens/pos/pos_payment_dialog.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/core/critical_modal_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestAppFeatureService extends ChangeNotifier
    implements AppFeatureService {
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('DeliveryOrdersBoardLogic COD Payment Regression', () {
    test(
        'does not treat unpaid delivered, completed, or closed orders as captured payment',
        () {
      expect(
        DeliveryOrdersBoardLogic.isOrderPaymentCaptured({
          'status': AppConstants.statusDelivered,
          'isPaid': false,
          'paymentStatus': 'unpaid',
        }),
        isFalse,
      );
      expect(
        DeliveryOrdersBoardLogic.isOrderPaymentCaptured({
          'status': 'completed',
          'isPaid': false,
          'paymentStatus': 'pending',
        }),
        isFalse,
      );
      expect(
        DeliveryOrdersBoardLogic.isOrderPaymentCaptured({
          'status': 'closed',
        }),
        isFalse,
      );
      expect(
        DeliveryOrdersBoardLogic.isOrderPaymentCaptured({
          'status': AppConstants.statusDelivered,
          'isPaid': true,
          'paymentStatus': 'paid',
        }),
        isTrue,
      );
    });

    test('resolvePaymentTag distinguishes PREPAID, PAID, POSTPAID, and COD', () {
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDineIn,
          'isPaid': false,
          'paymentStatus': 'unpaid',
        }).label,
        'POSTPAID',
      );
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDineIn,
          'isPaid': true,
          'paymentStatus': 'paid',
          'paymentMethod': 'card',
        }).label,
        'PAID',
      );
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDineIn,
          'isPaid': true,
          'paymentStatus': 'paid',
          'paymentTiming': 'postpaid',
        }).label,
        'POSTPAID · PAID',
      );
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDelivery,
          'isPaid': false,
          'paymentStatus': 'unpaid',
        }).label,
        'COD (UNPAID)',
      );
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDelivery,
          'isPaid': true,
          'paymentStatus': 'paid',
          'paymentMethod': 'online',
        }).label,
        'PREPAID',
      );
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDineIn,
          'totalAmount': 100,
          'paidAmount': 40,
          'paymentStatus': 'partial',
        }).label,
        'PARTIAL',
      );
      expect(
        DeliveryOrdersBoardLogic.resolvePaymentTag({
          'Order_type': AppConstants.orderTypeDineIn,
          'paymentStatus': 'refunded',
        }).label,
        'REFUNDED',
      );
    });

    test('OrderNumberHelper.formatShortNumber handles <=999 and >999 sequences without collisions', () {
      expect(OrderNumberHelper.formatShortNumber('20261219042'), '042');
      expect(OrderNumberHelper.formatShortNumber('202612191000'), '1000');
      expect(OrderNumberHelper.formatShortNumber('202612191234'), '1234');
      expect(OrderNumberHelper.formatShortNumber('#ZKD-260107-007'), '007');
      expect(OrderNumberHelper.formatShortNumber('#ZKD-260107-1005'), '1005');
      expect(OrderNumberHelper.formatShortNumber('ORD-12345'), '12345');
      expect(OrderNumberHelper.formatShortNumber('7'), '007');
      expect(OrderNumberHelper.formatShortNumber('12'), '012');
      expect(OrderNumberHelper.formatShortNumber('1000'), '1000');
      expect(
        OrderNumberHelper.formatShortNumber('Generating...', fallbackId: 'ab12cd'),
        '2CD',
      );
      expect(
        OrderNumberHelper.formatShortFromOrder({
          'orderNumber': '2026951002',
          'businessDate': '2026-09-05',
        }),
        '1002',
      );
      expect(
        OrderNumberHelper.formatShortFromOrder({
          'orderNumber': '20269542',
          'businessDate': '2026-09-05',
        }),
        '042',
      );
      expect(
        OrderNumberHelper.formatShortFromOrder({
          'orderNumber': '202612191005',
          'orderSequence': 1005,
        }),
        '1005',
      );
      expect(
        OrderNumberHelper.formatShortFromOrder({
          'orderNumber': '202612197',
          'orderSequence': 7,
        }),
        '007',
      );
    });
  });

  group('UI Widget & Responsive Touch Flow Regression Tests', () {
    testWidgets(
        'ItemizedSplitBillDialog distributes tax+deliveryFee proportionally and does not deadlock on \$0.00 person',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PosService>(create: (_) => PosService()),
            ChangeNotifierProvider<UserScopeService>(
                create: (_) => UserScopeService()),
            ChangeNotifierProvider<AppFeatureService>(
                create: (_) => _TestAppFeatureService()),
            ChangeNotifierProvider<BranchFilterService>(
                create: (_) => _TestBranchFilterService()),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: ItemizedSplitBillDialog(
              orderItems: const [
                {'name': 'Dish A', 'price': 50.0, 'quantity': 1, 'total': 50.0},
                {'name': 'Dish B', 'price': 50.0, 'quantity': 1, 'total': 50.0},
              ],
              totalAmount: 115.0,
              subtotal: 100.0,
              discountAmount: 0.0,
              taxAmount: 10.0,
              deliveryFee: 5.0,
              branchIds: const ['b1'],
              returnPaymentOnly: true,
              onPaymentComplete: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Person 1'));
      await tester.pump();
      await tester.tap(find.text('Person 2'));
      await tester.pump();
      await tester.tap(find.text('Person 3'));
      await tester.pump();
      expect(find.text('Assign Items →'), findsOneWidget);

      await tester.tap(find.text('Assign Items →'));
      await tester.pumpAndSettle();

      final plusButtons = find.byIcon(Icons.add);
      await tester.tap(plusButtons.at(0));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.add).at(3));
      await tester.pump();

      await tester.tap(find.text('Review & Pay →'));
      await tester.pumpAndSettle();

      expect(find.textContaining('57.50'), findsAtLeastNWidgets(2));
      expect(find.text('No Share Due'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'BulkOrderDialog opens scrollable TouchKeyboard without overflow at 1024x768',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showBulkOrderDialog(
                    context,
                    productId: 'p1',
                    productName: 'Family Platter',
                    price: 85.0,
                    categoryName: 'Catering',
                  );
                },
                child: const Text('Open Bulk'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Bulk'));
      await tester.pumpAndSettle();

      expect(find.text('Family Platter'), findsOneWidget);
      expect(find.byType(PosTouchQwertyKeyboard), findsNothing);

      await tester.tap(find.widgetWithText(TextField, '1'));
      await tester.pumpAndSettle();

      expect(find.byType(PosTouchQwertyKeyboard), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'PosPaymentDialog renders cleanly in compact width (640x720) without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(640, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final criticalModal = CriticalModalService();
      addTearDown(criticalModal.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PosService>(create: (_) => PosService()),
            ChangeNotifierProvider<UserScopeService>(
                create: (_) => UserScopeService()),
            ChangeNotifierProvider<AppFeatureService>(
                create: (_) => _TestAppFeatureService()),
            ChangeNotifierProvider<BranchFilterService>(
                create: (_) => _TestBranchFilterService()),
            ChangeNotifierProvider<CriticalModalService>.value(
                value: criticalModal),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: PosPaymentDialog(
              totalAmount: 45.0,
              branchIds: const ['b1'],
              returnPaymentOnly: true,
              onPaymentComplete: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.textContaining('45.00'), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
