import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/LoginScreen.dart';
import 'package:mdd/Widgets/pos_touch_keyboard.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

void main() {
  testWidgets(
      'LoginScreen defaults to PIN Login pad at 1024x768 and switches cleanly to Email + touch keyboard',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: [AppThemeColors.light(Colors.blue)],
        ),
        home: const LoginScreen(),
      ),
    );
    await tester.pumpAndSettle();

    // Defaults to PIN Login
    expect(find.text('Enter your 4-6 digit Staff PIN'), findsOneWidget);
    expect(find.byType(PosTouchNumpad), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);

    // Tap 3 digits (invalid < 4) -> displays validation error
    await tester.tap(find.text('1'));
    await tester.tap(find.text('2'));
    await tester.tap(find.text('3'));
    await tester.pump();
    await tester.tap(find.text('Sign In'));
    await tester.pump();
    expect(find.text('Enter your 4 to 6 digit Staff PIN.'), findsOneWidget);

    // Switch to Email & Password tab -> renders Work Email & opens QWERTY keyboard
    await tester.tap(find.text('Email & Password'));
    await tester.pumpAndSettle();
    expect(find.text('Work Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);

    await tester.tap(find.byType(TextFormField).first);
    await tester.pumpAndSettle();
    expect(find.text('Typing: Work Email'), findsOneWidget);
  });

  test('TouchKeyboardController selection, insert, backspace, and clear work cleanly', () {
    final ctrl = TouchKeyboardController();
    final text = TextEditingController(text: 'pos@');
    ctrl.openFor(text, label: 'Work Email');
    ctrl.insertText('chowking.qa');
    expect(text.text, 'pos@chowking.qa');
    ctrl.backspace();
    expect(text.text, 'pos@chowking.q');
    ctrl.clear();
    expect(text.text, '');
    ctrl.dispose();
    text.dispose();
  });
}
