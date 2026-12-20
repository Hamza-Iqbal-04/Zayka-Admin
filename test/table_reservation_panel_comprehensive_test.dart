// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/TableReservationPanel.dart';
import 'package:mdd/Screens/pos/components/reserved_table_action_dialog.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/Widgets/TimeUtils.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/pos/pos_models.dart';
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

class _StubPosService extends ChangeNotifier implements PosService {
  String? stubBranchId = 'branch_1';
  String? stubSelectedTableId;
  List<PosCartItem> stubCartItems = const [];
  String? lastCustomerName;
  String? lastCustomerPhone;
  bool? lastClearEmail;
  String? lastSelectedReservationId;
  int clearCartCalls = 0;

  @override
  String? get activeBranchId => stubBranchId;

  @override
  String? get selectedTableId => stubSelectedTableId;

  @override
  List<PosCartItem> get cartItems => stubCartItems;

  @override
  void clearCartItemsOnly({bool resetOngoing = false}) {
    clearCartCalls++;
  }

  @override
  void setCustomer(
    String name, {
    String? phone,
    String? email,
    bool clearEmail = false,
  }) {
    lastCustomerName = name;
    lastCustomerPhone = phone;
    lastClearEmail = clearEmail;
  }

  @override
  void setSelectedReservationId(String? resId) {
    lastSelectedReservationId = resId;
  }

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

class _FakeReservationService extends ReservationService {
  Map<String, dynamic> tables = <String, dynamic>{};
  List<TableReservation> todayReservations = const [];
  List<TableReservation> upcomingReservations = const [];
  List<TableReservation> allReservations = const [];
  List<TableReservation> availabilityReservations = const [];
  bool failTodayStreamOnce = false;
  int todayStreamCalls = 0;

  TableSeatingAvailability? nextSeatingCheck;
  CustomerReservationProfile? nextProfile;
  KitchenCoverPacingStatus? nextPacing;

  final List<Map<String, dynamic>> createdCalls = [];
  final List<Map<String, dynamic>> seatCalls = [];
  final List<Map<String, dynamic>> waitCalls = [];
  final List<Map<String, dynamic>> cancelWaitCalls = [];
  final List<Map<String, dynamic>> completeCalls = [];
  final List<Map<String, dynamic>> overrideCompleteCalls = [];
  final List<Map<String, dynamic>> noShowCalls = [];
  final List<Map<String, dynamic>> cancelCalls = [];
  final List<Map<String, dynamic>> cancelSeatingCalls = [];
  final List<Map<String, dynamic>> relocateCalls = [];

  @override
  Stream<List<TableReservation>> streamTodayReservations(String branchId) {
    todayStreamCalls++;
    if (failTodayStreamOnce) {
      failTodayStreamOnce = false;
      return Stream<List<TableReservation>>.error(
        StateError('Simulated Firestore stream drop'),
      );
    }
    return Stream<List<TableReservation>>.value(todayReservations);
  }

  @override
  Stream<List<TableReservation>> streamUpcomingReservations(String branchId) =>
      Stream<List<TableReservation>>.value(upcomingReservations);

  @override
  Stream<List<TableReservation>> streamAllReservations(String branchId) =>
      Stream<List<TableReservation>>.value(allReservations);

  @override
  Stream<List<TableReservation>> streamActiveReservationsForDate(
    String branchId,
    DateTime date,
  ) =>
      Stream<List<TableReservation>>.value(availabilityReservations);

  @override
  Future<Map<String, dynamic>> getAvailableTables(String branchId) async =>
      tables;

  @override
  Future<CustomerReservationProfile> getCustomerReservationProfile({
    required String branchId,
    required String phone,
  }) async =>
      nextProfile ?? CustomerReservationProfile.empty(phone);

  @override
  Future<KitchenCoverPacingStatus> checkKitchenCoverPacing({
    required String branchId,
    required DateTime slot,
    required int partySize,
    int? customMaxCovers,
  }) async =>
      nextPacing ??
      KitchenCoverPacingStatus(
        slot: slot,
        bookedCovers: 0,
        maxCoversAllowed: 16,
        isThrottled: false,
        remainingCapacity: 16,
        message: 'Kitchen pacing normal (0/16 booked).',
      );

