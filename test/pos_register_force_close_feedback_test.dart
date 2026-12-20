// ignore_for_file: depend_on_referenced_packages, subtype_of_sealed_class
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/pos_register_dialog.dart';
import 'package:mdd/services/pos/pos_register_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

void main() {
  testWidgets('stale register force close invokes service and clears warning',
      (tester) async {
    final service = _ForceCloseRegisterService();

    await tester.pumpWidget(_wrap(
      PosRegisterOpeningDialog(
        branchId: 'branch-1',
        branchName: 'Test Branch',
        userEmail: 'cashier@example.com',
        registerService: service,
        staleSession: _staleSession,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open Register Dialog'));
    await tester.pumpAndSettle();

    final forceClose = find.text('Force Close Previous Register');
    expect(forceClose, findsOneWidget);
    await tester.ensureVisible(forceClose);
    await tester.tap(forceClose);
    await tester.pumpAndSettle();

    expect(service.forceCloseCalls, 1);
    expect(find.text('Force Close Previous Register'), findsNothing);
    expect(
        find.text('Previous register session was successfully force-closed.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stale register force close shows a visible retryable error',
      (tester) async {
    final service = _ForceCloseRegisterService()
      ..failure = StateError('permission-denied');

    await tester.pumpWidget(_wrap(
      PosRegisterOpeningDialog(
        branchId: 'branch-1',
        branchName: 'Test Branch',
        userEmail: 'cashier@example.com',
        registerService: service,
        staleSession: _staleSession,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open Register Dialog'));
    await tester.pumpAndSettle();

    final forceClose = find.text('Force Close Previous Register');
    await tester.ensureVisible(forceClose);
    await tester.tap(forceClose);
    await tester.pumpAndSettle();

    expect(service.forceCloseCalls, 1);
    expect(
      find.textContaining('Force close failed: Permission denied'),
      findsNWidgets(2),
    );
    expect(find.text('Force Close Previous Register'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
      'computeSessionMetrics and getSessionSales scope registerSessionId queries by branch for cashier rules',
      () async {
    final recordedQueries = <String, List<Map<String, dynamic>>>{};
    final firestore = _RecordingRegisterFirestore(recordedQueries);
    final service = PosRegisterService(firestore: firestore);

    await service.computeSessionMetrics(
      'branch_1',
      DateTime.utc(2026, 12, 17, 6, 0),
      sessionId: 'sess_1',
    );
    await service.getSessionSales(
      'branch_1',
      DateTime.utc(2026, 12, 17, 6, 0),
      sessionId: 'sess_1',
    );

    final orderSessionQueries = (recordedQueries['Orders'] ?? [])
        .where((q) => q['registerSessionId'] == 'sess_1')
        .toList();
    expect(orderSessionQueries.length, equals(2));
    for (final q in orderSessionQueries) {
      expect(q['branchIds_arrayContains'], equals('branch_1'));
    }

    final movementQueries = recordedQueries['pos_cash_movements'] ?? [];
    expect(movementQueries.length, equals(1));
    expect(movementQueries.first['branchId'], equals('branch_1'));
    expect(movementQueries.first['registerSessionId'], equals('sess_1'));
  });
}

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData.light().copyWith(
        extensions: [AppThemeColors.light(Colors.blue)],
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  builder: (_) => child,
                );
              },
              child: const Text('Open Register Dialog'),
            ),
          ),
        ),
      ),
    );

final _staleSession = PosRegisterSession(
  id: 'stale-register-1',
  branchIds: const ['branch-1'],
  openedBy: 'cashier@example.com',
  openingBalance: 100,
  openedAt: DateTime(2026, 12, 14),
);

class _ForceCloseRegisterService extends Fake implements PosRegisterService {
  int forceCloseCalls = 0;
  Object? failure;

  @override
  Future<void> forceCloseStaleSession(PosRegisterSession staleSession) async {
    forceCloseCalls++;
    final currentFailure = failure;
    if (currentFailure != null) throw currentFailure;
  }
}

class _FakeRegisterQuerySnapshot
    implements QuerySnapshot<Map<String, dynamic>> {
  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingRegisterQuery implements Query<Map<String, dynamic>> {
  _RecordingRegisterQuery(
    this.collectionPath,
    this.recordedQueries,
    this.filters,
  );

  final String collectionPath;
  final Map<String, List<Map<String, dynamic>>> recordedQueries;
  final Map<String, dynamic> filters;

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
    final next = Map<String, dynamic>.from(filters);
    if (isEqualTo != null) next['$field'] = isEqualTo;
    if (arrayContains != null) next['${field}_arrayContains'] = arrayContains;
    return _RecordingRegisterQuery(collectionPath, recordedQueries, next);
  }

  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    recordedQueries.putIfAbsent(collectionPath, () => []).add(filters);
    return _FakeRegisterQuerySnapshot();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingRegisterCollection
    implements CollectionReference<Map<String, dynamic>> {
  _RecordingRegisterCollection(this.collectionPath, this.recordedQueries);

  final String collectionPath;
  final Map<String, List<Map<String, dynamic>>> recordedQueries;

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
    return _RecordingRegisterQuery(collectionPath, recordedQueries, const {})
        .where(
      field,
      isEqualTo: isEqualTo,
      arrayContains: arrayContains,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingRegisterFirestore implements FirebaseFirestore {
  _RecordingRegisterFirestore(this.recordedQueries);

  final Map<String, List<Map<String, dynamic>>> recordedQueries;

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return _RecordingRegisterCollection(collectionPath, recordedQueries);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
