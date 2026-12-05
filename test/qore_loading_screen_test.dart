import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/SplashScreen.dart';
import 'package:mdd/Widgets/QoreLoadingScreen.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:mdd/utils/responsive_helper.dart';

void main() {
  test('web boot splash matches Flutter loader backgrounds and handoff', () {
    final html = File('web/index.html').readAsStringSync();

    expect(html, contains('--splash-bg: #F6F7FB'));
    expect(html, contains('--splash-bg: #202124'));
    expect(html, contains('qore-flutter-loading-ready'));
    expect(html, isNot(contains('flutter-first-frame')));
  });

  testWidgets('Qore loading screen renders across scaled viewports',
      (tester) async {
    for (final size in const [
      Size(390, 844),
      Size(768, 1024),
      Size(1366, 768),
    ]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: AppThemeColors.defaultPrimary,
            ),
            extensions: [
              AppThemeColors.light(AppThemeColors.defaultPrimary),
            ],
          ),
          home: const AppDisplayScaler(
            uiScale: 2.0,
            textScale: 2.0,
            child: QoreLoadingScreen(
              title: 'Qore Admin',
              message: 'Preparing your workspace',
              status: 'Verifying credentials',
            ),
          ),
        ),
      );

      await tester.pump();
      expect(find.text('Qore Admin'), findsOneWidget);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(
        scaffold.backgroundColor,
        AppThemeColors.light(AppThemeColors.defaultPrimary).pageBackground,
      );
      expect(tester.takeException(), isNull);
    }

    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('Splash timer is cancelled safely when disposed', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          extensions: [
            AppThemeColors.light(AppThemeColors.defaultPrimary),
          ],
        ),
        home: const SplashScreen(child: SizedBox.shrink()),
      ),
    );

    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));

    expect(tester.takeException(), isNull);
  });
}