  @override
  Future<String> createReservation({
    required String branchId,
    required String tableId,
    required String tableName,
    List<String>? tableIds,
    List<String>? tableNames,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime dateTime,
    String? notes,
    required String createdBy,
    int durationMinutes = ReservationService.defaultDurationMinutes,
    bool bypassKitchenPacing = false,
  }) async {
    createdCalls.add({
      'branchId': branchId,
      'tableId': tableId,
      'tableName': tableName,
      'customerName': customerName,
      'customerPhone': customerPhone,
      'partySize': partySize,
      'dateTime': dateTime,
      'notes': notes,
      'createdBy': createdBy,
    });
    return 'res_created_1';
  }

  @override
  Future<TableSeatingAvailability> checkTableAvailabilityForSeating({
    required String branchId,
    required String tableId,
    required String reservationId,
    List<String>? tableIds,
  }) async =>
      nextSeatingCheck ??
      TableSeatingAvailability(
        isAvailable: true,
        status: 'available',
        tableName: tableId,
      );

  @override
  Future<ReservationActionResult> seatReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? overrideTableId,
    String? overrideTableName,
    String? handledBy,
  }) async {
    seatCalls.add({
      'reservationId': reservationId,
      'tableId': tableId,
      'overrideTableId': overrideTableId,
      'overrideTableName': overrideTableName,
      'handledBy': handledBy,
    });
    return ReservationActionResult(
      status: ReservationStatus.seated,
      message:
          'Seated at ${overrideTableName ?? tableId}.',
    );
  }

  @override
  Future<ReservationActionResult> markGuestWaiting({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
    String? note,
  }) async {
    waitCalls.add({'reservationId': reservationId, 'tableId': tableId});
    return const ReservationActionResult(
      status: ReservationStatus.upcoming,
      message: 'Guest marked as waiting.',
    );
  }

  @override
  Future<ReservationActionResult> cancelGuestWaiting({
    required String branchId,
    required String reservationId,
    String? handledBy,
  }) async {
    cancelWaitCalls.add({'reservationId': reservationId});
    return const ReservationActionResult(
      status: ReservationStatus.upcoming,
      message: 'Wait status cleared.',
    );
  }

  @override
  Future<ReservationActionResult> completeReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
    String? reason,
  }) async {
    completeCalls.add({'reservationId': reservationId, 'tableId': tableId});
    return const ReservationActionResult(
      status: ReservationStatus.completed,
      message: 'Reservation completed.',
    );
  }

  @override
  Future<ReservationActionResult> completeReservationOverride({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
    String? reason,
  }) async {
    overrideCompleteCalls.add({'reservationId': reservationId});
    return const ReservationActionResult(
      status: ReservationStatus.completed,
      message: 'Reservation marked as completed.',
    );
  }

  @override
  Future<ReservationActionResult> markNoShow({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
  }) async {
    noShowCalls.add({'reservationId': reservationId});
    return const ReservationActionResult(
      status: ReservationStatus.noShow,
      message: 'Marked as no show.',
    );
  }

  @override
  Future<ReservationActionResult> cancelReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
  }) async {
    cancelCalls.add({'reservationId': reservationId});
    return const ReservationActionResult(
      status: ReservationStatus.cancelled,
      message: 'Reservation cancelled.',
    );
  }

  @override
  Future<ReservationActionResult> cancelSeatedReservation({
    required String branchId,
    required String reservationId,
    required String tableId,
    String? handledBy,
  }) async {
    cancelSeatingCalls.add({'reservationId': reservationId});
    return const ReservationActionResult(
      status: ReservationStatus.cancelled,
      message: 'Seating cancelled.',
    );
  }

  @override
  Future<ReservationActionResult> relocateSeatedReservation({
    required String branchId,
    required String reservationId,
    required String fromTableId,
    required String toTableId,
    required String handledBy,
    String? reason,
  }) async {
    relocateCalls.add({
      'reservationId': reservationId,
      'fromTableId': fromTableId,
      'toTableId': toTableId,
      'handledBy': handledBy,
    });
    return ReservationActionResult(
      status: ReservationStatus.seated,
      message: 'Reservation relocated to $toTableId.',
    );
  }
}

