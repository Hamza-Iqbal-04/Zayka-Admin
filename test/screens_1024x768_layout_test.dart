import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/PosProductTile.dart';
import 'package:mdd/Widgets/large_kpi_card.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:mdd/utils/responsive_helper.dart';

void main() {
  group('1024x768 Layout Helpers and Grid Geometry', () {
    testWidgets('dialogConstraints keeps tall modals safely inside 1024x768',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 768));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late BoxConstraints captured;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              captured = ResponsiveHelper.dialogConstraints(
                context,
                maxWidth: 900,
                maxHeight: 850,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(captured.maxWidth, lessThanOrEqualTo(900));
      expect(captured.maxHeight, lessThanOrEqualTo(720));
      expect(
        ResponsiveHelper.contentPaddingValue(758),
        equals(16.0),
      );
      expect(
        ResponsiveHelper.contentPaddingValue(922),
        equals(16.0),
      );
      expect(
        ResponsiveHelper.contentPaddingValue(1280),
        equals(32.0),
      );
    });

    testWidgets('LargeKpiGrid renders 4 metrics as a 2x2 grid at 900px width',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 768));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final metrics = List.generate(
        4,
        (i) => LargeKpiMetric(
          label: 'Metric $i',
          value: '${(i + 1) * 10}',
          trend: '+${i + 1}%',
          icon: Icons.analytics_outlined,
          color: Colors.blue,
          progress: 0.5,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AppDisplayScaler(
            uiScale: 1.0,
            textScale: 1.0,
            autoScale: true,
            child: Scaffold(
              body: SizedBox(
                width: 900,
                child: LargeKpiGrid(
                  metrics: metrics,
                  cardBg: Colors.white,
                  glassBorder: Colors.grey.shade300,
                  premiumShadow: const [],
                  appTextVariant: Colors.grey,
                  appText: Colors.black,
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final r0 = tester.getRect(find.text('METRIC 0'));
      final r1 = tester.getRect(find.text('METRIC 1'));
      final r2 = tester.getRect(find.text('METRIC 2'));
      final r3 = tester.getRect(find.text('METRIC 3'));

      expect((r0.top - r1.top).abs(), lessThan(2.0));
      expect((r2.top - r3.top).abs(), lessThan(2.0));
      expect(r2.top, greaterThan(r0.bottom));
    });

    testWidgets(
      'collapsed 1024x768 POS grid box (513px wide) uses 2 wide legible dish tiles (>=235x148)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: Scaffold(
              body: SizedBox(
                width: 513,
                height: 580,
                child: GridView.builder(
                  padding: const EdgeInsets.all(10),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 1.54,
                  ),
                  itemCount: 6,
                  itemBuilder: (context, index) {
                    return PosProductTile(
                      key: ValueKey('tile-$index'),
                      name: index.isEven
                          ? 'Chicken Biryani Special'
                          : 'Paneer Tikka Roll',
                      price: 25.0,
                      sortOrder: index + 1,
                      chinColor: Colors.deepOrange,
                      onTap: () {},
                    );
                  },
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final firstTileRect =
            tester.getRect(find.byKey(const ValueKey('tile-0')));
        expect(firstTileRect.width, greaterThanOrEqualTo(235.0));
        expect(firstTileRect.height, greaterThanOrEqualTo(148.0));
        final titleText = tester.widget<Text>(find.text('Chicken Biryani Special').first);
        expect(titleText.style?.fontSize ?? 0, greaterThanOrEqualTo(16.0));
      },
    );
  });
}
