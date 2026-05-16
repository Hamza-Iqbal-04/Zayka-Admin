import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class ResponsiveHelper {
  static const double phoneShortestSideBreakpoint = 600;
  static const double desktopWidthBreakpoint = 1100;
  static bool debugLayoutLogging = false;

  /// True phones keep the mobile app experience. Tablets and iPads use the
  /// large workspace even when their portrait width is below desktop widths.
  static bool isPhoneForSize(Size size) =>
      size.shortestSide < phoneShortestSideBreakpoint;

  static bool isLargeWorkspaceForSize(Size size) => !isPhoneForSize(size);

  static bool isCompactWithinLargeForSize(Size size) =>
      isLargeWorkspaceForSize(size) && size.width < desktopWidthBreakpoint;

  static bool isDesktopForSize(Size size) =>
      size.width >= desktopWidthBreakpoint;

  static bool isTabletForSize(Size size) =>
      isLargeWorkspaceForSize(size) && !isDesktopForSize(size);

  static bool isPhone(BuildContext context) =>
      isPhoneForSize(MediaQuery.sizeOf(context));

  static bool isMobile(BuildContext context) => isPhone(context);

  static bool isLargeWorkspace(BuildContext context) =>
      isLargeWorkspaceForSize(MediaQuery.sizeOf(context));

  static bool isTablet(BuildContext context) =>
      isTabletForSize(MediaQuery.sizeOf(context));

  static bool isDesktop(BuildContext context) =>
      isDesktopForSize(MediaQuery.sizeOf(context));

  static bool isCompactWithinLarge(BuildContext context) =>
      isCompactWithinLargeForSize(MediaQuery.sizeOf(context));

  static String layoutModeForSize(Size size) {
    if (isPhoneForSize(size)) return 'phone';
    if (size.width >= desktopWidthBreakpoint) return 'desktop';
    return 'large-tablet';
  }

  static String describeSize(Size size) {
    return 'width=${size.width.toStringAsFixed(0)}, '
        'height=${size.height.toStringAsFixed(0)}, '
        'shortest=${size.shortestSide.toStringAsFixed(0)}, '
        'mode=${layoutModeForSize(size)}';
  }

  static void debugLogLayout(BuildContext context, {String source = 'layout'}) {
    if (!kDebugMode || !debugLayoutLogging) return;
    debugPrint('[$source] ${describeSize(MediaQuery.sizeOf(context))}');
  }

  static double getWidth(BuildContext context) =>
      MediaQuery.of(context).size.width;

  static int getGridCrossAxisCount(BuildContext context,
      {int mobile = 2, int tablet = 4, int desktop = 6}) {
    if (isDesktop(context)) return desktop;
    if (isTablet(context)) return tablet;
    return mobile;
  }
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
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return desktop ?? tablet ?? mobile;
    }
    return mobile;
  }
}