TableReservation _sampleReservation({
  String id = 'res_1',
  String tableId = 't1',
  String tableName = 'Table 1',
  List<String> tableIds = const [],
  List<String> tableNames = const [],
  String customerName = 'Alice Guest',
  String? customerPhone = '55112233',
  int partySize = 4,
  DateTime? dateTime,
  ReservationStatus status = ReservationStatus.upcoming,
  bool guestWaiting = false,
  DateTime? guestArrivedAt,
  String bookingType = 'reservation',
  String? bookingId,
  int setupBufferMinutes = 0,
}) {
  final now = TimeUtils.nowQatar();
  return TableReservation(
    id: id,
    tableId: tableId,
    tableName: tableName,
    tableIds: tableIds,
    tableNames: tableNames,
    customerName: customerName,
    customerPhone: customerPhone,
    partySize: partySize,
    dateTime: dateTime ?? now.add(const Duration(hours: 2)),
    status: status,
    createdBy: 'cashier_1',
    createdAt: now.subtract(const Duration(hours: 1)),
    guestWaiting: guestWaiting,
    guestArrivedAt: guestArrivedAt,
    bookingType: bookingType,
    bookingId: bookingId,
    setupBufferMinutes: setupBufferMinutes,
  );
}

Future<void> _pumpPanel(
  WidgetTester tester, {
  required _FakeReservationService service,
  _StubPosService? posService,
  Size viewport = const Size(1280, 820),
  void Function(String, String, int)? onSeatReservation,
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
      ],
      child: MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
        ),
        home: TouchKeyboardHost(
          child: TableReservationPanel(
            service: service,
            onSeatReservation: onSeatReservation,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
}

Future<void> _teardownPanel(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 450));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = _FakeFirebasePlatform();
  TimeUtils.initialize();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Model & Service Audit Guards', () {
    test('ReservationTimeSlots generates 25 restaurant-timezone slots 11 AM - 11 PM', () {
      final date = DateTime(2026, 12, 20);
      final slots = ReservationTimeSlots.getSlotsForDate(date);
      expect(slots.length, 25);
      expect(slots.first.hour, 11);
      expect(slots.first.minute, 0);
      expect(slots.last.hour, 23);
      expect(slots.last.minute, 0);
    });

    test('TableReservation.formatTableHeading prevents duplicate Table prefix', () {
      expect(TableReservation.formatTableHeading('Table 1'), 'Table 1');
      expect(TableReservation.formatTableHeading('1'), 'Table 1');
      expect(
        TableReservation.formatTableHeading('Tables T1 + T2'),
        'Tables T1 + T2',
      );
      expect(TableReservation.formatTableHeading(''), 'Table');
    });

    test('ReservationService.extractLockTableId preserves underscores and decodes IDs', () {
      expect(
        ReservationService.extractLockTableId('vip_table_1_1760000000000'),
        'vip_table_1',
      );
      expect(
        ReservationService.extractLockTableId('T%202_1760000000000'),
        'T 2',
      );
      expect(
        ReservationService.extractLockTableId('tableA_1760000000000'),
        'tableA',
      );
    });

    test('setupStartDisplay reflects lock setup start when setupBufferMinutes > 0', () {
      final lockStart = TimeUtils.restaurantDateTime(2026, 12, 20, 17, 30);
      final res = _sampleReservation(
        dateTime: lockStart,
        setupBufferMinutes: 30,
      );
      expect(res.setupStartDisplay, '5:30 PM');
    });
  });

  group('TableReservationPanel Layout, Form, TouchKeyboard & Live Features', () {
    testWidgets('No branch selected shows empty branch guard', (tester) async {
      final service = _FakeReservationService();
      final pos = _StubPosService()..stubBranchId = '';
      await _pumpPanel(tester, service: service, posService: pos);

      expect(find.text('No branch selected'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _teardownPanel(tester);
    });

    testWidgets('Renders cleanly at 1024x768 split pane and 800x768 compact layout without overflow', (tester) async {
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'Table 1', 'seats': 4, 'status': 'available'},
          't2': {'name': 'Patio 2', 'capacity': 6, 'status': 'available'},
        }
        ..todayReservations = [_sampleReservation()];

      await _pumpPanel(
        tester,
        service: service,
        viewport: const Size(1024, 768),
      );
      expect(find.text('New Reservation'), findsOneWidget);
      expect(find.text('Alice Guest'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _teardownPanel(tester);

      await _pumpPanel(
        tester,
        service: service,
        viewport: const Size(800, 768),
      );
      expect(find.text('New Reservation'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Alice Guest'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Alice Guest'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _teardownPanel(tester);
    });

    testWidgets('TouchKeyboard inserts phone digits, displays CRM VIP banner, and Reset clears & hides keyboard', (tester) async {
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'Table 1', 'seats': 4, 'status': 'available'},
        }
        ..nextProfile = const CustomerReservationProfile(
          phone: '55112233',
          totalBookings: 6,
          completedCount: 5,
          noShowCount: 0,
          cancelledCount: 1,
          noShowRate: 0.0,
          isVip: true,
          isHighRiskNoShow: false,
        );

      await _pumpPanel(tester, service: service);

      // Tap Customer Name and verify TouchKeyboard opens
      await tester.tap(find.widgetWithText(TextFormField, 'e.g. John Smith'));
      await tester.pumpAndSettle();
      expect(find.byType(PosTouchQwertyKeyboard), findsOneWidget);

      // Enter text into Name & Phone
      await tester.enterText(
        find.widgetWithText(TextFormField, 'e.g. John Smith'),
        'Zaid Tariq',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Optional'),
        '55112233',
      );
      await tester.pump(const Duration(milliseconds: 420));

      expect(find.textContaining('VIP guest'), findsOneWidget);
      expect(find.textContaining('5 completed visits'), findsOneWidget);

      // Tap Reset button
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();

      expect(find.text('Zaid Tariq'), findsNothing);
      expect(find.textContaining('VIP guest'), findsNothing);
      expect(find.byType(PosTouchQwertyKeyboard), findsNothing);
      expect(tester.takeException(), isNull);
      await _teardownPanel(tester);
    });

    testWidgets('Party size +/- updates count and triggers kitchen pacing warning banner', (tester) async {
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'Table 1', 'seats': 4, 'status': 'available'},
        }
        ..nextPacing = KitchenCoverPacingStatus(
          slot: TimeUtils.nowQatar().add(const Duration(hours: 2)),
          bookedCovers: 15,
          maxCoversAllowed: 16,
          isThrottled: true,
          remainingCapacity: 1,
          message: 'Kitchen slot over capacity: 15 covers already booked (max 16 per slot).',
        );

      await _pumpPanel(tester, service: service);

      // Increment party size from 2 to 3
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('3 guests'), findsOneWidget);
      expect(find.textContaining('Kitchen slot over capacity'), findsOneWidget);

      // Decrement party size back to 2 and 1
      await tester.tap(find.byIcon(Icons.remove_rounded));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('2 guests'), findsOneWidget);

      await _teardownPanel(tester);
    });

    testWidgets('Validates name & table, and submits Create Reservation successfully', (tester) async {
      final tomorrow = TimeUtils.nowQatar().add(const Duration(days: 1));
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'VIP 1', 'seatCount': '6 seats', 'status': 'available'},
          't_small': {'name': 'Small 2', 'seats': 2, 'status': 'available'},
        };

      await _pumpPanel(tester, service: service);

      // Tapping Create with empty name shows 'Required'
      await tester.tap(find.text('Create Reservation'));
      await tester.pumpAndSettle();
      expect(find.text('Required'), findsOneWidget);

      // Fill name, select Tomorrow so slots are guaranteed in future
      await tester.enterText(
        find.widgetWithText(TextFormField, 'e.g. John Smith'),
        'Tariq Mansoor',
      );
      await tester.tap(find.text('Tomorrow'));
      await tester.pump(const Duration(milliseconds: 100));

      // Increase party size to 4 -> 'Small 2' (2 seats) cannot fit party of 4
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('4 guests'), findsOneWidget);

      // Select 'VIP 1' from dropdown
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('VIP 1').last);
      await tester.pumpAndSettle();

      // Create reservation
      await tester.tap(find.text('Create Reservation'));
      await tester.pumpAndSettle();

      expect(service.createdCalls.length, 1);
      expect(service.createdCalls.first['customerName'], 'Tariq Mansoor');
      expect(service.createdCalls.first['tableId'], 't1');
      expect(service.createdCalls.first['partySize'], 4);
      expect(
        (service.createdCalls.first['dateTime'] as DateTime).day,
        tomorrow.day,
      );
      expect(find.textContaining('Reservation created for Tariq Mansoor'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _teardownPanel(tester);
    });
  });

  group('Reservation List, Search, Filter, Error Retry & Tabs', () {
    testWidgets('Stream error displays Retry button and recovers stream on tap', (tester) async {
      final service = _FakeReservationService()
        ..failTodayStreamOnce = true
        ..todayReservations = [_sampleReservation(customerName: 'Recovered Guest')];

      await _pumpPanel(tester, service: service);

      expect(find.textContaining('Could not load reservations'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Recovered Guest'), findsOneWidget);
      expect(service.todayStreamCalls, 2);
      await _teardownPanel(tester);
    });

    testWidgets('Search bar, Clear Filters, Status Chips, and Tabs filter reservations properly', (tester) async {
      final now = TimeUtils.nowQatar();
      final service = _FakeReservationService()
        ..todayReservations = [
          _sampleReservation(
            id: 'r_up',
            customerName: 'Nadia Upcoming',
            customerPhone: '50001111',
            tableName: 'Table A',
            status: ReservationStatus.upcoming,
          ),
          _sampleReservation(
            id: 'r_wait',
            tableId: 't2',
            tableName: 'Patio 2',
            customerName: 'Omar Waiting',
            customerPhone: '50002222',
            status: ReservationStatus.upcoming,
            guestWaiting: true,
            guestArrivedAt: now.subtract(const Duration(minutes: 5)),
          ),
          _sampleReservation(
            id: 'r_seat',
            tableId: 't3',
            tableName: 'Booth 3',
            customerName: 'Laila Seated',
            customerPhone: '50003333',
            status: ReservationStatus.seated,
            dateTime: now.subtract(const Duration(minutes: 30)),
          ),
          _sampleReservation(
            id: 'r_done',
            tableId: 't4',
            tableName: 'Table D',
            customerName: 'Karim Done',
            customerPhone: '50004444',
            status: ReservationStatus.completed,
            dateTime: now.subtract(const Duration(hours: 2)),
          ),
        ]
        ..upcomingReservations = [
          _sampleReservation(
            id: 'r_fut',
            customerName: 'Future VIP',
            dateTime: now.add(const Duration(days: 2)),
          ),
        ];

      await _pumpPanel(tester, service: service);

      // Filter chip: Waiting
      await tester.tap(find.text('Waiting'));
      await tester.pump();
      expect(find.text('Omar Waiting'), findsOneWidget);
      expect(find.text('Nadia Upcoming'), findsNothing);
      expect(find.text('Laila Seated'), findsNothing);

      // Filter chip: Seated
      await tester.tap(find.text('Seated'));
      await tester.pump();
      expect(find.text('Laila Seated'), findsOneWidget);
      expect(find.text('Omar Waiting'), findsNothing);

      // Filter chip: All -> Search non-matching query -> Clear Filters
      await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Search guest, phone, table, or booking ID...'),
        'nonexistent_guest',
      );
      await tester.pump();
      expect(find.text('No matching reservations'), findsOneWidget);

      await tester.tap(find.text('Clear Filters'));
      await tester.pump();
      expect(find.text('Nadia Upcoming'), findsOneWidget);
      expect(find.text('Laila Seated'), findsOneWidget);

      // Tab switch: Upcoming
      await tester.tap(find.widgetWithText(Tab, 'Upcoming'));
      await tester.pumpAndSettle();
      expect(find.text('Future VIP'), findsOneWidget);

      await _teardownPanel(tester);
    });
  });

  group('Reservation Card Actions, Conflict Dialogs & Guards', () {
    testWidgets('No Show is disabled during grace window and Bulk Order Cancel shows warning', (tester) async {
      final now = TimeUtils.nowQatar();
      final service = _FakeReservationService()
        ..todayReservations = [
          _sampleReservation(
            id: 'bulk_1',
            customerName: 'Corp Event',
            bookingType: 'bulk_order',
            bookingId: 'BO-77',
            dateTime: now.add(const Duration(minutes: 20)),
          ),
        ];

      await _pumpPanel(tester, service: service);

      // Tap No Show while still within grace period -> should NOT open confirm dialog
      await tester.tap(find.text('No Show'));
      await tester.pump();
      expect(find.text('Mark as No Show?'), findsNothing);

      // Tap Cancel on bulk_order reservation -> shows explicit Bulk / Event Order warning
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel Reservation?'), findsOneWidget);
      expect(find.textContaining('Bulk / Event Order (BO-77)'), findsOneWidget);

      await tester.tap(find.text('Cancel Reservation'));
      await tester.pumpAndSettle();
      expect(service.cancelCalls.length, 1);
      await _teardownPanel(tester);
    });

    testWidgets('Seat Now when occupied opens conflict dialog -> Wait marks guest waiting', (tester) async {
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'Table 1', 'seats': 4, 'status': 'occupied'},
          't2': {'name': 'Patio 2', 'seats': 6, 'status': 'available'},
        }
        ..todayReservations = [
          _sampleReservation(id: 'r1', tableId: 't1', tableName: 'Table 1'),
        ]
        ..nextSeatingCheck = const TableSeatingAvailability(
          isAvailable: false,
          status: 'occupied',
          tableName: 'Table 1',
          reason: 'Table 1 is currently occupied by Walk-in.',
        );

      await _pumpPanel(tester, service: service);

      await tester.tap(find.text('Seat Now'));
      await tester.pumpAndSettle();

      // Verify no duplicate "Table Table 1" and both conflict options exist
      expect(find.text('Table 1 is Occupied'), findsOneWidget);
      expect(find.textContaining('Table Table 1'), findsNothing);
      expect(find.text('Change Seat for Reservation'), findsOneWidget);
      expect(find.text('Wait for Seat to be Vacant'), findsOneWidget);

      await tester.tap(find.text('Wait for Seat to be Vacant'));
      await tester.pumpAndSettle();
      expect(service.waitCalls.length, 1);
      await _teardownPanel(tester);
    });

    testWidgets('Change Seat reassigns and passes clearEmail: true to PosService', (tester) async {
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'Table 1', 'seats': 4, 'status': 'occupied'},
          't2': {'name': 'VIP 2', 'seats': 6, 'status': 'available'},
        }
        ..todayReservations = [
          _sampleReservation(
            id: 'r_seat',
            tableId: 't1',
            tableName: 'Table 1',
            customerName: 'Samira K',
            customerPhone: '55998877',
          ),
        ];
      final pos = _StubPosService();
      String? seatedTableId;

      await _pumpPanel(
        tester,
        service: service,
        posService: pos,
        onSeatReservation: (tid, _, __) => seatedTableId = tid,
      );

      await tester.tap(find.text('Change Seat'));
      await tester.pumpAndSettle();

      expect(find.text('Change Seat & Seat Now'), findsOneWidget);
      expect(find.text('VIP 2'), findsOneWidget);

      await tester.tap(find.text('Seat Here'));
      await tester.pumpAndSettle();

      expect(service.seatCalls.length, 1);
      expect(service.seatCalls.first['overrideTableId'], 't2');
      expect(pos.lastCustomerName, 'Samira K');
      expect(pos.lastCustomerPhone, '55998877');
      expect(pos.lastClearEmail, isTrue);
      expect(pos.lastSelectedReservationId, 'r_seat');
      expect(seatedTableId, 't2');
      await _teardownPanel(tester);
    });

    testWidgets('Seated card Move Table blocks conflicting table and relocates cleanly to free table', (tester) async {
      final now = TimeUtils.nowQatar();
      final service = _FakeReservationService()
        ..tables = {
          't1': {'name': 'Table 1', 'seats': 4, 'status': 'occupied'},
          't2': {'name': 'Busy Soon 2', 'seats': 4, 'status': 'available'},
          't3': {'name': 'Clear Garden 3', 'seats': 6, 'status': 'available'},
        }
        ..availabilityReservations = [
          _sampleReservation(
            id: 'upcoming_on_t2',
            tableId: 't2',
            tableName: 'Busy Soon 2',
            dateTime: now.add(const Duration(minutes: 25)),
          ),
        ]
        ..todayReservations = [
          _sampleReservation(
            id: 'seated_1',
            tableId: 't1',
            tableName: 'Table 1',
            customerName: 'Hana Seated',
            partySize: 4,
            status: ReservationStatus.seated,
            dateTime: now.subtract(const Duration(minutes: 20)),
          ),
        ];

      await _pumpPanel(tester, service: service);

      expect(find.text('Open POS'), findsOneWidget);
      expect(find.text('Move Table'), findsOneWidget);

      await tester.tap(find.text('Move Table'));
      await tester.pumpAndSettle();

      expect(find.text('Move Seated Party'), findsOneWidget);
      expect(find.text('Busy Soon 2'), findsOneWidget);
      expect(find.text('Clear Garden 3'), findsOneWidget);
      expect(find.text('Reserved'), findsOneWidget);

      await tester.tap(find.text('Move Here'));
      await tester.pumpAndSettle();

      expect(service.relocateCalls.length, 1);
      expect(service.relocateCalls.first['fromTableId'], 't1');
      expect(service.relocateCalls.first['toTableId'], 't3');
      await _teardownPanel(tester);
    });

    testWidgets('showReservedTableActionDialog formats table heading without duplicating Table prefix', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showReservedTableActionDialog(
                    context: context,
                    tableName: 'Table 4',
                    hold: _sampleReservation(tableId: 't4', tableName: 'Table 4'),
                  );
                },
                child: const Text('Show Dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Show Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('Table 4 is Reserved'), findsOneWidget);
      expect(find.textContaining('Table Table 4'), findsNothing);
    });
  });
}
