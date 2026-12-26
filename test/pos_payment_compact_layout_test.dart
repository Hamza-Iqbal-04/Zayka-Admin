// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/pos_payment_dialog.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/core/critical_modal_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';

class _TestAppFeatureService extends ChangeNotifier
    implements AppFeatureService {
  @override
  Map<String, dynamic> get operationalModules => const {
        'pos': {'enabled': true, 'split_billing': true},
        'finance': {'enabled': true, 'wallet': true},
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
  setUpAll(() {
    FirebasePlatform.instance = _FakeFirebasePlatform();
  });

  Widget buildHarness(List<Map<String, dynamic>> items, double total) {
    final pos = PosService();
    final criticalModal = CriticalModalService();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<PosService>.value(value: pos),
        ChangeNotifierProvider<UserScopeService>(
          create: (_) => UserScopeService(),
        ),
        ChangeNotifierProvider<AppFeatureService>(
          create: (_) => _TestAppFeatureService(),
        ),
        ChangeNotifierProvider<BranchFilterService>(
          create: (_) => _TestBranchFilterService(),
        ),
        ChangeNotifierProvider<CriticalModalService>.value(
          value: criticalModal,
        ),
      ],
      child: MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
        ),
        home: PosPaymentDialog(
          totalAmount: total,
          branchIds: const ['b1'],
          additionalItems: items,
          returnPaymentOnly: true,
          onPaymentComplete: (_) {},
        ),
      ),
    );
  }

  for (final size in [const Size(1280, 768), const Size(1024, 768)]) {
    testWidgets(
      'PosPaymentDialog fits 3-item Whole Bill on one screen at ${size.width.toInt()}x${size.height.toInt()} with Total Due amount on right',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final items = [
          {'name': 'Chicken Lauriat', 'price': 28.0, 'quantity': 1, 'total': 28.0},
          {'name': 'Beef Chow Fan', 'price': 22.0, 'quantity': 2, 'total': 44.0},
          {'name': 'Halo-Halo', 'price': 15.0, 'quantity': 1, 'total': 15.0},
        ];

        await tester.pumpWidget(buildHarness(items, 87.0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(tester.takeException(), isNull);

        // Verify Total Due amount sits to the RIGHT of the "Total Due" label.
        final labelFinder = find.text('Total Due');
        expect(labelFinder, findsOneWidget);
        final labelRect = tester.getRect(labelFinder);
        final totalDueRow = find.ancestor(
          of: labelFinder,
          matching: find.byType(Row),
        ).first;
        final amountFinder = find.descendant(
          of: totalDueRow,
          matching: find.textContaining('87.00'),
        );
        expect(amountFinder, findsOneWidget);
        final amountRect = tester.getRect(amountFinder);
        expect(amountRect.left, greaterThan(labelRect.right),
            reason: 'Total Due amount should appear on the right of the Total Due label');
        expect((amountRect.center.dy - labelRect.center.dy).abs(), lessThan(18),
            reason: 'Total Due label and amount should be horizontally aligned');

        // Verify outer payment panel requires ZERO scrolling (all features in one screen).
        final scrollables = tester.widgetList<SingleChildScrollView>(
          find.byType(SingleChildScrollView),
        );
        final outerScroll = find.byType(SingleChildScrollView).first;
        final outerScrollState = tester.state<ScrollableState>(
          find.descendant(of: outerScroll, matching: find.byType(Scrollable)).first,
        );
        expect(scrollables, isNotEmpty);
        expect(outerScrollState.position.maxScrollExtent, equals(0.0),
            reason: 'Payment dialog outer panel should fit on one screen without scrolling');

        // Key controls visible immediately.
        expect(find.text('Whole Bill'), findsOneWidget);
        expect(find.text('Equal Split'), findsOneWidget);
        expect(find.text('By Item'), findsOneWidget);
        expect(find.text('Cash'), findsOneWidget);
        expect(find.text('Card'), findsOneWidget);
        expect(find.text('Validate Payment'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets(
    'PosPaymentDialog keeps outer panel non-scrolling for 10-item order (inner list scrolls)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final items = List.generate(
        10,
        (i) => {
          'name': 'Dish Item ${i + 1}',
          'price': 10.0,
          'quantity': 1,
          'total': 10.0,
        },
      );

      await tester.pumpWidget(buildHarness(items, 100.0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);

      final outerScroll = find.byType(SingleChildScrollView).first;
      final outerScrollState = tester.state<ScrollableState>(
        find.descendant(of: outerScroll, matching: find.byType(Scrollable)).first,
      );
      expect(outerScrollState.position.maxScrollExtent, equals(0.0),
          reason: 'Even with 10 items, only the inner items list should scroll');

      final innerScroll = find.byType(SingleChildScrollView).at(1);
      final innerScrollState = tester.state<ScrollableState>(
        find.descendant(of: innerScroll, matching: find.byType(Scrollable)).first,
      );
      expect(innerScrollState.position.maxScrollExtent, greaterThan(0.0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
