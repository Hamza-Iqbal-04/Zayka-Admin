import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/LargeScreenErrorState.dart';

void main() {
  testWidgets('LargeScreenErrorState hides technical error details',
      (tester) async {
    const rawError =
        '[cloud_firestore/permission-denied] Missing or insufficient permissions';

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: LargeScreenErrorState(
            title: 'Orders could not load',
            message: 'Refresh this screen and try again.',
            source: 'test.orders',
            error: rawError,
          ),
        ),
      ),
    );

    expect(find.text('Orders could not load'), findsOneWidget);
    expect(find.text('Refresh this screen and try again.'), findsOneWidget);
    expect(find.textContaining('cloud_firestore'), findsNothing);
    expect(find.textContaining('permission-denied'), findsNothing);
  });
}
