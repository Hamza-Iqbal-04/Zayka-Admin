import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/force_clear_pin_dialog.dart';
import 'package:mdd/Screens/pos/pos_register_dialog.dart';
import 'package:mdd/Widgets/CancellationDialog.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/services/pos/pos_register_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:mdd/utils/responsive_helper.dart';

Widget _wrapAt1024x768(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: [AppThemeColors.light(Colors.blue)],
    ),
    home: MediaQuery(
      data: const MediaQueryData(size: Size(1024, 768)),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('PosTouchNumpad', () {
    testWidgets('replaces default 0.00 and enforces 2 decimals + presets', (tester) async {
      final ctrl = TextEditingController(text: '0.00');
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrapAt1024x768(
          Center(
            child: SizedBox(
              width: 340,
              child: PosTouchNumpad(
                controller: ctrl,
                allowDecimal: true,
                presets: const ['100', '200', '500'],
                presetPrefix: 'QAR ',
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('5'));
      await tester.tap(find.text('.'));
      await tester.tap(find.text('2'));
      await tester.tap(find.text('5'));
      await tester.tap(find.text('9')); // Ignored after 2 decimals
      await tester.pump();

      expect(ctrl.text, '5.25');

      await tester.tap(find.text('QAR 200'));
      await tester.pump();
      expect(ctrl.text, '200');

      await tester.tap(find.byIcon(Icons.backspace_outlined));
      await tester.pump();
      expect(ctrl.text, '20');

      await tester.tap(find.text('Clear'));
      await tester.pump();
      expect(ctrl.text, '');
    });

    testWidgets('enforces maxLength in PIN mode', (tester) async {
      final ctrl = TextEditingController();
      addTearDown(ctrl.dispose);
      bool submitted = false;

      await tester.pumpWidget(
        _wrapAt1024x768(
          Center(
            child: SizedBox(
              width: 320,
              child: PosTouchNumpad(
                controller: ctrl,
                allowDecimal: false,
                maxLength: 4,
                replaceDefaultZero: false,
                hideDotInIntMode: true,
                submitLabel: 'Sign In',
                onSubmit: () => submitted = true,
              ),
            ),
          ),
        ),
      );

      for (final d in ['4', '8', '2', '9', '5']) {
        await tester.tap(find.text(d));
      }
      await tester.pump();
      expect(ctrl.text, '4829');

      await tester.tap(find.text('Sign In'));
      await tester.pump();
      expect(submitted, isTrue);
    });
  });

  group('TouchKeyboardHost & PosTouchQwertyKeyboard', () {
    testWidgets('opens, types lowercase, uppercase, @ and .com, then closes', (tester) async {
      final ctrl = TextEditingController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrapAt1024x768(
          TouchKeyboardHost(
            child: Builder(
              builder: (ctx) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: TextField(
                    controller: ctrl,
                    onTap: () => TouchKeyboardScope.openFor(
                      ctx,
                      ctrl,
                      label: 'Work Email',
                    ),
                    decoration: InputDecoration(
                      labelText: 'Work Email',
                      suffixIcon: TouchKeyboardSuffixButton(
                        textController: ctrl,
                        label: 'Work Email',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();

      expect(find.text('Typing: Work Email'), findsOneWidget);

      await tester.tap(find.text('a'));
      await tester.tap(find.text('b'));
      await tester.tap(find.text('@'));
      await tester.tap(find.text('c'));
      await tester.tap(find.text('?123'));
      await tester.pump();
      await tester.tap(find.text('.com'));
      await tester.pump();

      expect(ctrl.text, 'ab@c.com');

      await tester.tap(find.text('Hide'));
      await tester.pumpAndSettle();
      expect(find.text('Typing: Work Email'), findsNothing);
    });
  });

  group('Touch POS Dialogs at 1024x768', () {
    testWidgets('ForceClearPinDialog enters PIN with touch numpad without overflow', (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? resultPin;
      await tester.pumpWidget(
        _wrapAt1024x768(
          Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  resultPin = await showForceClearPinDialog(
                    ctx,
                    tableName: 'Table 4',
                  );
                },
                child: const Text('Open PIN Dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open PIN Dialog'));
      await tester.pumpAndSettle();

      for (final d in ['1', '2', '3', '4']) {
        await tester.tap(find.text(d));
      }
      await tester.pump();

      await tester.tap(find.text('Force Clear'));
      await tester.pumpAndSettle();

      expect(resultPin, '1234');
      expect(tester.takeException(), isNull);
    });

    testWidgets('CancellationReasonDialog types Other reason via touch keyboard', (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? resultReason;
      await tester.pumpWidget(
        _wrapAt1024x768(
          Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  resultReason = await showDialog<String>(
                    context: ctx,
                    builder: (_) => const CancellationReasonDialog(),
                  );
                },
                child: const Text('Open Cancel'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Other'));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.keyboard_alt_outlined));
      await tester.pumpAndSettle();

      await tester.tap(find.text('t'));
      await tester.tap(find.text('e'));
      await tester.tap(find.text('s'));
      await tester.tap(find.text('t'));
      await tester.pump();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm Cancel'));
      await tester.pumpAndSettle();

      expect(resultReason, 'test');
      expect(tester.takeException(), isNull);
    });

    testWidgets('PosRegisterOpeningDialog counts QAR notes and supports Total toggle at 1024x768',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeRegister = _StubRegisterService();

      await tester.pumpWidget(
        _wrapAt1024x768(
          PosRegisterOpeningDialog(
            branchId: 'b1',
            branchName: 'Abu Sidra Mall',
            userEmail: 'cashier@chowking.qa',
            registerService: fakeRegister,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default mode shows Pack No = Cash fund and all QAR denominations
      expect(find.text('Cash fund'), findsWidgets);
      expect(find.text('500'), findsOneWidget);
      expect(find.text('0.25'), findsOneWidget);

      // Tap numpad digit 2 for selected 100 QAR note -> 200.00
      await tester.tap(
        find.descendant(of: find.byType(PosTouchNumpad), matching: find.text('2')),
      );
      await tester.pump();
      expect(find.text('200.00'), findsWidgets);

      // Switch to Quick Total mode and tap QAR 500 preset
      await tester.tap(find.text('Total'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('QAR 500'));
      await tester.pump();
      expect(find.text('500'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PosRegisterClosingDialog performs blind count before revealing Expected Cash at 1024x768',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fakeRegister = _StubRegisterService();
      final session = PosRegisterSession(
        id: 'reg_1',
        branchIds: const ['b1'],
        openedBy: 'cashier@chowking.qa',
        openingBalance: 500.0,
        openedAt: DateTime.now().subtract(const Duration(hours: 4)),
      );

      await tester.pumpWidget(
        _wrapAt1024x768(
          PosRegisterClosingDialog(
            session: session,
            userEmail: 'cashier@chowking.qa',
            registerService: fakeRegister,
            totalSales: 250.0,
            autoPrintOnClose: false,
            metrics: const RegisterSessionMetrics(
              totalOrders: 5,
              totalCancelled: 0,
              totalCashSales: 150.0,
              totalCardSales: 100.0,
              totalOnlineSales: 0.0,
              totalRefunds: 0.0,
              totalSales: 250.0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Step 1 (Blind Count): Expected Cash (650.00) must NOT be visible yet
      expect(find.text('Step 1 of 2'), findsOneWidget);
      expect(find.textContaining('650.00'), findsNothing);
      expect(find.text('VERIFY COUNT'), findsOneWidget);

      // Count 6 x 100 QAR notes = 600.00
      await tester.tap(
        find.descendant(of: find.byType(PosTouchNumpad), matching: find.text('6')),
      );
      await tester.pump();
      expect(find.text('600.00'), findsWidgets);

      // Advance to Step 2 -> Expected Cash (650.00), Short (50.00), and MOD PIN button appear
      await tester.tap(find.text('VERIFY COUNT'));
      await tester.pumpAndSettle();
      expect(find.text('Step 2 of 2'), findsOneWidget);
      expect(find.textContaining('650.00'), findsWidgets);
      expect(find.text('MOD PIN & CLOSE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'PosTouchNumpad keeps digits 0-9 visible, LTR, and bundled Roboto in light/dark/RTL/high textScale',
      (tester) async {
        final ctrl = TextEditingController();
        addTearDown(ctrl.dispose);

        for (final isDark in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: [AppThemeColors.light(Colors.blue)],
              ),
              darkTheme: ThemeData.dark().copyWith(
                extensions: [AppThemeColors.dark(Colors.blue)],
              ),
              themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
              home: AppDisplayScaler(
                uiScale: 1.0,
                textScale: 2.0,
                autoScale: false,
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: Scaffold(
                    body: Center(
                      child: SizedBox(
                        width: 320,
                        child: PosTouchNumpad(
                          controller: ctrl,
                          allowDecimal: false,
                          maxLength: 6,
                          replaceDefaultZero: false,
                          hideDotInIntMode: true,
                          compact: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (final d in ['0', '1', '2', '3', '4', '5', '6', '7', '8', '9']) {
            final widget = tester.widget<Text>(find.text(d));
            expect(widget.style?.fontFamily, 'Roboto');
            expect(widget.style?.inherit, isFalse);
            expect(widget.style?.color, isNotNull);
            expect(widget.style?.color?.a, greaterThan(0.9));
          }

          final pos1 = tester.getCenter(find.text('1'));
          final pos3 = tester.getCenter(find.text('3'));
          expect(pos1.dx, lessThan(pos3.dx));
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'TouchDialogKeyboardHost supports password field and suffix icon in light and dark modes',
      (tester) async {
        final ctrl = TextEditingController();
        addTearDown(ctrl.dispose);

        for (final isDark in [false, true]) {
          ctrl.clear();
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: [AppThemeColors.light(const Color(0xFF4F8EF7))],
              ),
              darkTheme: ThemeData.dark().copyWith(
                extensions: [AppThemeColors.dark(const Color(0xFF4F8EF7))],
              ),
              themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
              home: Scaffold(
                body: Dialog(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: TouchDialogKeyboardHost(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: Builder(
                          builder: (fieldContext) => TextField(
                            controller: ctrl,
                            obscureText: true,
                            onTap: () => TouchKeyboardScope.openFor(
                              fieldContext,
                              ctrl,
                              label: 'Manager Password',
                            ),
                            decoration: InputDecoration(
                              suffixIcon: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TouchKeyboardSuffixButton(
                                    textController: ctrl,
                                    label: 'Manager Password',
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byType(TouchKeyboardSuffixButton));
          await tester.pumpAndSettle();
          expect(find.byType(PosTouchQwertyKeyboard), findsOneWidget);

          await tester.tap(find.text('a'));
          await tester.tap(find.text('b'));
          await tester.pump();
          expect(ctrl.text, 'ab');
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}

class _StubRegisterService extends Fake implements PosRegisterService {
  @override
  Future<void> logCashDrawerEvent({
    required String branchId,
    String? registerSessionId,
    required String openedBy,
    required String trigger,
    String? reason,
    String? orderId,
    double? amount,
  }) async {}
}
