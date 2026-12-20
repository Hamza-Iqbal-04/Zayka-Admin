import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/PosProductTile.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

Widget _wrapTile({
  required double width,
  required double height,
  required Widget child,
}) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
    ),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          height: height,
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  group('PosProductTile at 1024x768 constraints', () {
    testWidgets(
      'keeps sortOrder badge separated from long dish names without overflow',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const longName =
            'Special Hyderabadi Dum Mutton Biryani Family Platter Extra Spicy';

        await tester.pumpWidget(
          _wrapTile(
            width: 158,
            height: 125,
            child: PosProductTile(
              name: longName,
              price: 48.0,
              sortOrder: 12,
              chinColor: Colors.orange,
              onTap: () {},
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final badgeFinder = find.text('12');
        final textFinder = find.text(longName);
        expect(badgeFinder, findsOneWidget);
        expect(textFinder, findsOneWidget);

        final badgeRect = tester.getRect(badgeFinder);
        final textRect = tester.getRect(textFinder);
        final textWidget = tester.widget<Text>(textFinder);

        expect(textWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(10.5));
        expect(textRect.top, greaterThanOrEqualTo(badgeRect.bottom));
      },
    );

    testWidgets(
      'handles compact 145x94 and short names cleanly without exceptions',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapTile(
            width: 145,
            height: 94,
            child: PosProductTile(
              name: 'Karak Chai',
              price: 5.0,
              sortOrder: 1,
              chinColor: Colors.teal,
              onTap: () {},
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final badgeRect = tester.getRect(find.text('1'));
        final textRect = tester.getRect(find.text('Karak Chai'));
        final textWidget = tester.widget<Text>(find.text('Karak Chai'));

        expect(textWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(13.0));
        expect(textRect.top, greaterThanOrEqualTo(badgeRect.bottom));
      },
    );

    testWidgets(
      'renders unavailable pill below dish name inside compact 135x85 box without hiding dish name',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapTile(
            width: 135,
            height: 85,
            child: PosProductTile(
              name: 'Classic Margherita Pizza',
              price: 32.0,
              sortOrder: 7,
              isAvailable: false,
              unavailableLabel: 'Out of Stock',
              chinColor: Colors.red,
              onTap: () {},
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final badgeRect = tester.getRect(find.text('7'));
        final titleRect = tester.getRect(find.text('Classic Margherita Pizza'));
        final pillRect = tester.getRect(find.text('Out of Stock'));
        expect(titleRect.top, greaterThanOrEqualTo(badgeRect.bottom));
        expect(pillRect.top, greaterThanOrEqualTo(titleRect.bottom));
      },
    );

    testWidgets(
      'keeps long single-word dish tokens intact inside dense 125x86 tiles',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapTile(
            width: 125,
            height: 86,
            child: PosProductTile(
              name: 'Grilled Mediterranean Salmon',
              price: 42.0,
              sortOrder: 18,
              chinColor: Colors.blue,
              onTap: () {},
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final textFinder = find.text('Grilled Mediterranean Salmon');
        expect(textFinder, findsOneWidget);
        final textWidget = tester.widget<Text>(textFinder);
        expect(textWidget.style?.fontSize ?? 0, greaterThanOrEqualTo(10.5));
      },
    );
  });
}
