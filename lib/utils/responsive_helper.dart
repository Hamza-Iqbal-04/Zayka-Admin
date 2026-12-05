import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class DisplayViewportScope extends InheritedWidget {
  final Size viewportSize;
  final double uiScale;
  final double textScale;
  final bool autoScale;

  const DisplayViewportScope({
    super.key,
    required this.viewportSize,
    required this.uiScale,
    required this.textScale,
    required this.autoScale,
    required super.child,
  });

  static DisplayViewportScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<DisplayViewportScope>();
  }

  @override
  bool updateShouldNotify(DisplayViewportScope oldWidget) {
    return viewportSize != oldWidget.viewportSize ||
        uiScale != oldWidget.uiScale ||
        textScale != oldWidget.textScale ||
        autoScale != oldWidget.autoScale;
  }
}

class DisplayScaleValues {
  final double uiScale;
  final double textScale;

  const DisplayScaleValues({
    required this.uiScale,
    required this.textScale,
  });
}

class AppDisplayScaler extends StatelessWidget {
  final double uiScale;
  final double textScale;
  final bool autoScale;
  final Widget child;

  const AppDisplayScaler({
    super.key,
    required this.uiScale,
    required this.textScale,
    this.autoScale = false,
    required this.child,
  });

  static double _safeScale(double value, double min, double max) {
    if (!value.isFinite) return 1.0;
    return value.clamp(min, max).toDouble();
  }

  static double _lerpDouble(double start, double end, double t) {
    final safeT = t.clamp(0.0, 1.0).toDouble();
    return start + ((end - start) * safeT);
  }

  static double _roundScale(double value) {
    return ((value * 100).round() / 100).toDouble();
  }

  static DisplayScaleValues autoScaleForViewport(Size viewportSize) {
    if (ResponsiveHelper.isPhoneForSize(viewportSize)) {
      return const DisplayScaleValues(uiScale: 1.0, textScale: 1.0);
    }

    final width = viewportSize.width;
    final height = viewportSize.height;
    var uiScale = 1.0;

    if (width < 720) {
      uiScale = _lerpDouble(0.96, 1.0, (width - 600) / 120);
    } else if (width < 1280) {
      uiScale = 1.0;
      if (height < 650) {
        final shortViewportPressure =
            ((650 - height) / 250).clamp(0.0, 1.0).toDouble();
        uiScale -= shortViewportPressure * 0.04;
      }
    } else if (width < 1600) {
      uiScale = _lerpDouble(1.0, 1.04, (width - 1280) / 320);
    } else if (width < 2240) {
      uiScale = _lerpDouble(1.04, 1.10, (width - 1600) / 640);
    } else {
      // 4K and ultra-wide monitors (> 2240px): scale up smoothly
      uiScale = _lerpDouble(1.10, 1.30, (width - 2240) / 1600);
    }

    uiScale = uiScale.clamp(0.96, 1.30).toDouble();
    var textScale = 1.0 + ((uiScale - 1.0) * 0.45);
    textScale = textScale.clamp(0.98, 1.15).toDouble();

    return DisplayScaleValues(
      uiScale: _roundScale(uiScale),
      textScale: _roundScale(textScale),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final media = MediaQuery.of(context);
        final fallbackSize = media.size;
        final viewportSize = Size(
          constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : fallbackSize.width,
          constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : fallbackSize.height,
        );
        final effectiveScale = autoScale
            ? autoScaleForViewport(viewportSize)
            : DisplayScaleValues(
                uiScale: _safeScale(uiScale, 0.50, 2.00),
                textScale: _safeScale(textScale, 0.50, 2.00),
              );
        final safeUiScale = _safeScale(effectiveScale.uiScale, 0.50, 2.00);
        final safeTextScale = _safeScale(effectiveScale.textScale, 0.50, 2.00);
        final scaledSize = Size(
          viewportSize.width / safeUiScale,
          viewportSize.height / safeUiScale,
        );
        final theme = Theme.of(context);
        final shouldScaleUi = (safeUiScale - 1.0).abs() > 0.005;
        final scaledMedia = MediaQuery(
          data: media.copyWith(
            size: shouldScaleUi ? scaledSize : viewportSize,
            textScaler: TextScaler.linear(safeTextScale),
          ),
          child: child,
        );
        final scaledChild = shouldScaleUi
            ? Transform.scale(
                scale: safeUiScale,
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: scaledSize.width,
                  height: scaledSize.height,
                  child: scaledMedia,
                ),
              )
            : SizedBox.expand(child: scaledMedia);

        return SizedBox(
          width: viewportSize.width,
          height: viewportSize.height,
          child: ColoredBox(
            color: theme.scaffoldBackgroundColor,
            child: ClipRect(
              child: DisplayViewportScope(
                viewportSize: viewportSize,
                uiScale: safeUiScale,
                textScale: safeTextScale,
                autoScale: autoScale,
                child: scaledChild,
              ),
            ),
          ),
        );
      },
    );
  }
}

class ResponsiveHelper {
  static const double phoneWidthBreakpoint = 600;
  static const double phoneLandscapeHeightBreakpoint = 430;
  static const double phoneLandscapeWidthBreakpoint = 950;
  static const double desktopWidthBreakpoint = 1100;
  static bool debugLayoutLogging = false;

