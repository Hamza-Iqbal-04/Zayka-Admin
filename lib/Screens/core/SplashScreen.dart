import 'dart:async';

import 'package:flutter/material.dart';

import '../../Widgets/Authorization.dart';
import '../../Widgets/QoreLoadingScreen.dart';
import '../../utils/web_boot_splash.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  Timer? _navigationTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _hideBootSplashAfterPaint();
    });
    _navigationTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) =>
              const AuthWrapper(),
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              child,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      );
    });
  }

  Future<void> _hideBootSplashAfterPaint() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    hideWebBootSplash();
  }

  @override
  void dispose() {
    _navigationTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const QoreLoadingScreen(
      title: 'Qore Admin',
      message: 'Restaurant Management Suite',
      status: 'Starting secure workspace',
    );
  }
}
