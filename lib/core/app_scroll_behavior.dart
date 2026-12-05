import 'dart:ui';
import 'package:flutter/material.dart';

/// App-wide scroll behavior enabling drag-scrolling across touch,
/// mouse-emulated POS touchscreens, stylus, trackpad, and unknown pointers
/// across every screen, list, grid, and modal dialog.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.unknown,
      };
}

/// Touch-first scroll behavior for POS surfaces: supports all drag pointer
/// devices with iPad-style momentum bounce physics.
class PosTouchScrollBehavior extends AppScrollBehavior {
  const PosTouchScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const BouncingScrollPhysics(
      parent: AlwaysScrollableScrollPhysics(),
    );
  }
}
