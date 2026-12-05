import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/core/safe_change_notifier.dart';
import 'package:provider/provider.dart';

class _BuildSafeNotifier extends ChangeNotifier {
  final SafeChangeNotifierDispatch _dispatch = SafeChangeNotifierDispatch();
  bool _disposed = false;

  void triggerFromBuild() {
    _dispatch.notify(
      isDisposed: () => _disposed,
      hasListeners: () => hasListeners,
      notifyListeners: notifyListeners,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

void main() {
  testWidgets('safe notifier defers notifications made during build',
      (tester) async {
    final notifier = _BuildSafeNotifier();
    final errors = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() {
      FlutterError.onError = previousOnError;
    });

    var triggered = false;
    await tester.pumpWidget(
      ChangeNotifierProvider<_BuildSafeNotifier>.value(
        value: notifier,
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              context.watch<_BuildSafeNotifier>();
              if (!triggered) {
                triggered = true;
                notifier.triggerFromBuild();
              }
              return const Text('workspace');
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(triggered, isTrue);
    expect(find.text('workspace'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(errors, isEmpty);
  });

  test(
      'MainScreen keeps provider listener mutations out of didChangeDependencies',
      () {
    final source = File('lib/Screens/core/MainScreen.dart').readAsStringSync();
    final start = source.indexOf('void didChangeDependencies()');
    final end = source.indexOf('void _initializeRestaurantStatus()');
    expect(start, isNonNegative);
    expect(end, greaterThan(start));

    final didChangeDependenciesBody = source.substring(start, end);
    expect(didChangeDependenciesBody, isNot(contains('startListening(')));
    expect(didChangeDependenciesBody, isNot(contains('stopListening(')));
    expect(didChangeDependenciesBody, isNot(contains('startMonitoring(')));
    expect(didChangeDependenciesBody, isNot(contains('initializeStream(')));
    expect(
      didChangeDependenciesBody,
      isNot(contains('AttendanceAutoAbsentService>().stop')),
    );
  });

  test('MainScreen dispose does not look up provider ancestors', () {
    final source = File('lib/Screens/core/MainScreen.dart').readAsStringSync();
    final start = source.indexOf('void dispose()');
    final end = source.indexOf('void _cacheLifecycleServices()');
    expect(start, isNonNegative);
    expect(end, greaterThan(start));

    final disposeBody = source.substring(start, end);
    expect(disposeBody, isNot(contains('context.read')));
    expect(disposeBody, isNot(contains('Provider.of')));
    expect(disposeBody, isNot(contains('Navigator.')));
    expect(disposeBody, isNot(contains('ScaffoldMessenger.')));
    expect(disposeBody, isNot(contains('Theme.of')));
  });
}
