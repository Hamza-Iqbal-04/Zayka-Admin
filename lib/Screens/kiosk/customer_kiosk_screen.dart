// lib/Screens/kiosk/customer_kiosk_screen.dart
// Root fullscreen wrapper for the customer self-service kiosk.
// Pushed as Navigator.push — completely separate from the admin UI.
// Back button is blocked. System UI hidden. Screen kept awake.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import 'kiosk_attract_screen.dart';
import 'kiosk_cart_screen.dart';
import 'kiosk_confirmation_screen.dart';
import 'kiosk_manager_exit_dialog.dart';
import 'kiosk_menu_screen.dart';

class CustomerKioskScreen extends StatefulWidget {
  const CustomerKioskScreen({super.key});

  @override
  State<CustomerKioskScreen> createState() => _CustomerKioskScreenState();
}

class _CustomerKioskScreenState extends State<CustomerKioskScreen>
    with WidgetsBindingObserver {
  Timer? _inactivityTimer;
  KioskSettings _settings = const KioskSettings();
  bool _settingsLoaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _enterImmersiveMode();
    _enableWakelock();
    _loadSettings();
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _exitImmersiveMode();
    _disableWakelock();
    super.dispose();
  }

  // ── System UI ──────────────────────────────────────────────────────────────

  void _enterImmersiveMode() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // Re-enforce immersive mode when keyboard is dismissed (bottom inset returns to 0)
    final bottomInset = WidgetsBinding.instance.window.viewInsets.bottom;
    if (bottomInset == 0) {
      _enterImmersiveMode();
    }
  }

  void _exitImmersiveMode() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  void _enableWakelock() async {
    try {
      await WakelockPlus.enable();
    } catch (_) {}
  }

  void _disableWakelock() async {
    try {
      await WakelockPlus.disable();
    } catch (_) {}
  }

  // ── Settings ───────────────────────────────────────────────────────────────

  void _loadSettings() async {
    final settings = await CustomerKioskService.instance.getSettings();
    if (mounted) {
      setState(() {
        _settings = settings;
        _settingsLoaded = true;
      });
      _resetInactivityTimer();
    }
  }

  // ── Inactivity timer ───────────────────────────────────────────────────────

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    final timeout = _settingsLoaded
        ? _settings.inactivityTimeoutSeconds
        : 60;
    _inactivityTimer = Timer(Duration(seconds: timeout), _handleInactivity);
  }

  void _handleInactivity() {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst); // Dismiss open modals
    final kioskProvider = context.read<CustomerKioskProvider>();
    kioskProvider.clearCart();
    kioskProvider.goToPage(KioskPage.attract);
  }

  // ── Exit dialog ────────────────────────────────────────────────────────────

  void _showExitDialog() {
    showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const KioskManagerExitDialog(),
    ).then((confirmed) {
      if (confirmed == true && mounted) {
        context.read<CustomerKioskProvider>().deactivate();
        Navigator.of(context).pop();
      }
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false, // Block all back-button navigation
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Listener(
          // Reset inactivity timer on any touch
          onPointerDown: (_) => _resetInactivityTimer(),
          child: Stack(
            children: [
              // ── Main content ──
              Consumer<CustomerKioskProvider>(
                builder: (context, kiosk, _) {
                  return Stack(
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        switchInCurve: Curves.easeInOut,
                        switchOutCurve: Curves.easeInOut,
                        child: _buildPage(kiosk.currentPage, kiosk),
                      ),
                      if (!kiosk.isBranchOpen)
                        Container(
                          color: Colors.white.withValues(alpha: 0.95),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.storefront_rounded, size: 80, color: Color(0xFF6B7280)),
                                const SizedBox(height: 24),
                                Text(
                                  kiosk.isArabic ? 'المطعم مغلق حالياً' : 'Sorry, we are currently closed',
                                  style: const TextStyle(
                                    fontSize: 32,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF111827),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPage(KioskPage page, CustomerKioskProvider kiosk) {
    switch (page) {
      case KioskPage.attract:
        return KioskAttractScreen(
          key: const ValueKey('attract'),
          settings: _settings,
          onTap: () => kiosk.goToPage(KioskPage.menu),
          onManagerLongPress: _showExitDialog,
        );
      case KioskPage.menu:
        return KioskMenuScreen(
          key: const ValueKey('menu'),
          settings: _settings,
        );
      case KioskPage.cart:
        return KioskCartScreen(
          key: const ValueKey('cart'),
          settings: _settings,
        );
      case KioskPage.confirmation:
        return KioskConfirmationScreen(
          key: const ValueKey('confirm'),
          settings: _settings,
          onDone: () {
            kiosk.resetAfterConfirmation();
          },
        );
    }
  }
}
