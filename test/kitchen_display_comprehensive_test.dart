// ignore_for_file: depend_on_referenced_packages, subtype_of_sealed_class
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/ConnectionUtils.dart';
import 'package:mdd/Screens/pos/KitchenDisplayScreen.dart';
import 'package:mdd/Widgets/Authorization.dart';
import 'package:mdd/Widgets/BranchFilterService.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/main.dart';
import 'package:mdd/providers/kiosk_mode_provider.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_order_query_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestFirebaseApp extends FirebaseAppPlatform {
  _TestFirebaseApp()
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

class _TestFirebasePlatform extends FirebasePlatform {
  final FirebaseAppPlatform _app = _TestFirebaseApp();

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

class _FakeSnapshotMetadata implements SnapshotMetadata {
  _FakeSnapshotMetadata({this.hasPendingWrites = false});

  @override
  final bool hasPendingWrites;

  @override
  bool get isFromCache => false;
}

class _FakeDocumentReference implements DocumentReference<Map<String, dynamic>> {
  _FakeDocumentReference(this.id, this._docBuilder);

  @override
  final String id;
  final QueryDocumentSnapshot<Map<String, dynamic>> Function() _docBuilder;

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) =>
      Stream<DocumentSnapshot<Map<String, dynamic>>>.value(_docBuilder());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeQueryDocumentSnapshot
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  _FakeQueryDocumentSnapshot(
    this.id,
    this._data, {
    bool hasPendingWrites = false,
  }) : _metadata = _FakeSnapshotMetadata(hasPendingWrites: hasPendingWrites);

  @override
  final String id;
  final Map<String, dynamic> _data;
  final _FakeSnapshotMetadata _metadata;

  @override
  Map<String, dynamic> data() => Map<String, dynamic>.from(_data);

  @override
  bool get exists => true;

  @override
  SnapshotMetadata get metadata => _metadata;

