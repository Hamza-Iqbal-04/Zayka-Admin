import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/responsive_helper.dart';

void main() {
  group('ResponsiveHelper tablet workspace classification', () {
    test('keeps true phones on the mobile layout', () {
      const phonePortrait = Size(390, 844);
      const phoneLandscape = Size(844, 390);

      expect(ResponsiveHelper.isPhoneForSize(phonePortrait), isTrue);
      expect(ResponsiveHelper.isLargeWorkspaceForSize(phonePortrait), isFalse);
      expect(ResponsiveHelper.layoutModeForSize(phonePortrait), 'phone');

      expect(ResponsiveHelper.isPhoneForSize(phoneLandscape), isTrue);
      expect(ResponsiveHelper.isLargeWorkspaceForSize(phoneLandscape), isFalse);
      expect(ResponsiveHelper.layoutModeForSize(phoneLandscape), 'phone');
    });

    test('routes common iPad and tablet sizes to the large workspace', () {
      const iPad10Portrait = Size(768, 1024);
      const iPad10Landscape = Size(1024, 768);
      const iPadAirPortrait = Size(834, 1194);
      const iPadProPortrait = Size(1024, 1366);

      for (final size in [
        iPad10Portrait,
        iPad10Landscape,
        iPadAirPortrait,
        iPadProPortrait,
      ]) {
        expect(ResponsiveHelper.isPhoneForSize(size), isFalse);
        expect(ResponsiveHelper.isLargeWorkspaceForSize(size), isTrue);
        expect(ResponsiveHelper.isCompactWithinLargeForSize(size), isTrue);
        expect(ResponsiveHelper.layoutModeForSize(size), 'large-tablet');
      }
    });

    test('routes desktop viewports to the desktop large workspace', () {
      const desktop = Size(1366, 768);

      expect(ResponsiveHelper.isPhoneForSize(desktop), isFalse);
      expect(ResponsiveHelper.isLargeWorkspaceForSize(desktop), isTrue);
      expect(ResponsiveHelper.isDesktopForSize(desktop), isTrue);
      expect(ResponsiveHelper.isCompactWithinLargeForSize(desktop), isFalse);
      expect(ResponsiveHelper.layoutModeForSize(desktop), 'desktop');
    });

    test('routes wide short touch laptop browsers to the large workspace', () {
      const hpTouchLaptopShort = Size(1024, 576);
      const browserZoomedWide = Size(900, 520);

      for (final size in [hpTouchLaptopShort, browserZoomedWide]) {
        expect(ResponsiveHelper.isPhoneForSize(size), isFalse);
        expect(ResponsiveHelper.isLargeWorkspaceForSize(size), isTrue);
        expect(ResponsiveHelper.layoutModeForSize(size), 'large-tablet');
      }
    });

    testWidgets(
      'display scaling preserves large workspace mode from the real viewport',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 576);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        bool? isLargeWorkspace;
        Size? scaledLogicalSize;
        double? scaledTextSize;

        await tester.pumpWidget(
          MaterialApp(
            home: AppDisplayScaler(
              uiScale: 2.0,
              textScale: 2.0,
              child: Builder(
                builder: (context) {
                  isLargeWorkspace = ResponsiveHelper.isLargeWorkspace(context);
                  scaledLogicalSize = MediaQuery.sizeOf(context);
                  scaledTextSize = MediaQuery.textScalerOf(context).scale(16);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        expect(isLargeWorkspace, isTrue);
        expect(scaledLogicalSize!.width, closeTo(1024 / 2.0, 0.1));
        expect(scaledLogicalSize!.height, closeTo(576 / 2.0, 0.1));
        expect(scaledTextSize, closeTo(32, 0.1));
      },
    );

    testWidgets('auto display scaling uses viewport comfort without mode flip',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 576);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      bool? isLargeWorkspace;
      double? effectiveUiScale;
      double? effectiveTextScale;

      await tester.pumpWidget(
        MaterialApp(
          home: AppDisplayScaler(
            uiScale: 2.0,
            textScale: 2.0,
            autoScale: true,
            child: Builder(
              builder: (context) {
                isLargeWorkspace = ResponsiveHelper.isLargeWorkspace(context);
                final scope = DisplayViewportScope.maybeOf(context);
                effectiveUiScale = scope?.uiScale;
                effectiveTextScale = scope?.textScale;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(isLargeWorkspace, isTrue);
      expect(effectiveUiScale, closeTo(0.99, 0.001));
      expect(effectiveTextScale, closeTo(0.99, 0.001));
    });

    test('auto display scaling adapts continuously to common workspaces', () {
      const cases = [
        (Size(390, 844), DisplayScaleValues(uiScale: 1.0, textScale: 1.0)),
        (Size(768, 1024), DisplayScaleValues(uiScale: 1.0, textScale: 1.0)),
        (Size(900, 520), DisplayScaleValues(uiScale: 0.98, textScale: 0.99)),
        (Size(1024, 576), DisplayScaleValues(uiScale: 0.99, textScale: 0.99)),
        (Size(1366, 768), DisplayScaleValues(uiScale: 1.01, textScale: 1.0)),
        (Size(1920, 1080), DisplayScaleValues(uiScale: 1.07, textScale: 1.03)),
      ];

      for (final entry in cases) {
        final actual = AppDisplayScaler.autoScaleForViewport(entry.$1);
        expect(
          actual.uiScale,
          closeTo(entry.$2.uiScale, 0.001),
          reason: 'UI scale for ${ResponsiveHelper.describeSize(entry.$1)}',
        );
        expect(
          actual.textScale,
          closeTo(entry.$2.textScale, 0.001),
          reason: 'Text scale for ${ResponsiveHelper.describeSize(entry.$1)}',
        );
      }
    });

    testWidgets('auto iPad landscape fills the real viewport without shrink',
        (tester) async {
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      Size? logicalSize;
      double? effectiveUiScale;

      await tester.pumpWidget(
        MaterialApp(
          home: AppDisplayScaler(
            uiScale: 0.50,
            textScale: 2.0,
            autoScale: true,
            child: Builder(
              builder: (context) {
                logicalSize = MediaQuery.sizeOf(context);
                effectiveUiScale =
                    DisplayViewportScope.maybeOf(context)?.uiScale;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(effectiveUiScale, closeTo(1.0, 0.001));
      expect(logicalSize, const Size(1024, 768));
    });

    testWidgets('display scaling keeps true phone viewports mobile',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      bool? isMobile;

      await tester.pumpWidget(
        MaterialApp(
          home: AppDisplayScaler(
            uiScale: 0.90,
            textScale: 1.20,
            child: Builder(
              builder: (context) {
                isMobile = ResponsiveHelper.isMobile(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(isMobile, isTrue);
    });
  });
}