  /// True phones keep the mobile app experience. Tablets and iPads use the
  /// large workspace even when their portrait width is below desktop widths.
  /// Use width as the main signal so touch laptops and short browser windows
  /// do not fall into the mobile shell just because their height is small.
  static bool isPhoneForSize(Size size) {
    if (size.width < phoneWidthBreakpoint) return true;
    final isSmallPhoneLandscape =
        size.height <= phoneLandscapeHeightBreakpoint &&
            size.width <= phoneLandscapeWidthBreakpoint;
    return isSmallPhoneLandscape;
  }

  static bool isLargeWorkspaceForSize(Size size) => !isPhoneForSize(size);

  static bool isCompactWithinLargeForSize(Size size) =>
      isLargeWorkspaceForSize(size) && size.width < desktopWidthBreakpoint;

  static bool isDesktopForSize(Size size) =>
      size.width >= desktopWidthBreakpoint;

  static bool isTabletForSize(Size size) =>
      isLargeWorkspaceForSize(size) && !isDesktopForSize(size);

  static Size viewportSizeOf(BuildContext context) =>
      DisplayViewportScope.maybeOf(context)?.viewportSize ??
      MediaQuery.sizeOf(context);

  static bool isPhone(BuildContext context) =>
      isPhoneForSize(viewportSizeOf(context));

  static bool isMobile(BuildContext context) => isPhone(context);

  static bool isLargeWorkspace(BuildContext context) =>
      isLargeWorkspaceForSize(viewportSizeOf(context));

  static bool isTablet(BuildContext context) =>
      isTabletForSize(viewportSizeOf(context));

  static bool isDesktop(BuildContext context) =>
      isDesktopForSize(viewportSizeOf(context));

  static bool isCompactWithinLarge(BuildContext context) =>
      isCompactWithinLargeForSize(viewportSizeOf(context));

  static String layoutModeForSize(Size size) {
    if (isPhoneForSize(size)) return 'phone';
    if (size.width >= desktopWidthBreakpoint) return 'desktop';
    return 'large-tablet';
  }

  static String displayLabelForSize(Size size) {
    if (isPhoneForSize(size)) {
      return size.width >= size.height ? 'phone landscape' : 'phone portrait';
    }
    if (isDesktopForSize(size)) return 'desktop/laptop';
    return size.width >= size.height
        ? 'iPad/tablet landscape'
        : 'iPad/tablet portrait';
  }

  static String describeSize(Size size) {
    return 'width=${size.width.toStringAsFixed(0)}, '
        'height=${size.height.toStringAsFixed(0)}, '
        'shortest=${size.shortestSide.toStringAsFixed(0)}, '
        'mode=${layoutModeForSize(size)}';
  }

  static void debugLogLayout(BuildContext context, {String source = 'layout'}) {
    if (!kDebugMode || !debugLayoutLogging) return;
    debugPrint('[$source] ${describeSize(viewportSizeOf(context))}');
  }

  static double getWidth(BuildContext context) =>
      MediaQuery.of(context).size.width;

  static int getGridCrossAxisCount(BuildContext context,
      {int mobile = 2, int tablet = 4, int desktop = 6}) {
    if (isDesktop(context)) return desktop;
    if (isTablet(context)) return tablet;
    return mobile;
  }

  /// Bounds dialog dimensions within the active viewport so modals never clip
  /// vertically or horizontally on 1024x768 displays.
  static BoxConstraints dialogConstraints(
    BuildContext context, {
    required double maxWidth,
    required double maxHeight,
    double minWidth = 280,
    double minHeight = 200,
    EdgeInsets insetPadding =
        const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
  }) {
    final size = viewportSizeOf(context);
    final availableWidth =
        math.max(minWidth, size.width - insetPadding.horizontal);
    final availableHeight =
        math.max(minHeight, size.height - insetPadding.vertical);
    return BoxConstraints(
      maxWidth: math.min(maxWidth, availableWidth),
      maxHeight: math.min(maxHeight, availableHeight),
    );
  }

  /// Scales content padding smoothly for compact-large inner containers.
  static double contentPaddingValue(double availableWidth) {
    if (availableWidth < 680) return 14.0;
    if (availableWidth < 960) return 16.0;
    if (availableWidth < 1180) return 24.0;
    return 32.0;
  }

  static EdgeInsets contentPadding(double availableWidth) =>
      EdgeInsets.all(contentPaddingValue(availableWidth));

  static bool isTightInnerWidth(double availableWidth) => availableWidth < 900;
}

class ResponsiveLayout extends StatelessWidget {
  final Widget mobile;
  final Widget? tablet;
  final Widget? desktop;

  const ResponsiveLayout({
    super.key,
    required this.mobile,
    this.tablet,
    this.desktop,
  });

  @override
  Widget build(BuildContext context) {
    final size = ResponsiveHelper.viewportSizeOf(context);
    if (ResponsiveHelper.isDesktopForSize(size)) {
      return desktop ?? tablet ?? mobile;
    }
    if (ResponsiveHelper.isTabletForSize(size)) {
      return tablet ?? mobile; // Clean tablet fallback without jumping to desktop
    }
    return mobile;
  }
}

/// Centered max-width container wrapper for large/ultra-wide screens (Issue 3.3).
/// Prevents forms, dashboards, and tables from stretching edge-to-edge on 4K/5K displays.
class ConstrainedContentWrapper extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final AlignmentGeometry alignment;
  final EdgeInsetsGeometry padding;

  const ConstrainedContentWrapper({
    super.key,
    required this.child,
    this.maxWidth = 1600.0,
    this.alignment = Alignment.topCenter,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: Padding(
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      ),
    );
  }
}

