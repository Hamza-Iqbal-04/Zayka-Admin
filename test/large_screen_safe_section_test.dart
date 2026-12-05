import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/LargeScreenErrorState.dart';
import 'package:mdd/Widgets/LargeScreenSafeSection.dart';
import 'package:mdd/Widgets/ProfessionalErrorWidget.dart';

void main() {
  testWidgets('LargeScreenSafeSection renders normal content', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LargeScreenSafeSection(
          source: 'test.normal',
          title: 'Section failed',
          childBuilder: () => const Text('Healthy section'),
        ),
      ),
    );

    expect(find.text('Healthy section'), findsOneWidget);
    expect(find.byType(LargeScreenErrorState), findsNothing);
  });

  testWidgets('LargeScreenSafeSection contains section failures inline',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LargeScreenSafeSection(
            source: 'test.crash',
            title: 'Stock summary could not refresh',
            message: 'Refresh Inventory to try again.',
            childBuilder: () => throw StateError('raw firestore cast failure'),
          ),
        ),
      ),
    );

    expect(find.byType(LargeScreenErrorState), findsOneWidget);
    expect(find.text('Stock summary could not refresh'), findsOneWidget);
    expect(find.text('Refresh Inventory to try again.'), findsOneWidget);
    expect(find.textContaining('raw firestore cast failure'), findsNothing);
    expect(find.byType(ProfessionalErrorWidget), findsNothing);
  });

  testWidgets('LargeScreenSafeSection can render a custom local fallback',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LargeScreenSafeSection(
            source: 'test.customFallback',
            title: 'KPI failed',
            childBuilder: () => throw StateError('bad metric row'),
            fallbackBuilder: (_, __) => const Text('Metric unavailable'),
          ),
        ),
      ),
    );

    expect(find.text('Metric unavailable'), findsOneWidget);
    expect(find.byType(LargeScreenErrorState), findsNothing);
    expect(find.byType(ProfessionalErrorWidget), findsNothing);
    expect(find.textContaining('bad metric row'), findsNothing);
  });
}
