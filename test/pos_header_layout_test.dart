import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Horizontal scroll pos header layout test on compact screen (800x600)', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));

    final leftWidgets = [
      Container(key: const ValueKey('toggle'), width: 400, height: 40, color: Colors.blue),
      const SizedBox(width: 12),
      Container(key: const ValueKey('search'), width: 300, height: 40, color: Colors.green),
    ];
    final rightWidgets = [
      Container(key: const ValueKey('register'), width: 150, height: 40, color: Colors.orange),
      const SizedBox(width: 12),
      Container(key: const ValueKey('printer'), width: 40, height: 40, color: Colors.red),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LayoutBuilder(
            builder: (context, constraints) {
              const estimatedWidth = 950.0;
              final extraSpace = constraints.maxWidth - estimatedWidth;
              final middleSpacing = extraSpace > 0 ? (extraSpace + 16.0) : 16.0;

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: ScrollConfiguration(
                  behavior: const MaterialScrollBehavior().copyWith(
                    dragDevices: {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                    },
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ...leftWidgets,
                        SizedBox(width: middleSpacing),
                        ...rightWidgets,
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Initial position: printer is partially offscreen
    final printerInitial = tester.getTopLeft(find.byKey(const ValueKey('printer')));
    expect(printerInitial.dx, greaterThan(700));

    // Test dragging / scrolling horizontally to reveal hidden items
    await tester.drag(find.byType(SingleChildScrollView), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final printerScrolled = tester.getTopLeft(find.byKey(const ValueKey('printer')));
    expect(printerScrolled.dx, lessThan(printerInitial.dx));
  });

  testWidgets('Horizontal scroll pos header layout test on wide screen (1920x1080)', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1080));

    final leftWidgets = [
      Container(key: const ValueKey('toggle'), width: 400, height: 40, color: Colors.blue),
      const SizedBox(width: 12),
      Container(key: const ValueKey('search'), width: 300, height: 40, color: Colors.green),
    ];
    final rightWidgets = [
      Container(key: const ValueKey('register'), width: 150, height: 40, color: Colors.orange),
      const SizedBox(width: 12),
      Container(key: const ValueKey('printer'), width: 40, height: 40, color: Colors.red),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LayoutBuilder(
            builder: (context, constraints) {
              const estimatedWidth = 950.0;
              final extraSpace = constraints.maxWidth - estimatedWidth;
              final middleSpacing = extraSpace > 0 ? (extraSpace + 16.0) : 16.0;

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: ScrollConfiguration(
                  behavior: const MaterialScrollBehavior().copyWith(
                    dragDevices: {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                    },
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ...leftWidgets,
                        SizedBox(width: middleSpacing),
                        ...rightWidgets,
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // On wide screen, printer is pushed towards the right edge
    final printerPos = tester.getTopRight(find.byKey(const ValueKey('printer')));
    expect(printerPos.dx, greaterThan(1800));
  });
}