  @override
  DocumentReference<Map<String, dynamic>> get reference =>
      _FakeDocumentReference(id, () => this);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeQuerySnapshot implements QuerySnapshot<Map<String, dynamic>> {
  _FakeQuerySnapshot(this.docs);

  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;

  @override
  SnapshotMetadata get metadata => _FakeSnapshotMetadata();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordedPredicate {
  final Object field;
  final Object? isEqualTo;
  final Object? arrayContains;
  final Iterable<Object?>? whereIn;
  final Object? isGreaterThanOrEqualTo;

  const _RecordedPredicate({
    required this.field,
    this.isEqualTo,
    this.arrayContains,
    this.whereIn,
    this.isGreaterThanOrEqualTo,
  });
}

class _RecordingQuery implements Query<Map<String, dynamic>> {
  _RecordingQuery({
    this.predicates = const [],
    this.limitCount,
    this.streamController,
    this.onCreateQuery,
  });

  final List<_RecordedPredicate> predicates;
  final int? limitCount;
  final StreamController<QuerySnapshot<Map<String, dynamic>>>? streamController;
  final void Function(_RecordingQuery query)? onCreateQuery;

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) {
    final next = _RecordingQuery(
      predicates: [
        ...predicates,
        _RecordedPredicate(
          field: field,
          isEqualTo: isEqualTo,
          arrayContains: arrayContains,
          whereIn: whereIn,
          isGreaterThanOrEqualTo: isGreaterThanOrEqualTo,
        ),
      ],
      limitCount: limitCount,
      streamController: streamController,
      onCreateQuery: onCreateQuery,
    );
    onCreateQuery?.call(next);
    return next;
  }

  @override
  Query<Map<String, dynamic>> limit(int limit) {
    final next = _RecordingQuery(
      predicates: predicates,
      limitCount: limit,
      streamController: streamController,
      onCreateQuery: onCreateQuery,
    );
    onCreateQuery?.call(next);
    return next;
  }

  @override
  Stream<QuerySnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) =>
      streamController?.stream ??
      Stream<QuerySnapshot<Map<String, dynamic>>>.value(
        _FakeQuerySnapshot(const []),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingCollectionReference
    implements CollectionReference<Map<String, dynamic>> {
  _RecordingCollectionReference(this.onCreateQuery, this.streamFactory);

  final void Function(_RecordingQuery query) onCreateQuery;
  final StreamController<QuerySnapshot<Map<String, dynamic>>> Function()
      streamFactory;

  @override
  CollectionReference<R> withConverter<R>({
    required FromFirestore<R> fromFirestore,
    required ToFirestore<R> toFirestore,
  }) {
    return _RecordingConvertedCollection<R>(
      onCreateQuery,
      streamFactory,
    ) as CollectionReference<R>;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingConvertedCollection<R>
    implements CollectionReference<Map<String, dynamic>> {
  _RecordingConvertedCollection(this.onCreateQuery, this.streamFactory);

  final void Function(_RecordingQuery query) onCreateQuery;
  final StreamController<QuerySnapshot<Map<String, dynamic>>> Function()
      streamFactory;

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) {
    final controller = streamFactory();
    final q = _RecordingQuery(
      predicates: [
        _RecordedPredicate(
          field: field,
          isEqualTo: isEqualTo,
          arrayContains: arrayContains,
          whereIn: whereIn,
          isGreaterThanOrEqualTo: isGreaterThanOrEqualTo,
        ),
      ],
      streamController: controller,
      onCreateQuery: onCreateQuery,
    );
    onCreateQuery(q);
    return q;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingFirestore implements FirebaseFirestore {
  final List<_RecordingQuery> leafQueries = [];
  final List<StreamController<QuerySnapshot<Map<String, dynamic>>>>
      controllers = [];

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return _RecordingCollectionReference(
      (q) => leafQueries.add(q),
      () {
        final ctrl = StreamController<QuerySnapshot<Map<String, dynamic>>>.broadcast();
        controllers.add(ctrl);
        return ctrl;
      },
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TransitionCall {
  final String orderId;
  final String action;
  final String? reason;
  final bool requestCancellationOnly;
  final bool isManagerAuthorized;
  final Map<String, dynamic>? extraUpdates;

  _TransitionCall({
    required this.orderId,
    required this.action,
    required this.reason,
    required this.requestCancellationOnly,
    required this.isManagerAuthorized,
    required this.extraUpdates,
  });
}

class _StubPosService extends ChangeNotifier implements PosService {
  final List<_TransitionCall> transitionCalls = [];
  final List<Map<String, dynamic>> itemStatusCalls = [];

  @override
  Future<String> transitionKdsOrder({
    required String orderId,
    required String action,
    String? reason,
    bool isAutoAccepted = false,
    bool requestCancellationOnly = false,
    UserScopeService? userScope,
    bool isManagerAuthorized = false,
    Map<String, dynamic>? extraUpdates,
  }) async {
    transitionCalls.add(
      _TransitionCall(
        orderId: orderId,
        action: action,
        reason: reason,
        requestCancellationOnly: requestCancellationOnly,
        isManagerAuthorized: isManagerAuthorized,
        extraUpdates: extraUpdates,
      ),
    );
    return requestCancellationOnly
        ? 'Cancellation request submitted for manager approval'
        : 'Updated';
  }

  @override
  Future<void> acceptKitchenPendingOrder({
    required String orderId,
    required UserScopeService userScope,
    bool isAutoAccepted = false,
    String? acceptedBy,
  }) async {}

  @override
  Future<void> updateKdsItemStatus({
    required String orderId,
    required int itemIndex,
    String? lineId,
    required bool completed,
    UserScopeService? userScope,
  }) async {
    itemStatusCalls.add({
      'orderId': orderId,
      'itemIndex': itemIndex,
      'lineId': lineId,
      'completed': completed,
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubUserScopeService extends ChangeNotifier implements UserScopeService {
  _StubUserScopeService({
    this.stubRole = 'chef',
    this.stubBranchIds = const ['branch_1'],
  });

  String stubRole;
  List<String> stubBranchIds;

  @override
  String get role => stubRole;

  @override
  List<String> get branchIds => stubBranchIds;

  @override
  bool get isSuperAdmin => false;

  @override
  bool get isDevAdmin => false;

  @override
  String get staffDocumentId => 'staff_1';

  @override
  String get userIdentifier => 'staff@restaurant.com';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubBranchFilterService extends ChangeNotifier
    implements BranchFilterService {
  _StubBranchFilterService({String? initialBranchId})
      : _selected = initialBranchId;

  String? _selected;

  @override
  String? get selectedBranchId => _selected;

  @override
  String? effectiveSelectedBranchId(List<String> branchIds) {
    if (_selected != null && branchIds.contains(_selected)) return _selected;
    return branchIds.isNotEmpty ? branchIds.first : null;
  }

  @override
  String getBranchName(String branchId) => 'Branch $branchId';

  @override
  Future<void> loadBranchNames(List<String> branchIds) async {}

  @override
  void selectBranch(String? branchId) {
    _selected = branchId;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubConnectivityService extends ChangeNotifier
    implements ConnectivityService {
  @override
  bool get isOnline => true;

  @override
  bool get isOffline => false;

  @override
  bool get isChecking => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubKioskModeProvider extends ChangeNotifier
    implements KioskModeProvider {
  _StubKioskModeProvider({this.stubKioskModeActive = false});

  final bool stubKioskModeActive;

  @override
  bool get isKioskUser => false;

  @override
  bool get isKioskModeActive => stubKioskModeActive;

  @override
  bool get isBrowserFullscreenSupported => false;

  @override
  bool get isBrowserFullscreen => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubAuthService implements AuthService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = _TestFirebasePlatform();

  setUp(() {
    SharedPreferences.setMockInitialValues({'kds_sound_enabled': true});
  });

  group('PosOrderQueryService Multi-Branch & Stream Settlement', () {
    test(
        'kitchenOrdersStream splits multi-branch queries per branch without arrayContainsAny+whereIn and deduplicates merged results',
        () async {
      final fakeFirestore = _RecordingFirestore();
      final partialErrors = <Object>[];
      final stream = PosOrderQueryService.kitchenOrdersStream(
        branchIds: const ['b1', 'b2'],
        dateStart: DateTime.utc(2026, 12, 16, 0, 0),
        firestore: fakeFirestore,
        onPartialError: (e, _) => partialErrors.add(e),
      );

      // 2 branches x (2 active chunks x (Q1 + Q1_stale) + 2 history chunks) = 12 controllers
      expect(fakeFirestore.controllers.length, equals(12));

      // Verify leaf queries never combine arrayContainsAny with whereIn and bound Q1_stale
      final hasIllegalArrayContainsAny = fakeFirestore.leafQueries.any(
        (q) => q.predicates.any((p) => p.field == 'branchIds' && p.arrayContains == null),
      );
      expect(hasIllegalArrayContainsAny, isFalse);
      final limitedQueries = fakeFirestore.leafQueries
          .where((q) => q.limitCount == 150)
          .toList();
      expect(limitedQueries.length, equals(4));

      final emissions = <List<QueryDocumentSnapshot<Map<String, dynamic>>>>[];
      final sub = stream.listen(emissions.add);

      // Emit 11 controllers only -> merged stream waits until all 12 settle
      fakeFirestore.controllers[0].add(_FakeQuerySnapshot([
        _FakeQueryDocumentSnapshot('ord_1', {'status': 'preparing'}),
      ]));
      fakeFirestore.controllers[1].add(_FakeQuerySnapshot([
        _FakeQueryDocumentSnapshot('ord_1', {'status': 'preparing'}),
        _FakeQueryDocumentSnapshot('ord_2', {'status': 'served'}),
      ]));
      for (int i = 2; i < 11; i++) {
        fakeFirestore.controllers[i].add(_FakeQuerySnapshot(const []));
      }
      await Future<void>.delayed(Duration.zero);
      expect(emissions, isEmpty,
          reason: 'Must wait for all sub-queries initial settlement');

      // 12th query settles -> emits deduplicated ord_1 + ord_2 + ord_3
      fakeFirestore.controllers[11].add(_FakeQuerySnapshot([
        _FakeQueryDocumentSnapshot('ord_3', {'status': 'pickedUp'}),
      ]));
      await Future<void>.delayed(Duration.zero);
      expect(emissions.length, equals(1));
      expect(
        emissions.first.map((d) => d.id).toList(),
        unorderedEquals(['ord_1', 'ord_2', 'ord_3']),
      );

      // Partial error while other docs remain -> calls onPartialError without crashing stream
      fakeFirestore.controllers[2].addError(Exception('transient error'));
      await Future<void>.delayed(Duration.zero);
      expect(partialErrors.length, equals(1));

      await sub.cancel();
      for (final c in fakeFirestore.controllers) {
        await c.close();
      }
    });

    test('mergeQueryStreams surfaces error when all sub-queries fail with empty docs',
        () async {
      final c1 = StreamController<QuerySnapshot<Map<String, dynamic>>>();
      final c2 = StreamController<QuerySnapshot<Map<String, dynamic>>>();
      final q1 = _RecordingQuery(streamController: c1);
      final q2 = _RecordingQuery(streamController: c2);

      final errors = <Object>[];
      final emissions = <List<QueryDocumentSnapshot<Map<String, dynamic>>>>[];
      final sub = PosOrderQueryService.mergeQueryStreams([q1, q2]).listen(
        emissions.add,
        onError: errors.add,
      );

      c1.addError(Exception('permission-denied'));
      c2.add(_FakeQuerySnapshot(const []));
      await Future<void>.delayed(Duration.zero);

      expect(emissions, isEmpty);
      expect(errors.length, equals(1));

      await sub.cancel();
      await c1.close();
      await c2.close();
    });
  });

  group('PosOrderLifecycle KDS Actions, Qatar TZ, Aggregator & Payment', () {
    test('Unpaid card/online Takeaway and Pickup block completion behind AWAITING PAYMENT',
        () {
      for (final type in const ['takeaway', 'pickup']) {
        final action = PosOrderLifecycle.kdsPrimaryAction({
          'status': AppConstants.statusPrepared,
          'orderStatus': AppConstants.statusPrepared,
          'Order_type': type,
          'paymentMethod': 'card',
          'isPaid': false,
          'paymentStatus': 'unpaid',
        });
        expect(action, isNotNull);
        expect(action!['label'], equals('AWAITING PAYMENT'));
        expect(action['nextStatus'], isEmpty);
        expect(action['state'], equals('disabled'));
      }
    });

    test('Delivery statusRiderAssigned yields HAND TO RIDER when riderId is assigned and AWAITING RIDER otherwise', () {
      final assignedAction = PosOrderLifecycle.kdsPrimaryAction({
        'status': AppConstants.statusRiderAssigned,
        'orderStatus': AppConstants.statusRiderAssigned,
        'Order_type': 'delivery',
        'paymentMethod': 'cod',
        'riderId': 'rider_1',
      });
      expect(assignedAction, isNotNull);
      expect(assignedAction!['label'], equals('HAND TO RIDER'));
      expect(assignedAction['nextStatus'], equals(AppConstants.statusPickedUp));

      final unassignedAction = PosOrderLifecycle.kdsPrimaryAction({
        'status': AppConstants.statusRiderAssigned,
        'orderStatus': AppConstants.statusRiderAssigned,
        'Order_type': 'delivery',
        'paymentMethod': 'cod',
      });
      expect(unassignedAction!['label'], equals('AWAITING RIDER'));
      expect(unassignedAction['state'], equals('disabled'));
    });

    test('Aggregator third-party rider config routes ready delivery to aggregator handoff',
        () {
      const talabatConfig = AggregatorConfig(
        id: 'agg_talabat',
        name: 'Talabat',
        sourceKey: 'talabat',
        isActive: true,
        isBuiltIn: true,
        commissionPercent: 18,
        commissionPerOrder: 0,
        riderRatePerDelivery: 0,
        riderMode: 'aggregator',
      );
      final action = PosOrderLifecycle.kdsPrimaryAction(
        {
          'status': AppConstants.statusPrepared,
          'orderStatus': AppConstants.statusPrepared,
          'Order_type': 'talabat',
          'source': 'talabat',
          'isPaid': true,
        },
        aggregatorConfigs: const [talabatConfig],
      );
      expect(action, isNotNull);
      expect(action!['nextStatus'], equals(AppConstants.statusPickedUp));
    });

    test('Aggregator order suppresses 20s auto-accept unless autoAcceptEnabled is true',
        () {
      final past = DateTime.now().toUtc().subtract(const Duration(seconds: 30));
      expect(
        PosOrderLifecycle.shouldAutoAcceptPending({
          'status': AppConstants.statusPending,
          'isAggregatorOrder': true,
          'timestamp': Timestamp.fromDate(past),
        }),
        isFalse,
      );
      expect(
        PosOrderLifecycle.shouldAutoAcceptPending({
          'status': AppConstants.statusPending,
          'isAggregatorOrder': true,
          'autoAcceptEnabled': true,
          'timestamp': Timestamp.fromDate(past),
        }),
        isTrue,
      );
    });

    test('Qatar UTC+3 scheduled parsing, isDueForKitchen, isStaleOrder, and paidAmountFromData',
        () {
      // 2026-12-16 18:00 Qatar == 2026-12-16 15:00 UTC
      final data = {
        'status': AppConstants.statusPending,
        'Order_type': 'dine_in',
        'tableName': 'T1',
        'restaurantEventDate': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 10, 0)),
        'eventTime': '18:00',
        'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 8, 0)),
      };

      final scheduled = PosOrderLifecycle.scheduledTimeFromData(data);
      expect(scheduled, isNotNull);
      expect(scheduled!.toUtc(), equals(DateTime.utc(2026, 12, 16, 15, 0)));

      // At 13:45 UTC (16:45 Qatar), 75m before 18:00 -> still future-scheduled (> 60m default lead)
      expect(
        PosOrderLifecycle.isFutureScheduled(
          data,
          now: DateTime.utc(2026, 12, 16, 13, 45),
        ),
        isTrue,
      );
      // At 14:40 UTC (17:40 Qatar), 20m before 18:00 -> due for kitchen
      expect(
        PosOrderLifecycle.isDueForKitchen(
          data,
          now: DateTime.utc(2026, 12, 16, 14, 40),
        ),
        isTrue,
      );
      // Even though created at 08:00 UTC (7h earlier), must NOT be stale before scheduled event + 4h
      expect(
        PosOrderLifecycle.isStaleOrder(
          data,
          now: DateTime.utc(2026, 12, 16, 15, 10),
        ),
        isFalse,
      );
      // 5 hours after scheduled time -> stale
      expect(
        PosOrderLifecycle.isStaleOrder(
          data,
          now: DateTime.utc(2026, 12, 16, 20, 0),
        ),
        isTrue,
      );

      // paidAmountFromData skips failed/cancelled/voided/refunded payment entries
      expect(
        PosOrderLifecycle.paidAmountFromData({
          'payments': [
            {'amount': 20.0, 'status': 'failed'},
            {'amount': 15.0, 'status': 'voided'},
            {'amount': 35.0, 'status': 'paid'},
          ],
        }),
        equals(35.0),
      );
    });
  });

  group('PosFirestoreMutationService KDS Transitions & Auth', () {
    const chefActor = PosMutationActor(
      id: 'chef_1',
      uid: 'chef_1',
      name: 'Chef',
      role: 'chef',
      branchIds: ['branch_1'],
      isManager: false,
      isSuperAdmin: false,
    );
    const managerActor = PosMutationActor(
      id: 'mgr_1',
      uid: 'mgr_1',
      name: 'Manager',
      role: 'manager',
      branchIds: ['branch_1'],
      isManager: true,
      isSuperAdmin: false,
    );

    test('Recall to statusPreparing deletes timestamps.prepared and timestamps.served',
        () {
      final update = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: {
          'status': AppConstants.statusServed,
          'orderStatus': AppConstants.statusServed,
          'Order_type': 'dine_in',
          'items': [
            {'name': 'Dish 1', 'quantity': 1, 'kdsCompleted': true},
          ],
        },
        action: AppConstants.statusPreparing,
        actor: chefActor,
      );
      expect(update['status'], equals(AppConstants.statusPreparing));
      expect(update['timestamps.prepared'], isA<FieldValue>());
      expect(update['timestamps.served'], isA<FieldValue>());
    });

    test('Manager-only KDS cancellation approval & force_cancel reject non-managers',
        () {
      for (final action in const [
        '__kds_approve_cancellation__',
        '__kds_reject_cancellation__',
        'force_cancel',
      ]) {
        expect(
          () => PosFirestoreMutationService.kdsTransitionUpdateForTesting(
            data: {
              'status': AppConstants.statusPreparing,
              'items': [
                {'name': 'Dish', 'quantity': 1},
              ],
            },
            action: action,
            actor: chefActor,
            reason: 'Test',
          ),
          throwsA(isA<StateError>()),
        );
      }

      final approved = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: {
          'status': AppConstants.statusPreparing,
          'items': [
            {'name': 'Dish', 'quantity': 1},
          ],
        },
        action: '__kds_approve_cancellation__',
        actor: managerActor,
      );
      expect(approved['status'], equals(AppConstants.statusCancelled));
    });
  });

  group('OdooKdsCard Widget Coverage', () {
    Widget buildCardApp({
      required Map<String, dynamic> data,
      required _StubUserScopeService userScope,
      required _StubPosService posService,
      Future<void> Function(String)? onStatusUpdate,
      Future<bool> Function(
        BuildContext,
        DocumentSnapshot<Map<String, dynamic>>, {
        int? targetRound,
        bool forceReprint,
      })? printKotFn,
      ThemeData? theme,
    }) {
      final doc = _FakeQueryDocumentSnapshot('card_ord_1', data);
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<UserScopeService>.value(value: userScope),
          ChangeNotifierProvider<PosService>.value(value: posService),
        ],
        child: MaterialApp(
          theme: theme ??
              ThemeData.light().copyWith(
                extensions: [
                  AppThemeColors.light(AppThemeColors.defaultPrimary),
                ],
              ),
          home: Scaffold(
            body: SizedBox(
              width: 440,
              height: 680,
              child: OdooKdsCard(
                orderDoc: doc,
                isDuplicate: false,
                isProcessing: false,
                now: DateTime.utc(2026, 12, 16, 12, 0),
                onStatusUpdate: onStatusUpdate ?? (_) async {},
                onTap: () {},
                printKotFn: printKotFn,
                isGrid: true,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets(
        'Renders fallback notes/specialInstructions, menuItemName, qty 100+, allergens, removals, and addOns without clipping',
        (tester) async {
      final scope = _StubUserScopeService();
      final pos = _StubPosService();
      await tester.pumpWidget(buildCardApp(
        userScope: scope,
        posService: pos,
        data: {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'dine_in',
          'tableName': 'Table 10',
          'notes': '',
          'specialInstructions': 'Ring bell twice',
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 50)),
          'items': [
            {
              'menuItemName': 'Chicken Wings',
              'qty': 105,
              'allergens': ['Peanut', 'Dairy'],
              'removals': ['Onion'],
              'addOns': [
                {'name': 'Extra Garlic'},
              ],
            },
          ],
        },
      ));
      await tester.pump();

      expect(find.textContaining('Ring bell twice'), findsOneWidget);
      expect(find.text('105x'), findsOneWidget);
      expect(find.text('Chicken Wings'), findsOneWidget);
      expect(find.textContaining('ALLERGY: Peanut, Dairy'), findsOneWidget);
      expect(find.textContaining('NO: Onion'), findsOneWidget);
      expect(find.text('Extra Garlic'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Disabled AWAITING PAYMENT keeps Request button visible; Print KOT false shows error snackbar',
        (tester) async {
      final scope = _StubUserScopeService(stubRole: 'chef');
      final pos = _StubPosService();
      bool printReturnValue = false;

      await tester.pumpWidget(buildCardApp(
        userScope: scope,
        posService: pos,
        printKotFn: (_, __, {targetRound, forceReprint = false}) async =>
            printReturnValue,
        data: {
          'status': AppConstants.statusPrepared,
          'orderStatus': AppConstants.statusPrepared,
          'Order_type': 'takeaway',
          'paymentMethod': 'card',
          'isPaid': false,
          'paymentStatus': 'unpaid',
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 50)),
          'items': [
            {'name': 'Noodles', 'quantity': 1},
          ],
        },
      ));
      await tester.pump();

      expect(find.text('AWAITING PAYMENT'), findsOneWidget);
      expect(find.text('Request'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.print));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not print KOT — check printer connection'),
        findsOneWidget,
      );

      printReturnValue = true;
      await tester.tap(find.byIcon(Icons.print));
      await tester.pumpAndSettle();
      expect(find.text('KOT sent to printer'), findsOneWidget);
    });

    testWidgets(
        'Critically stale (>= 24h) order opens confirmation dialog before executing action and renders cleanly in dark mode',
        (tester) async {
      final scope = _StubUserScopeService(stubRole: 'manager');
      final pos = _StubPosService();
      final actions = <String>[];

      await tester.pumpWidget(buildCardApp(
        userScope: scope,
        posService: pos,
        onStatusUpdate: (a) async => actions.add(a),
        theme: ThemeData.dark().copyWith(
          extensions: [AppThemeColors.dark(AppThemeColors.defaultPrimary)],
        ),
        data: {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'takeaway',
          'isPaid': false,
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 15, 10, 0)),
          'items': [
            {'name': 'Spring Rolls', 'quantity': 2},
          ],
        },
      ));
      await tester.pump();

      // _BlinkingDot repeats indefinitely on critically stale cards, so advance frames explicitly instead of pumpAndSettle.
      await tester.pump();
      expect(find.text('Force Cancel (Stale)'), findsOneWidget);
      await tester.tap(find.text('Force Cancel (Stale)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Force Cancel Stale Order?'), findsOneWidget);
      expect(actions, isEmpty);

      await tester.tap(find.text('Force Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(actions, equals(['__kds_force_stale_cancel__']));
      expect(tester.takeException(), isNull);
    });
  });

  group('KitchenDisplayScreen End-to-End Widget & Workflow Tests', () {
    Future<void> pumpKdsScreen(
      WidgetTester tester, {
      required Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
          ordersStream,
      required _StubUserScopeService userScope,
      required _StubBranchFilterService branchFilter,
      required _StubPosService posService,
      Future<bool> Function({bool isAggregator})? onPlaySoundOverride,
      DateTime Function()? nowBuilder,
      bool isKioskModeActive = false,
      bool isDark = false,
      Size size = const Size(1280, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PosService>.value(value: posService),
            ChangeNotifierProvider<UserScopeService>.value(value: userScope),
            ChangeNotifierProvider<BranchFilterService>.value(
                value: branchFilter),
            ChangeNotifierProvider<ConnectivityService>(
                create: (_) => _StubConnectivityService()),
            ChangeNotifierProvider<KioskModeProvider>(
                create: (_) => _StubKioskModeProvider(
                    stubKioskModeActive: isKioskModeActive)),
            Provider<AuthService>(create: (_) => _StubAuthService()),
          ],
          child: MaterialApp(
            theme: isDark
                ? ThemeData.dark().copyWith(
                    extensions: [
                      AppThemeColors.dark(AppThemeColors.defaultPrimary),
                    ],
                  )
                : ThemeData.light().copyWith(
                    extensions: [
                      AppThemeColors.light(AppThemeColors.defaultPrimary),
                    ],
                  ),
            home: KitchenDisplayScreen(
              enableAudio: false,
              onPlaySoundOverride: onPlaySoundOverride,
              nowBuilder: nowBuilder ?? () => DateTime.utc(2026, 12, 16, 12, 0),
              aggregatorConfigsStream:
                  Stream<List<AggregatorConfig>>.value(const []),
              ordersStreamBuilder: (_, __) => ordersStream,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets(
        'Desktop shows multi-branch selector when user has >1 branch; Search opens TouchKeyboard and filters cards',
        (tester) async {
      final scope = _StubUserScopeService(
        stubRole: 'chef',
        stubBranchIds: const ['b1', 'b2'],
      );
      final branchFilter = _StubBranchFilterService(initialBranchId: 'b1');
      final pos = _StubPosService();
      final ctrl =
          StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
              .broadcast();
      addTearDown(ctrl.close);

      await pumpKdsScreen(
        tester,
        ordersStream: ctrl.stream,
        userScope: scope,
        branchFilter: branchFilter,
        posService: pos,
        isKioskModeActive: true,
      );

      ctrl.add([
        _FakeQueryDocumentSnapshot('o1', {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'dine_in',
          'tableName': 'Table Alpha',
          'orderNumber': 101,
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 55)),
          'items': [
            {'name': 'Kebab Platter', 'quantity': 1},
          ],
        }),
        _FakeQueryDocumentSnapshot('o2', {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'takeaway',
          'orderNumber': 102,
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 56)),
          'items': [
            {'name': 'Mango Shake', 'quantity': 1},
          ],
        }),
      ]);
      await tester.pump();
      await tester.pump();

      expect(find.text('Branch b1'), findsOneWidget);
      expect(find.text('Kebab Platter'), findsOneWidget);
      expect(find.text('Mango Shake'), findsOneWidget);

      await tester.tap(
        find.widgetWithText(TextField, 'Search order #, table, guest, or dish...'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(PosTouchQwertyKeyboard), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Search order #, table, guest, or dish...'),
        'Kebab',
      );
      await tester.pump();
      expect(find.text('Kebab Platter'), findsOneWidget);
      expect(find.text('Mango Shake'), findsNothing);

      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      expect(find.text('Kebab Platter'), findsOneWidget);
      expect(find.text('Mango Shake'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
        'Non-manager Request flow opens CancellationReasonDialog with auto TouchKeyboard on Other and preserves card on orange toast',
        (tester) async {
      final scope = _StubUserScopeService(stubRole: 'chef');
      final branchFilter = _StubBranchFilterService(initialBranchId: 'b1');
      final pos = _StubPosService();
      final doc = _FakeQueryDocumentSnapshot('req_1', {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'Order_type': 'dine_in',
        'tableName': 'Table 7',
        'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 55)),
        'items': [
          {'name': 'Butter Chicken', 'quantity': 1},
        ],
      });

      await pumpKdsScreen(
        tester,
        ordersStream: Stream.value([doc]),
        userScope: scope,
        branchFilter: branchFilter,
        posService: pos,
      );
      await tester.pump();

      await tester.tap(find.text('Request'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('Other'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(PosTouchQwertyKeyboard), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'Out of stock');
      await tester.pump();
      await tester.tap(find.text('Send Request'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(pos.transitionCalls.length, equals(1));
      expect(pos.transitionCalls.first.requestCancellationOnly, isTrue);
      expect(
        find.text('Cancellation request submitted for manager approval'),
        findsOneWidget,
      );
      // Ticket remains visible while cancellation request awaits approval
      expect(find.text('Butter Chicken'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
        'Recall tab opens detail dialog with RECALL TO KITCHEN and Stream Error Retry recovers',
        (tester) async {
      final scope = _StubUserScopeService(stubRole: 'manager');
      final branchFilter = _StubBranchFilterService(initialBranchId: 'b1');
      final pos = _StubPosService();

      bool failFirst = true;
      final recalledDoc = _FakeQueryDocumentSnapshot('rec_1', {
        'status': AppConstants.statusServed,
        'orderStatus': AppConstants.statusServed,
        'Order_type': 'dine_in',
        'tableName': 'Table 9',
        'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 20)),
        'servedAt': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 40)),
        'items': [
          {'name': 'Biryani Special', 'quantity': 2, 'kdsCompleted': true},
        ],
      });

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PosService>.value(value: pos),
            ChangeNotifierProvider<UserScopeService>.value(value: scope),
            ChangeNotifierProvider<BranchFilterService>.value(
                value: branchFilter),
            ChangeNotifierProvider<ConnectivityService>(
                create: (_) => _StubConnectivityService()),
            ChangeNotifierProvider<KioskModeProvider>(
                create: (_) => _StubKioskModeProvider()),
            Provider<AuthService>(create: (_) => _StubAuthService()),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: KitchenDisplayScreen(
              enableAudio: false,
              nowBuilder: () => DateTime.utc(2026, 12, 16, 12, 0),
              aggregatorConfigsStream: Stream.value(const []),
              ordersStreamBuilder: (_, __) {
                if (failFirst) {
                  failFirst = false;
                  return Stream<
                      List<QueryDocumentSnapshot<Map<String, dynamic>>>>.error(
                    Exception('network outage'),
                  );
                }
                return Stream.value([recalledDoc]);
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Retry Stream'), findsOneWidget);
      await tester.tap(find.text('Retry Stream'));
      await tester.pump();
      await tester.pump();

      // Switch to Recall tab and open detail dialog
      await tester.tap(find.text('Recall'));
      await tester.pump();
      expect(find.text('Biryani Special'), findsOneWidget);

      await tester.tap(find.text('Biryani Special'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final dialogRecallBtn = find.descendant(
        of: find.byType(Dialog),
        matching: find.text('RECALL TO KITCHEN'),
      );
      expect(dialogRecallBtn, findsOneWidget);
      await tester.tap(dialogRecallBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(pos.transitionCalls.length, equals(1));
      expect(
        pos.transitionCalls.first.action,
        equals(AppConstants.statusPreparing),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('Plays add-on chime when order transitions from Round 1 to Round 2',
        (tester) async {
      final scope = _StubUserScopeService(stubRole: 'chef');
      final branchFilter = _StubBranchFilterService(initialBranchId: 'b1');
      final pos = _StubPosService();
      int soundCalls = 0;

      final ctrl =
          StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
              .broadcast();
      addTearDown(ctrl.close);

      await pumpKdsScreen(
        tester,
        ordersStream: ctrl.stream,
        userScope: scope,
        branchFilter: branchFilter,
        posService: pos,
        onPlaySoundOverride: ({bool isAggregator = false}) async {
          soundCalls++;
          return true;
        },
      );

      // Initial load: seeded silently (no alarm flood)
      ctrl.add([
        _FakeQueryDocumentSnapshot('ord_addon', {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'dine_in',
          'tableName': 'Table 2',
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 55)),
          'items': [
            {'name': 'Dish 1', 'quantity': 1},
          ],
        }),
      ]);
      await tester.pump();
      await tester.pump();
      expect(soundCalls, equals(0));

      // Add-on arrives -> chimes
      ctrl.add([
        _FakeQueryDocumentSnapshot('ord_addon', {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'dine_in',
          'tableName': 'Table 2',
          'hasActiveAddOns': true,
          'previousItemCount': 1,
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 55)),
          'addOnSubmittedAt':
              Timestamp.fromDate(DateTime.utc(2026, 12, 16, 12, 0)),
          'items': [
            {'name': 'Dish 1', 'quantity': 1, 'kdsCompleted': true},
            {'name': 'Dish 2 Addon', 'quantity': 1},
          ],
        }),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(soundCalls, greaterThanOrEqualTo(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets(
        'Zero layout overflow across 1920x1080, 1024x768, 760x800 in light and dark mode',
        (tester) async {
      final scope = _StubUserScopeService(
        stubRole: 'manager',
        stubBranchIds: const ['b1', 'b2'],
      );
      final branchFilter = _StubBranchFilterService(initialBranchId: 'b1');
      final pos = _StubPosService();
      final docs = [
        _FakeQueryDocumentSnapshot('resp_1', {
          'status': AppConstants.statusPreparing,
          'orderStatus': AppConstants.statusPreparing,
          'Order_type': 'dine_in',
          'tableName': 'VIP Table 12',
          'timestamp': Timestamp.fromDate(DateTime.utc(2026, 12, 16, 11, 45)),
          'items': [
            {'name': 'Grilled Salmon', 'quantity': 10},
          ],
        }),
      ];

      for (final size in const [
        Size(1920, 1080),
        Size(1024, 768),
        Size(760, 800),
      ]) {
        for (final dark in const [false, true]) {
          await pumpKdsScreen(
            tester,
            ordersStream: Stream.value(docs),
            userScope: scope,
            branchFilter: branchFilter,
            posService: pos,
            isDark: dark,
            size: size,
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow or exception at $size dark=$dark',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      }
    });
  });
}
