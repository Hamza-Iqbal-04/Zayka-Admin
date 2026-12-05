import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/PosProductTile.dart';
import 'package:mdd/core/app_scroll_behavior.dart';
import 'package:mdd/services/print/printer_config_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

void main() {
  group('POS Touch Scroll Behavior & VFD Display Formatting', () {
    testWidgets(
      'PosTouchScrollBehavior enables mouse-emulated touch drag scrolling on 1024x768 GridView',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final controller = ScrollController();
        addTearDown(controller.dispose);
        int tappedIndex = -1;

        await tester.pumpWidget(
          MaterialApp(
            scrollBehavior: const AppScrollBehavior(),
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: Scaffold(
              body: ScrollConfiguration(
                behavior: const PosTouchScrollBehavior(),
                child: SizedBox(
                  width: 513,
                  height: 500,
                  child: Scrollbar(
                    controller: controller,
                    thumbVisibility: true,
                    interactive: true,
                    thickness: 10,
                    child: GridView.builder(
                      controller: controller,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                        childAspectRatio: 1.54,
                      ),
                      itemCount: 30,
                      itemBuilder: (_, index) => PosProductTile(
                        name: 'Dish Item $index',
                        price: 15.0 + index,
                        onTap: () => tappedIndex = index,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(controller.offset, equals(0.0));

        // Simulate a Windows POS touchscreen emitting PointerDeviceKind.mouse drag
        final gesture = await tester.startGesture(
          const Offset(250, 350),
          kind: PointerDeviceKind.mouse,
        );
        for (int i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(0, -30));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(controller.offset, greaterThan(50.0));
        expect(tester.takeException(), isNull);

        // Verify tapping a visible tile still fires onTap cleanly
        await tester.tap(find.text('Dish Item 6'));
        await tester.pump();
        expect(tappedIndex, equals(6));
      },
    );

    testWidgets(
      'PosProductTile suppresses Tooltip on available items when touchOptimized is true',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: Scaffold(
              body: SizedBox(
                width: 240,
                height: 150,
                child: PosProductTile(
                  name: 'Zinger Burger',
                  price: 22.0,
                  onTap: () {},
                  onLongPress: () {},
                  touchOptimized: true,
                ),
              ),
            ),
          ),
        );

        expect(find.byType(Tooltip), findsNothing);
      },
    );

    test('PrinterConfigService.formatDisplayRow formats 20-column VFD lines cleanly',
        () {
      final totalLine =
          PrinterConfigService.formatDisplayRow('TOTAL:', 'QAR 45.00');
      expect(totalLine.length, equals(20));
      expect(totalLine, equals('TOTAL:     QAR 45.00'));

      final changeLine =
          PrinterConfigService.formatDisplayRow('CHANGE:', 'QAR 5.00');
      expect(changeLine.length, equals(20));
      expect(changeLine, equals('CHANGE:     QAR 5.00'));

      final longItemLine = PrinterConfigService.formatDisplayRow(
        'Very Long Restaurant Dish Name Here',
        '12.50',
      );
      expect(longItemLine.length, equals(20));
      expect(longItemLine.endsWith('12.50'), isTrue);

      final sanitized =
          PrinterConfigService.formatDisplayRow('Café ✅', 'QAR 10.00');
      expect(sanitized.length, equals(20));
      expect(sanitized.codeUnits.every((c) => c >= 0x20 && c <= 0x7E), isTrue);
    });
  });
}
