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
      '1024x768 POS grid shows 3 legible dish tiles per row without shrinking titles',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1024, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const workspaceWidth = 1024.0;
        final cartWidth = PosGridLayoutSpec.cartPanelWidthFor(workspaceWidth);
        final sidebarWidth =
            PosGridLayoutSpec.categorySidebarWidthFor(workspaceWidth);
        final gridWidth = workspaceWidth - cartWidth - sidebarWidth - 1.0;
        final layout = PosGridLayoutSpec.resolveForGridWidth(gridWidth);

        expect(layout.crossAxisCount, equals(3));

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
            ),
            home: Scaffold(
              body: SizedBox(
                width: gridWidth,
                height: 680,
                child: GridView.builder(
                  padding: EdgeInsets.fromLTRB(
                    layout.padding,
                    layout.padding,
                    layout.rightPadding,
                    layout.padding,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: layout.crossAxisCount,
                    crossAxisSpacing: layout.spacing,
                    mainAxisSpacing: layout.spacing,
                    childAspectRatio: layout.childAspectRatio,
                  ),
                  itemCount: 12,
                  itemBuilder: (context, index) {
                    return PosProductTile(
                      key: ValueKey('tile-$index'),
                      name: index.isEven
                          ? 'Chicken Biryani Special'
                          : 'Bottled Water',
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
        final t0 = tester.getRect(find.byKey(const ValueKey('tile-0')));
        final t2 = tester.getRect(find.byKey(const ValueKey('tile-2')));
        final t3 = tester.getRect(find.byKey(const ValueKey('tile-3')));

        expect((t0.top - t2.top).abs(), lessThan(1.0));
        expect(t3.top, greaterThan(t0.bottom));
        expect(t0.width, inInclusiveRange(175.0, 205.0));
        expect(t0.height, inInclusiveRange(108.0, 128.0));

        final shortTitleText =
            tester.widget<Text>(find.text('Bottled Water').first);
        final mediumTitleText =
            tester.widget<Text>(find.text('Chicken Biryani Special').first);
        expect(shortTitleText.style?.fontSize ?? 0, greaterThanOrEqualTo(15.0));
        expect(
            mediumTitleText.style?.fontSize ?? 0, greaterThanOrEqualTo(13.5));
      },
    );

    test('PosGridLayoutSpec scales column density cleanly across POS screen widths',
        () {
      double gridWidthFor(double workspaceWidth) =>
          workspaceWidth -
          PosGridLayoutSpec.cartPanelWidthFor(workspaceWidth) -
          PosGridLayoutSpec.categorySidebarWidthFor(workspaceWidth) -
          1.0;

      // 800x600 compact POS terminal -> 3 columns
      expect(
        PosGridLayoutSpec.resolveForGridWidth(gridWidthFor(800)).crossAxisCount,
        equals(3),
      );
      // 1024x768 POS terminal (with or without MainScreen rail) -> 3 columns
      expect(
        PosGridLayoutSpec.resolveForGridWidth(gridWidthFor(944)).crossAxisCount,
        equals(3),
      );
      expect(
        PosGridLayoutSpec.resolveForGridWidth(gridWidthFor(1024)).crossAxisCount,
        equals(3),
      );
      // 1280x800 and 1366x768 -> 4 columns
      expect(
        PosGridLayoutSpec.resolveForGridWidth(gridWidthFor(1280)).crossAxisCount,
        equals(4),
      );
      // 1920x1080 (scaled to ~1794px) -> >= 6 columns
      expect(
        PosGridLayoutSpec.resolveForGridWidth(gridWidthFor(1794)).crossAxisCount,
        greaterThanOrEqualTo(6),
      );
    });
  });
}
