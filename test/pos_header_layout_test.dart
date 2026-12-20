import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/PosScreen.dart';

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

  testWidgets('POS header logout, printer settings, and register controls are icon-only and adjacent at 1024x768',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 768));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    int logoutTaps = 0;
    int printerTaps = 0;
    int registerTaps = 0;
    bool registerOpen = true;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return SizedBox(
                width: 1024,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    PosLogoutIconButton(onTap: () => logoutTaps++),
                    const SizedBox(width: 8),
                    PosPrinterSettingsIconButton(onTap: () => printerTaps++),
                    const SizedBox(width: 8),
                    PosRegisterStatusIconButton(
                      isOpen: registerOpen,
                      onTap: () => setState(() {
                        registerTaps++;
                        registerOpen = !registerOpen;
                      }),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );

    expect(find.text('Close'), findsNothing);
    expect(find.text('Register Open'), findsNothing);
    expect(find.text('Open Register'), findsNothing);
    expect(find.text('Printer Settings'), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.byIcon(Icons.logout_rounded), findsOneWidget);
    expect(find.byIcon(Icons.print_rounded), findsOneWidget);
    expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);

    expect(find.byKey(const Key('pos_kiosk_close_or_logout_btn')), findsOneWidget);
    expect(find.byKey(const Key('pos_header_printer_settings_btn')), findsOneWidget);
    expect(find.byKey(const Key('pos_header_register_btn')), findsOneWidget);

    final logoutRect = tester.getRect(find.byType(PosLogoutIconButton));
    final printerRect = tester.getRect(find.byType(PosPrinterSettingsIconButton));
    final registerRect = tester.getRect(find.byType(PosRegisterStatusIconButton));

    expect(logoutRect.size, const Size(38, 38));
    expect(printerRect.size, const Size(38, 38));
    expect(registerRect.size, const Size(38, 38));
    expect(printerRect.left - logoutRect.right, closeTo(8.0, 0.1));
    expect(registerRect.left - printerRect.right, closeTo(8.0, 0.1));

    await tester.tap(find.byKey(const Key('pos_kiosk_close_or_logout_btn')));
    await tester.tap(find.byKey(const Key('pos_header_printer_settings_btn')));
    await tester.tap(find.byKey(const Key('pos_header_register_btn')));
    await tester.pump();

    expect(logoutTaps, 1);
    expect(printerTaps, 1);
    expect(registerTaps, 1);
    expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
    expect(find.byIcon(Icons.lock_open_rounded), findsNothing);
  });
}
