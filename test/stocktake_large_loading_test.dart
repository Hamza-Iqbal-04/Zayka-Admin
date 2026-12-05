import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:mdd/Models/IngredientModel.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/inventory/inventory_service.dart';
import 'package:mdd/Screens/inventory/StocktakeScreen.dart';

class MockInventoryService implements InventoryService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  final StreamController<List<IngredientModel>> _controller =
      StreamController<List<IngredientModel>>.broadcast();

  int streamCallCount = 0;

  @override
  Stream<List<IngredientModel>> streamIngredients(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    streamCallCount++;
    return _controller.stream;
  }

  void emitIngredients(List<IngredientModel> items) {
    _controller.add(items);
  }
}

class TestUserScopeService extends ChangeNotifier implements UserScopeService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  String? get activeBranchId => null;

  @override
  List<String> get branchIds => ['branch_main', 'branch_downtown'];

  @override
  String? get currentBranchId => null;

  @override
  bool get hasActiveBranch => false;

  @override
  bool get isAllBranchesSelected => true;

  @override
  bool get isBranchManager => false;

  @override
  bool get isDevAdmin => false;

  @override
  bool get isKitchenStaff => false;

  @override
  bool get isOperationalAdmin => false;

  @override
  bool get isRider => false;

  @override
  bool get isStaff => false;

  @override
  bool get isSuperAdmin => true;

  @override
  bool get isWaiter => false;

  @override
  String get role => 'superadmin';

  @override
  String? get roleTitle => 'Super Admin';

  @override
  String get userEmail => 'admin@zayka.com';

  @override
  String get userIdentifier => 'admin_123';

  @override
  String get userName => 'Admin';
}

class TestAppFeatureService extends ChangeNotifier implements AppFeatureService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Map<String, dynamic> get operationalModules =>
      AppFeatureService.presets['elite']!;

  @override
  bool isEnabled(String module, [String? subFeature]) => true;

  @override
  bool isModuleEnabled(String module) => true;
}

Widget buildTestableStocktakeScreen({
  required BranchFilterService branchFilter,
  required UserScopeService userScope,
  required InventoryService inventoryService,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<BranchFilterService>.value(value: branchFilter),
      ChangeNotifierProvider<UserScopeService>.value(value: userScope),
      ChangeNotifierProvider<AppFeatureService>(
        create: (_) => TestAppFeatureService(),
      ),
      Provider<InventoryService>.value(value: inventoryService),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: StocktakeScreen(),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StocktakeScreen Large Loading & Stream Lifecycle Tests', () {
    testWidgets(
        'When "All Branches" is active, branch prompt is immediately rendered without infinite waiting state',
        (tester) async {
      final branchFilter = BranchFilterService();
      final userScope = TestUserScopeService();
      final mockService = MockInventoryService();

      await tester.pumpWidget(buildTestableStocktakeScreen(
        branchFilter: branchFilter,
        userScope: userScope,
        inventoryService: mockService,
      ));

      await tester.pump();

      // Should show the Branch Selection Required prompt immediately
      expect(find.text('Branch Selection Required'), findsOneWidget);
      expect(
        find.textContaining('Stocktake counts physical inventory per location'),
        findsOneWidget,
      );

      // Should not be streaming ingredients when All Branches is active
      expect(mockService.streamCallCount, equals(0));
    });

    testWidgets(
        'Selecting a branch chip from prompt immediately switches branch and loads stocktake',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final branchFilter = BranchFilterService();
      // Populate cached branch names
      branchFilter.selectBranch(null); // All Branches initially

      final userScope = TestUserScopeService();
      final mockService = MockInventoryService();

      await tester.pumpWidget(buildTestableStocktakeScreen(
        branchFilter: branchFilter,
        userScope: userScope,
        inventoryService: mockService,
      ));
      await tester.pump();

      expect(find.text('Branch Selection Required'), findsOneWidget);

      // User selects a specific branch
      branchFilter.selectBranch('branch_main');
      await tester.pump();

      // Now streamIngredients should be requested for branch_main
      expect(mockService.streamCallCount, equals(1));

      // Before data arrives, it shows the resilient loading state with Force Reload
      expect(find.text('Loading stocktake items...'), findsOneWidget);
      expect(find.text('Force Reload'), findsOneWidget);

      // Emit active ingredients
      mockService.emitIngredients([
        IngredientModel(
          id: 'ing_tomatoes',
          name: 'Fresh Tomatoes',
          category: 'Produce',
          unit: 'kg',
          costPerUnit: 4.5,
          isActive: true,
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
          branchIds: const ['branch_main'],
          branchStocks: const {'branch_main': 25.0},
          branchMinThresholds: const {'branch_main': 5.0},
          supplierIds: const [],
          allergenTags: const [],
          isPerishable: false,
        ),
      ]);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // The ingredient table is rendered
      expect(find.text('Fresh Tomatoes'), findsOneWidget);
      expect(find.text('Loading stocktake items...'), findsNothing);
    });

    testWidgets(
        'Switching between Active Count and Pending Approvals preserves count view and stream via IndexedStack',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final branchFilter = BranchFilterService();
      branchFilter.selectBranch('branch_main');

      final userScope = TestUserScopeService();
      final mockService = MockInventoryService();

      await tester.pumpWidget(buildTestableStocktakeScreen(
        branchFilter: branchFilter,
        userScope: userScope,
        inventoryService: mockService,
      ));
      await tester.pump();

      mockService.emitIngredients([
        IngredientModel(
          id: 'ing_cheese',
          name: 'Mozzarella Cheese',
          category: 'Dairy',
          unit: 'kg',
          costPerUnit: 12.0,
          isActive: true,
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
          branchIds: const ['branch_main'],
          branchStocks: const {'branch_main': 10.0},
          branchMinThresholds: const {'branch_main': 2.0},
          supplierIds: const [],
          allergenTags: const [],
          isPerishable: true,
        ),
      ]);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Mozzarella Cheese'), findsOneWidget);
      expect(mockService.streamCallCount, equals(1));

      // Switch to Pending Approvals tab
      final approvalsTab = find.text('Pending Approvals');
      expect(approvalsTab, findsOneWidget);
      await tester.tap(approvalsTab);
      await tester.pump();

      // Switch back to Active Count tab
      final countTab = find.text('Active Count');
      expect(countTab, findsOneWidget);
      await tester.tap(countTab);
      await tester.pump();

      // Data is still visible immediately without stuck loading spinner
      expect(find.text('Mozzarella Cheese'), findsOneWidget);
      expect(find.text('Loading stocktake items...'), findsNothing);
      // IndexedStack avoided re-requesting stream
      expect(mockService.streamCallCount, equals(1));
    });

    testWidgets('Header Refresh button triggers stream force-reload',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final branchFilter = BranchFilterService();
      branchFilter.selectBranch('branch_main');

      final userScope = TestUserScopeService();
      final mockService = MockInventoryService();

      await tester.pumpWidget(buildTestableStocktakeScreen(
        branchFilter: branchFilter,
        userScope: userScope,
        inventoryService: mockService,
      ));
      await tester.pump();

      expect(mockService.streamCallCount, equals(1));

      // Tap the Reload Stocktake icon button in header
      final refreshButton = find.byTooltip('Reload Stocktake');
      expect(refreshButton, findsWidgets);
      await tester.tap(refreshButton.first);
      await tester.pump();

      // Stream call count incremented due to clean force reload
      expect(mockService.streamCallCount, equals(2));
    });
  });
}
