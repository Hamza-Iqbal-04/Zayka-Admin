import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../Widgets/Authorization.dart';
import '../../utils/web_boot_splash.dart';

/// Thin bootstrap entry-point.
///
/// Renders [AuthWrapper] directly as its child (no navigation hop) and
/// dismisses the HTML boot splash after Flutter has fully composited its
/// first frame. The extra [SchedulerBinding.instance.endOfFrame] wait
/// guarantees CanvasKit has painted the Scaffold background *to the screen*
/// before the HTML overlay fades, eliminating the brief blank flash.
///
/// A 3-second timeout is applied to [endOfFrame] to prevent Safari from
/// hanging indefinitely when the browser throttles background/inactive tabs
/// (e.g. low-power mode, iPadOS tab switching). If the timeout fires, the
/// splash is still hidden — the user will see the Flutter frame as soon as
/// the browser resumes the render loop.
class SplashScreen extends StatefulWidget {
  final Widget? child;
  const SplashScreen({super.key, this.child});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    // Wait for the widget's first frame to be scheduled…
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // …then wait for it to finish rasterising (pixels on screen),
      // with a 3-second timeout so Safari tab-throttling cannot hang this
      // indefinitely and leave the HTML splash overlay on screen forever.
      try {
        await SchedulerBinding.instance.endOfFrame
            .timeout(const Duration(seconds: 3));
      } catch (_) {
        // Timeout or other error — proceed anyway; Flutter has rendered.
      }
      // …then one more microtask tick so CanvasKit's GL swap has completed.
      await Future.microtask(() {});
      // Now the Scaffold background is definitely visible. Safe to fade out.
      hideWebBootSplash();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child ?? const AuthWrapper();
}
