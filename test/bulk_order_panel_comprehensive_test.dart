// ignore_for_file: depend_on_referenced_packages, subtype_of_sealed_class
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/BulkOrderPanel.dart';
import 'package:mdd/Screens/pos/components/BulkOrderDialog.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/Widgets/TimeUtils.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';
import 'package:mdd/services/pos/bulk_order_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/services/pos/reservation_model.dart';
import 'package:mdd/services/pos/reservation_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';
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

class _FakeQueryDocumentSnapshot implements QueryDocumentSnapshot<Map<String, dynamic>> {
  @override
  final String id;
  final Map<String, dynamic> _data;

  _FakeQueryDocumentSnapshot(this.id, this._data);

  @override
  Map<String, dynamic> data() => _data;

  @override
  bool get exists => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeQuerySnapshot implements QuerySnapshot<Map<String, dynamic>> {
  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;

  _FakeQuerySnapshot(this.docs);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubPosService extends ChangeNotifier implements PosService {
  String? stubBranchId = 'branch_1';

  @override
  String? get activeBranchId => stubBranchId;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubBranchFilterService extends ChangeNotifier
    implements BranchFilterService {
  @override
  String? effectiveSelectedBranchId(List<String> branchIds) =>
      branchIds.isNotEmpty ? branchIds.first : 'branch_1';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubUserScopeService extends ChangeNotifier implements UserScopeService {
  @override
  List<String> get branchIds => const ['branch_1'];

  @override
  String get userIdentifier => 'cashier_1';

  @override
  String get userEmail => 'cashier@example.com';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubAppFeatureService extends ChangeNotifier
    implements AppFeatureService {
  @override
  bool isEnabled(String featureKey) => true;

  @override
  bool isSubFeatureEnabled(String parentKey, String childKey) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeBulkOrderService implements BulkOrderService {
  Map<String, dynamic> branchDoc = {
    'Tables': {
      't1': {'name': 'Table 1', 'seats': '6 seats', 'status': 'available'},
      't2': {'name': 'VIP 2', 'capacity': 8, 'status': 'available'},
      't3': {'name': 'Garden 3', 'seatCount': 4, 'status': 'available'},
    },
    'bulkIngredientReservations': <String, double>{'ing_rice': 10.0},
  };
  List<TableReservation> floorReservations = const [];
  List<BulkOrder> upcomingOrders = const [];
  List<BulkOrder> allOrders = const [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>> menuDocs = [
    _FakeQueryDocumentSnapshot('m1', {
      'itemName': 'Grand Biryani Tray',
      'categoryName': 'Family Platters',
      'price': 120.0,
      'isActive': true,
      'recipeId': 'rec_1',
    }),
    _FakeQueryDocumentSnapshot('m2', {
      'name': 'Kunafa Celebration',
      'category': 'Desserts',
      'price': 45.0,
      'isAvailable': true,
    }),
  ];
  List<BulkIngredientReservation> previewResult = const [];
  Map<String, Map<String, dynamic>> ingredientDocs = const {};
  bool failUpcomingStreamOnce = false;
  int upcomingStreamCalls = 0;

  final List<Map<String, dynamic>> createCalls = [];
  final List<Map<String, dynamic>> confirmCalls = [];
  final List<Map<String, dynamic>> updateCalls = [];
  final List<Map<String, dynamic>> cancelCalls = [];
  final List<Map<String, dynamic>> prepCalls = [];
  final List<Map<String, dynamic>> fulfillCalls = [];
  final List<Map<String, dynamic>> procureCalls = [];

  @override
  Stream<Map<String, dynamic>> streamBranchDocument(String branchId) =>
      Stream<Map<String, dynamic>>.value(branchDoc);

  @override
  Stream<List<TableReservation>> streamActiveFloorReservations(
          String branchId) =>
      Stream<List<TableReservation>>.value(floorReservations);

  @override
  Stream<QuerySnapshot<Map<String, dynamic>>> streamBranchMenuItems(
          String branchId) =>
      Stream<QuerySnapshot<Map<String, dynamic>>>.value(
        _FakeQuerySnapshot(menuDocs),
      );

  @override
  Stream<List<BulkOrder>> streamConfirmedUpcoming(String branchId) {
    upcomingStreamCalls++;
    if (failUpcomingStreamOnce) {
      failUpcomingStreamOnce = false;
      return Stream<List<BulkOrder>>.error(
        StateError('Simulated bulk orders stream error'),
      );
    }
    return Stream<List<BulkOrder>>.value(upcomingOrders);
  }

  @override
  Stream<List<BulkOrder>> streamBulkOrders(String branchId) =>
      Stream<List<BulkOrder>>.value(allOrders);

  @override
  Stream<Map<String, double>> streamIngredientReservationMap(String branchId) {
    final raw = branchDoc['bulkIngredientReservations'];
    if (raw is Map) {
      return Stream<Map<String, double>>.value(
        raw.map((k, v) => MapEntry(k.toString(), (v as num).toDouble())),
      );
    }
    return Stream<Map<String, double>>.value(const {});
  }

  @override
  Future<Map<String, Map<String, dynamic>>> getIngredientDocsByIds(
    List<String> ingredientIds,
  ) async =>
      ingredientDocs;

  @override
  Future<List<BulkIngredientReservation>> previewIngredientReservations({
    required String branchId,
    required List<BulkOrderLineItem> lineItems,
    DateTime? eventDate,
  }) async =>
      previewResult;

  @override
  Future<BulkOrderTableConflictReport> checkTableConflicts({
    required String branchId,
    required List<String> tableIds,
    required DateTime eventDate,
    int eventDurationMinutes = 180,
    int setupBufferMinutes = 0,
    int partySize = 1,
    String? excludeOrderId,
  }) async {
    final rawTables =
        (branchDoc['Tables'] ?? branchDoc['tables'] ?? <String, dynamic>{})
            as Map<String, dynamic>;
    return BulkOrderService.evaluateTableConflicts(
      branchTables: rawTables,
      reservations: floorReservations,
      bulkOrders: allOrders,
      selectedTableIds: tableIds,
      eventDate: eventDate,
      eventDurationMinutes: eventDurationMinutes,
      setupBufferMinutes: setupBufferMinutes,
      partySize: partySize,
      excludeOrderId: excludeOrderId,
    );
  }

  @override
  String newBulkOrderId(String branchId) => 'bo_new_101';

  @override
  Future<String> createBulkOrder({
    required String branchId,
    String? orderId,
    required String eventName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    String? tableId,
    String? tableName,
    List<String> tableIds = const [],
    List<String> tableNames = const [],
    BulkOrderFulfillmentType fulfillmentType =
        BulkOrderFulfillmentType.dineInEvent,
    String? deliveryAddress,
    String? deliveryPhone,
    DateTime? dispatchTime,
    String? driverNotes,
    String? notes,
    required List<BulkOrderLineItem> lineItems,
    double subtotalAmount = 0.0,
    double taxAmount = 0.0,
    double serviceFeeAmount = 0.0,
    double discountAmount = 0.0,
    double advanceDeposit = 0.0,
    String? depositPaymentMethod,
    String? depositRegisterSessionId,
    String? depositReceiptNumber,
    int prepLeadTimeHours = 4,
    int eventDurationMinutes = 180,
    int setupBufferMinutes = 0,
    required String createdBy,
  }) async {
    createCalls.add({
      'orderId': orderId ?? 'bo_new_101',
      'eventName': eventName,
      'customerName': customerName,
      'customerPhone': customerPhone,
      'partySize': partySize,
      'tableIds': tableIds,
      'fulfillmentType': fulfillmentType,
      'deliveryAddress': deliveryAddress,
      'deliveryPhone': deliveryPhone,
      'driverNotes': driverNotes,
      'lineItems': lineItems,
      'advanceDeposit': advanceDeposit,
    });
    return orderId ?? 'bo_new_101';
  }

  @override
  Future<List<BulkIngredientReservation>> confirmBulkOrder({
    required String branchId,
    required String orderId,
    required List<BulkOrderLineItem> lineItems,
    required DateTime eventDate,
  }) async {
    confirmCalls.add({'orderId': orderId, 'lineItems': lineItems});
    return previewResult;
  }

  @override
  Future<List<BulkIngredientReservation>> updateBulkOrder({
    required String branchId,
    required String orderId,
    required String eventName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    String? tableId,
    String? tableName,
    List<String>? tableIds,
    List<String>? tableNames,
    BulkOrderFulfillmentType? fulfillmentType,
    String? deliveryAddress,
    String? deliveryPhone,
    DateTime? dispatchTime,
    String? driverNotes,
    String? notes,
    required List<BulkOrderLineItem> lineItems,
    required double advanceDeposit,
    required List<BulkIngredientReservation> oldReservations,
    required bool isConfirmed,
    int? eventDurationMinutes,
    int? setupBufferMinutes,
  }) async {
    updateCalls.add({
      'orderId': orderId,
      'eventName': eventName,
      'fulfillmentType': fulfillmentType,
      'tableIds': tableIds,
      'deliveryAddress': deliveryAddress,
      'isConfirmed': isConfirmed,
    });
    return previewResult;
  }

  @override
  Future<void> markConfirmationFailed({
    required String branchId,
    required String orderId,
    required Object error,
  }) async {}

  @override
  Future<Map<String, dynamic>> cancelBulkOrder({
    required String branchId,
    required String orderId,
    List<BulkIngredientReservation> ingredientReservations = const [],
    String? cancelledBy,
    String? reason,
    String? operationId,
    double? cancellationFeeOverride,
    String? refundMethod,
    String? refundTxId,
  }) async {
    cancelCalls.add({
      'orderId': orderId,
      'cancelledBy': cancelledBy,
      'reason': reason,
    });
    return {'ok': true, 'status': 'cancelled'};
  }

  @override
  Future<void> updatePrepStatus({
    required String branchId,
    required String orderId,
    required BulkOrderPrepStatus prepStatus,
  }) async {
    prepCalls.add({'orderId': orderId, 'prepStatus': prepStatus});
  }

  @override
  Future<void> markProcured({
    required String branchId,
    required String orderId,
    required String ingredientId,
    required String procuredBy,
  }) async {
    procureCalls.add({'orderId': orderId, 'ingredientId': ingredientId});
  }

  @override
  Future<Map<String, dynamic>> fulfillBulkOrder({
    required String branchId,
    required String orderId,
    Map<String, dynamic>? payment,
    Map<String, dynamic>? provider,
    String? operationId,
    bool allowVariance = false,
    String? managerPin,
    String? varianceReason,
  }) async {
    fulfillCalls.add({'orderId': orderId});
    return {'ok': true, 'orderId': 'pos_ord_77'};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BulkOrder _sampleOrder({
  String id = 'bo_1',
  String eventName = 'Gala Banquet',
  String customerName = 'Salma Hassan',
  String customerPhone = '55443322',
  int partySize = 20,
  DateTime? eventDate,
  BulkOrderStatus status = BulkOrderStatus.confirmed,
  BulkOrderFulfillmentType fulfillmentType =
      BulkOrderFulfillmentType.dineInEvent,
  List<String> tableIds = const ['t1'],
  List<String> tableNames = const ['Table 1'],
  double totalAmount = 1200.0,
  double advanceDeposit = 400.0,
  BulkOrderPrepStatus prepStatus = BulkOrderPrepStatus.scheduled,
}) {
  final now = TimeUtils.nowQatar();
  return BulkOrder(
    id: id,
    branchId: 'branch_1',
    eventName: eventName,
    customerName: customerName,
    customerPhone: customerPhone,
    partySize: partySize,
    eventDate: eventDate ?? now.add(const Duration(days: 3)),
    tableId: tableIds.isNotEmpty ? tableIds.first : null,
    tableName: tableNames.isNotEmpty ? tableNames.first : null,
    tableIds: tableIds,
    tableNames: tableNames,
    fulfillmentType: fulfillmentType,
    status: status,
    lineItems: const [
      BulkOrderLineItem(
        lineId: 'line_1_m1',
        menuItemId: 'm1',
        menuItemName: 'Grand Biryani Tray',
        categoryName: 'Family Platters',
        quantity: 10,
        unitPrice: 120.0,
      ),
    ],
    ingredientReservations: const [],
    totalAmount: totalAmount,
    advanceDeposit: advanceDeposit,
    kitchenPrepStatus: prepStatus,
    createdBy: 'cashier_1',
    createdAt: now.subtract(const Duration(days: 1)),
  );
}

Future<void> _pumpBulkPanel(
  WidgetTester tester, {
  required _FakeBulkOrderService service,
  _StubPosService? posService,
  Size viewport = const Size(1280, 820),
  bool darkMode = false,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final pos = posService ?? _StubPosService();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<PosService>.value(value: pos),
        ChangeNotifierProvider<BranchFilterService>(
            create: (_) => _StubBranchFilterService()),
        ChangeNotifierProvider<UserScopeService>(
            create: (_) => _StubUserScopeService()),
        ChangeNotifierProvider<AppFeatureService>(
            create: (_) => _StubAppFeatureService()),
      ],
      child: MaterialApp(
        theme: darkMode
            ? ThemeData.dark().copyWith(
                extensions: [AppThemeColors.dark(AppThemeColors.defaultPrimary)],
              )
            : ThemeData.light().copyWith(
                extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
              ),
        home: TouchKeyboardHost(
          child: BulkOrderPanel(service: service),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
}

Future<void> _teardownBulkPanel(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = _FakeFirebasePlatform();
  TimeUtils.initialize();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Bulk Order Service & Multi-Table Release Guards', () {
    test('evaluateTableConflicts parses string seat counts and combines free tables', () {
      final eventStart = TimeUtils.restaurantDateTime(2026, 12, 25, 19, 0);
      final report = BulkOrderService.evaluateTableConflicts(
        branchTables: {
          't1': {'name': 'Table 1', 'seats': '6 seats', 'status': 'available'},
          't2': {'name': 'Table 2', 'capacity': 8, 'status': 'available'},
          't3': {'name': 'Busy 3', 'seats': 10, 'status': 'available'},
        },
        reservations: [
          TableReservation(
            id: 'r_busy',
            tableId: 't3',
            tableName: 'Busy 3',
            customerName: 'Sam',
            partySize: 6,
            dateTime: eventStart.add(const Duration(minutes: 30)),
            status: ReservationStatus.upcoming,
            createdBy: 'staff',
            createdAt: eventStart.subtract(const Duration(days: 1)),
          ),
        ],
        bulkOrders: const [],
        selectedTableIds: const ['t3'],
        eventDate: eventStart,
        partySize: 12,
      );

      expect(report.hasConflict, isTrue);
      expect(report.conflicts.first.tableId, 't3');
      expect(report.freeTableSuggestions.length, 2);
      expect(report.combinedSuggestion, isNotNull);
      expect(report.combinedSuggestion!.tableIds, containsAll(['t1', 't2']));
      expect(report.combinedSuggestion!.totalSeats, 14);
    });

    test('buildReleasedTableUpdates releases all combined seated tables on bulk cancellation', () {
      final updates = ReservationService.buildReleasedTableUpdates(
        tableRoot: 'Tables',
        tables: {
          't1': {
            'status': 'occupied',
            'occupiedSource': 'reservation',
            'occupiedReservationId': 'bo_multi',
          },
          't2': {
            'status': 'occupied',
            'occupiedSource': 'reservation',
            'occupiedReservationId': 'bo_multi',
          },
        },
        reservationId: 'bo_multi',
        releaseSeatedReservation: true,
        seatedReleaseStatus: 'available',
        deleteValue: '__DELETE__',
      );

      expect(updates['Tables.t1.status'], 'available');
      expect(updates['Tables.t1.occupiedReservationId'], '__DELETE__');
      expect(updates['Tables.t2.status'], 'available');
      expect(updates['Tables.t2.occupiedReservationId'], '__DELETE__');
    });

    testWidgets('BulkOrderDialog supports maxQuantity 999 and prevents zero input desync', (tester) async {
      BulkOrderResult? dialogResult;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await showBulkOrderDialog(
                    context,
                    productId: 'm1',
                    productName: 'Biryani Platter',
                    price: 100.0,
                    maxQuantity: 999,
                    confirmButtonLabel: 'Update Item',
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Verify 100 quick preset is visible when maxQuantity == 999
      expect(find.text('100'), findsOneWidget);

      // Typing '0' must normalize back to '1' rather than leaving '0'
      await tester.enterText(find.byType(TextField).first, '0');
      await tester.pump();
      expect(find.widgetWithText(TextField, '1'), findsOneWidget);

      // Enter 150 platters and kitchen notes
      await tester.enterText(find.byType(TextField).first, '150');
      await tester.enterText(
        find.widgetWithText(
            TextField, 'Kitchen notes (e.g. no onions, extra sauce)...'),
        'No nuts',
      );
      await tester.pump();

      await tester.tap(find.text('Update Item'));
      await tester.pumpAndSettle();

      expect(dialogResult, isNotNull);
      expect(dialogResult!.quantity, 150);
      expect(dialogResult!.notes, 'No nuts');
    });
  });

  group('BulkOrderPanel Layout, Order List Search/Filter & Error Retry', () {
    testWidgets('No branch selected shows empty branch guard cleanly', (tester) async {
      final service = _FakeBulkOrderService();
      final pos = _StubPosService()..stubBranchId = '';
      await _pumpBulkPanel(tester, service: service, posService: pos);

      expect(find.text('No branch selected'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _teardownBulkPanel(tester);
    });

    testWidgets('Error state displays Retry button and recovers Upcoming stream without tab leakage', (tester) async {
      final service = _FakeBulkOrderService()
        ..failUpcomingStreamOnce = true
        ..upcomingOrders = [
          _sampleOrder(id: 'bo_up', eventName: 'Corporate Summit'),
        ]
        ..allOrders = [
          _sampleOrder(
            id: 'bo_draft',
            eventName: 'Draft Wedding',
            status: BulkOrderStatus.draft,
          ),
          _sampleOrder(
            id: 'bo_cancel',
            eventName: 'Cancelled Gala',
            status: BulkOrderStatus.cancelled,
          ),
        ];

      await _pumpBulkPanel(tester, service: service);

      expect(find.text('Could not load bulk orders'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Corporate Summit'), findsOneWidget);
      expect(find.text('Draft Wedding'), findsNothing);
      expect(service.upcomingStreamCalls, 2);

      // Switch to ALL ORDERS tab -> filter Draft & Search
      await tester.tap(find.text('ALL ORDERS'));
      await tester.pumpAndSettle();

      expect(find.text('Draft Wedding'), findsOneWidget);
      expect(find.text('Cancelled Gala'), findsOneWidget);

      await tester.tap(find.text('Draft'));
      await tester.pump();
      expect(find.text('Draft Wedding'), findsOneWidget);
      expect(find.text('Cancelled Gala'), findsNothing);

      // Search non-existent -> Clear Filters restores all
      await tester.enterText(
        find.widgetWithText(
            TextField, 'Search event, guest, phone, table, or booking ID...'),
        'zzzz_missing',
      );
      await tester.pump();
      expect(find.text('No matching bulk orders'), findsOneWidget);

      await tester.tap(find.text('Clear Filters'));
      await tester.pump();
      expect(find.text('Cancelled Gala'), findsOneWidget);
      await _teardownBulkPanel(tester);
    });

    testWidgets('Renders cleanly at 1024x768 split and 760x800 narrow mobile without overflow', (tester) async {
      final service = _FakeBulkOrderService()
        ..upcomingOrders = [_sampleOrder()];

      await _pumpBulkPanel(
        tester,
        service: service,
        viewport: const Size(1024, 768),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('NEW BOOKING'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('EVENT NAME *'), findsOneWidget);
      await _teardownBulkPanel(tester);

      await _pumpBulkPanel(
        tester,
        service: service,
        viewport: const Size(760, 800),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('NEW BOOKING'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.widgetWithText(Tab, 'Menu Picker'), findsOneWidget);
      await _teardownBulkPanel(tester);
    });
  });

  group('New Booking Form, Catering Delivery, Multi-Table Conflict & Menu Search', () {
    testWidgets('Catering Delivery reveals address/phone/dispatch fields, TouchKeyboard works, and Save Draft submits', (tester) async {
      final service = _FakeBulkOrderService();
      await _pumpBulkPanel(tester, service: service);

      await tester.tap(find.text('NEW BOOKING'));
      await tester.pumpAndSettle();

      // Switch to Catering / Delivery
      await tester.tap(find.text('Catering / Delivery'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(
            TextFormField, 'Delivery address / venue drop-off *'),
        findsOneWidget,
      );

      // Search menu item by legacy itemName ('Grand Biryani Tray')
      await tester.enterText(
        find.widgetWithText(TextField, 'Search menu items...'),
        'biryani',
      );
      await tester.pump();
      expect(find.text('Grand Biryani Tray'), findsOneWidget);
      expect(find.text('Kunafa Celebration'), findsNothing);

      // Add Grand Biryani Tray and set qty 40 via dialog
      await tester.tap(find.byIcon(Icons.add_rounded).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('1').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '40');
      await tester.pump();
      await tester.tap(find.text('Update Item'));
      await tester.pumpAndSettle();
      expect(find.text('Selected Items (1)'), findsOneWidget);

      // Enter Party Size via Numpad
      await tester.tap(find.byIcon(Icons.dialpad_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('50'));
      await tester.tap(find.text('Set'));
      await tester.pumpAndSettle();
      expect(find.text('50 guests'), findsOneWidget);

      // Fill Event details (verify phone formatter strips letters)
      await tester.enterText(
        find.widgetWithText(TextFormField, 'e.g. Birthday Party - Ahmed'),
        'Office Catering',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Full name'),
        'Layla',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Required'),
        'abc55119900',
      );
      await tester.enterText(
        find.widgetWithText(
            TextFormField, 'Delivery address / venue drop-off *'),
        'West Bay Tower 4',
      );
      await tester.pump();

      await tester.ensureVisible(find.text('Save Draft'));
      await tester.tap(find.text('Save Draft'));
      await tester.pumpAndSettle();

      expect(service.createCalls.length, 1);
      expect(
        service.createCalls.first['fulfillmentType'],
        BulkOrderFulfillmentType.cateringDelivery,
      );
      expect(service.createCalls.first['customerPhone'], '55119900');
      expect(
        service.createCalls.first['deliveryAddress'],
        'West Bay Tower 4',
      );
      expect(service.createCalls.first['partySize'], 50);
      await _teardownBulkPanel(tester);
    });

    testWidgets('Booked table triggers overlap dialog with Auto-Combine suggestion & Confirm Order', (tester) async {
      final eventDate = TimeUtils.nowQatar().add(const Duration(days: 3));
      final busyTime = TimeUtils.restaurantDateTime(
        eventDate.year,
        eventDate.month,
        eventDate.day,
        19,
        0,
      );
      final service = _FakeBulkOrderService()
        ..branchDoc = {
          'Tables': {
            't1': {'name': 'Table 1', 'seats': '6 seats', 'status': 'available'},
            't2': {'name': 'VIP 2', 'capacity': 8, 'status': 'available'},
            't3': {'name': 'Busy 3', 'seatCount': 12, 'status': 'available'},
          },
        }
        ..floorReservations = [
          TableReservation(
            id: 'res_busy_3',
            tableId: 't3',
            tableName: 'Busy 3',
            customerName: 'Nadia',
            partySize: 10,
            dateTime: busyTime,
            status: ReservationStatus.upcoming,
            createdBy: 'cashier',
            createdAt: busyTime.subtract(const Duration(days: 1)),
          ),
        ];

      await _pumpBulkPanel(tester, service: service);
      await tester.tap(find.text('NEW BOOKING'));
      await tester.pumpAndSettle();

      // Tapping overlapped 'Busy 3' opens Table Booking Overlap dialog with Combo suggestion
      await tester.scrollUntilVisible(
        find.text('Busy 3 (12)'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Busy 3 (12)'));
      await tester.pumpAndSettle();

      expect(find.text('Table Booking Overlap'), findsOneWidget);
      expect(find.textContaining('Auto-Combine:'), findsOneWidget);

      await tester.tap(find.text('Use Combo'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Selected (2):'), findsOneWidget);

      // Add menu item + fill required fields and Confirm Event Booking
      await tester.tap(find.byIcon(Icons.add_rounded).last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'e.g. Birthday Party - Ahmed'),
        'Family Dinner',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Full name'),
        'Bilal',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Required'),
        '55887766',
      );

      await tester.ensureVisible(find.text('Confirm Event Booking'));
      await tester.tap(find.text('Confirm Event Booking'));
      await tester.pumpAndSettle();

      expect(service.createCalls.length, 1);
      expect(service.confirmCalls.length, 1);
      expect(
        service.createCalls.first['tableIds'],
        containsAll(['t1', 't2']),
      );
      await _teardownBulkPanel(tester);
    });
  });

  group('Bulk Order Card Expand, Prep, Cancel Refund Preview & Dark Fulfill', () {
    testWidgets('Expand card -> advance prep -> Cancel shows sliding-scale refund & optional reason', (tester) async {
      final service = _FakeBulkOrderService()
        ..upcomingOrders = [
          _sampleOrder(
            id: 'bo_card_1',
            eventName: 'Engagement Dinner',
            customerName: 'Rami',
            advanceDeposit: 400.0,
            totalAmount: 1200.0,
            eventDate: TimeUtils.nowQatar().add(const Duration(days: 5)),
          ),
        ];

      await _pumpBulkPanel(tester, service: service);

      await tester.tap(find.text('Engagement Dinner'));
      await tester.pumpAndSettle();

      expect(find.text('Print Receipt'), findsOneWidget);
      expect(find.text('Start Prep'), findsOneWidget);
      expect(find.textContaining('Balance Due:'), findsOneWidget);

      // Advance prep status
      await tester.tap(find.text('Start Prep'));
      await tester.pumpAndSettle();
      expect(service.prepCalls.length, 1);
      expect(
        service.prepCalls.first['prepStatus'],
        BulkOrderPrepStatus.prepInProgress,
      );

      // Cancel dialog shows full refund preview (>48h) + reason field
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Cancel Bulk Order'), findsOneWidget);
      expect(find.text('Full Refund (>48h notice)'), findsOneWidget);
      expect(find.textContaining('booked dining tables'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'e.g. Customer rescheduled event'),
        'Venue change',
      );
      await tester.tap(find.text('Cancel Order'));
      await tester.pumpAndSettle();

      expect(service.cancelCalls.length, 1);
      expect(service.cancelCalls.first['reason'], 'Venue change');
      await _teardownBulkPanel(tester);
    });

    testWidgets('Dark mode advance Fulfill dialog shows dynamic prepLeadTimeHours and fulfills cleanly', (tester) async {
      final service = _FakeBulkOrderService()
        ..upcomingOrders = [
          _sampleOrder(
            id: 'bo_adv_1',
            eventName: 'Future Conference',
            totalAmount: 500.0,
            advanceDeposit: 500.0, // fully paid so fulfill skips PosPaymentDialog
            eventDate: TimeUtils.nowQatar().add(const Duration(days: 4)),
          ),
        ];

      await _pumpBulkPanel(tester, service: service, darkMode: true);

      await tester.tap(find.text('Future Conference'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mark Fulfilled'));
      await tester.pumpAndSettle();

      expect(find.text('Fulfill Advance Order?'), findsOneWidget);
      expect(
        find.textContaining('4 hours prior to event'),
        findsOneWidget,
      );

      await tester.tap(find.text('Proceed to Fulfill'));
      await tester.pumpAndSettle();

      expect(service.fulfillCalls.length, 1);
      expect(service.fulfillCalls.first['orderId'], 'bo_adv_1');
      await _teardownBulkPanel(tester);
    });
  });
}
