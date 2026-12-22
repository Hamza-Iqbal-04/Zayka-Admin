// lib/Screens/kiosk/customer_kiosk_screen.dart
// Root fullscreen orchestrator for the McDonald's Customer Self-Service Kiosk.
// Complete page transitions: Attract -> Dining Option -> Menu -> Cart -> Confirmation.
// Inactivity countdown warning ("Are you still there?"), Out-of-Service overlay, and wakelock.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../Widgets/notification.dart';
import 'kiosk_attract_screen.dart';
import 'kiosk_cart_screen.dart';
import 'kiosk_confirmation_screen.dart';
import 'kiosk_dining_option_screen.dart';
import 'kiosk_manager_panel_dialog.dart';
import 'kiosk_menu_screen.dart';
import 'kiosk_out_of_service_screen.dart';

class CustomerKioskScreen extends StatefulWidget {
  const CustomerKioskScreen({super.key});

  @override
  State<CustomerKioskScreen> createState() => _CustomerKioskScreenState();
}

class _CustomerKioskScreenState extends State<CustomerKioskScreen>
    with WidgetsBindingObserver {
  Timer? _inactivityTimer;
  Timer? _warningCountdownTimer;
  int _warningSecondsRemaining = 15;

  KioskSettings _settings = const KioskSettings();
  bool _settingsLoaded = false;
  StreamSubscription<KioskSettings>? _settingsSub;

  @override
  void initState() {
    super.initState();
    OrderNotificationService.setCustomerKioskActive(true);
    WidgetsBinding.instance.addObserver(this);
    _enterImmersiveMode();
    _enableWakelock();
    _loadSettings();
  }

  @override
  void dispose() {
    OrderNotificationService.setCustomerKioskActive(false);
    _inactivityTimer?.cancel();
    _warningCountdownTimer?.cancel();
    _universalManagerTapTimer?.cancel();
    _settingsSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    CustomerKioskService.instance.stopTelemetryHeartbeat();
    _exitImmersiveMode();
    _disableWakelock();
    super.dispose();
  }

  // ── System UI ──────────────────────────────────────────────────────────────

  void _enterImmersiveMode() {
    if (kIsWeb) return;
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)
          .catchError((_) {});
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]).catchError((_) {});
    } catch (_) {}
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (kIsWeb) return;
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isNotEmpty) {
      final bottomInset = views.first.viewInsets.bottom;
      if (bottomInset == 0) {
        _enterImmersiveMode();
      }
    }
  }

  void _exitImmersiveMode() {
    if (kIsWeb) return;
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
          .catchError((_) {});
      SystemChrome.setPreferredOrientations(DeviceOrientation.values)
          .catchError((_) {});
    } catch (_) {}
  }

  void _enableWakelock() async {
    if (kIsWeb) return;
    try {
      await WakelockPlus.enable();
    } catch (_) {}
  }

  void _disableWakelock() async {
    if (kIsWeb) return;
    try {
      await WakelockPlus.disable();
    } catch (_) {}
  }

  // ── Settings ───────────────────────────────────────────────────────────────

  void _loadSettings() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final branchId = kiosk.activeBranchId;
    final initial = await CustomerKioskService.instance.getSettings(
      branchId: branchId.isEmpty ? null : branchId,
    );
    if (!mounted) return;
    setState(() {
      _settings = initial;
      _settingsLoaded = true;
    });
    kiosk.updateSettings(initial);
    _resetInactivityTimer();

    _settingsSub?.cancel();
    _settingsSub = CustomerKioskService.instance
        .watchSettings(branchId: branchId.isEmpty ? null : branchId)
        .listen((live) {
      if (!mounted) return;
      setState(() => _settings = live);
      context.read<CustomerKioskProvider>().updateSettings(live);
    }, onError: (_) {});

    final deviceId =
        await CustomerKioskService.instance.getOrCreateDeviceId(branchId);
    CustomerKioskService.instance.startTelemetryHeartbeat(
      branchId: branchId,
      settings: initial,
      deviceId: deviceId,
    );
  }

  // ── Inactivity Timer with Grace Countdown ─────────────────────────────────

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    _warningCountdownTimer?.cancel();

    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.inactivityWarningVisible) {
      kiosk.hideInactivityWarning();
    }

    if (kiosk.currentPage == KioskPage.attract ||
        kiosk.currentPage == KioskPage.confirmation ||
        kiosk.isOutOfService ||
        !kiosk.isBranchOpen ||
        kiosk.isPaymentInProgress) {
      return; // Do not time out on attract, confirmation, out-of-service, or during payment
    }

    final totalTimeout = _settingsLoaded
        ? _settings.inactivityTimeoutSeconds
        : 60;
    final warningDuration = _settingsLoaded
        ? _settings.inactivityWarningSeconds
        : 15;

    final primaryWait = (totalTimeout - warningDuration).clamp(10, 300);

    _inactivityTimer = Timer(Duration(seconds: primaryWait), _triggerInactivityWarning);
  }

  void _triggerInactivityWarning() {
    if (!mounted) return;
    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.currentPage == KioskPage.attract ||
        kiosk.currentPage == KioskPage.confirmation ||
        kiosk.isPaymentInProgress) {
      return;
    }

    final warningDuration = _settingsLoaded
        ? _settings.inactivityWarningSeconds
        : 15;

    setState(() {
      _warningSecondsRemaining = warningDuration;
    });
    kiosk.showInactivityWarning(warningDuration);

    _warningCountdownTimer?.cancel();
    _warningCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }

      final currentKiosk = context.read<CustomerKioskProvider>();
      if (currentKiosk.isPaymentInProgress) {
        timer.cancel();
        currentKiosk.hideInactivityWarning();
        return;
      }

      setState(() {
        _warningSecondsRemaining--;
      });
      currentKiosk.updateInactivityCountdown(_warningSecondsRemaining);

      if (_warningSecondsRemaining <= 0) {
        timer.cancel();
        _handleCompleteSessionExpiry();
      }
    });
  }

  int _universalManagerTapCount = 0;
  Timer? _universalManagerTapTimer;

  void _handleUniversalManagerTap() {
    _universalManagerTapCount++;
    _universalManagerTapTimer?.cancel();
    _universalManagerTapTimer = Timer(const Duration(milliseconds: 2200), () {
      _universalManagerTapCount = 0;
    });
    if (_universalManagerTapCount >= 5) {
      _universalManagerTapCount = 0;
      _showManagerPanel();
    }
  }

  void _handleCompleteSessionExpiry() {
    if (!mounted) return;
    final currentRoute = ModalRoute.of(context);
    if (currentRoute != null) {
      Navigator.of(context).popUntil((route) => route == currentRoute);
    }
    final kiosk = context.read<CustomerKioskProvider>();
    kiosk.hideInactivityWarning();
    kiosk.clearCart();
    kiosk.goToPage(KioskPage.attract);
  }

  // ── Manager Control Panel ──────────────────────────────────────────────────

  void _showManagerPanel() {
    KioskManagerPanelDialog.show(context).then((confirmedExit) {
      if (confirmedExit == true && mounted) {
        context.read<CustomerKioskProvider>().deactivate();
        Navigator.of(context).pop();
      }
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false, // Disallow system back gestures
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Listener(
          // Reset timer on any screen interaction
          onPointerDown: (_) => _resetInactivityTimer(),
          child: Consumer<CustomerKioskProvider>(
            builder: (context, kiosk, _) {
              final isClosed = !kiosk.isBranchOpen || kiosk.isOutOfService;

              return Stack(
                children: [
                  // Main Page Switcher
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    switchInCurve: Curves.easeInOut,
                    switchOutCurve: Curves.easeInOut,
                    child: _buildPage(kiosk.currentPage, kiosk),
                  ),

                  // Out of Service / Maintenance Overlay
                  if (isClosed)
                    KioskOutOfServiceScreen(
                      settings: _settings,
                      onExitConfirmed: () {
                        kiosk.deactivate();
                        Navigator.of(context).pop();
                      },
                    ),

                  // Inactivity Grace Countdown Overlay ("Are you still there?")
                  if (kiosk.inactivityWarningVisible && !isClosed)
                    _InactivityWarningOverlay(
                      secondsRemaining: _warningSecondsRemaining,
                      isAr: kiosk.isArabic,
                      onStillHere: _resetInactivityTimer,
                    ),

                  // Universal Manager Emergency Secret Gesture Area (5 taps at top-center, clear of Back button)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 36,
                    child: Center(
                      child: SizedBox(
                        width: 90,
                        height: 36,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: _handleUniversalManagerTap,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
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
          branchIds: kiosk.activeBranchIds,
          onTap: () => kiosk.goToPage(KioskPage.diningOption),
          onSelectOrderType: (type) {
            kiosk.setOrderType(type);
            kiosk.goToPage(KioskPage.menu);
          },
          onManagerLongPress: _showManagerPanel,
        );

      case KioskPage.diningOption:
        return KioskDiningOptionScreen(
          key: const ValueKey('dining_option'),
          settings: _settings,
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
          onDone: () => kiosk.resetAfterConfirmation(),
        );
    }
  }
}

// ── McDonald's Style Inactivity Warning Overlay ───────────────────────────────

class _InactivityWarningOverlay extends StatelessWidget {
  final int secondsRemaining;
  final bool isAr;
  final VoidCallback onStillHere;

  const _InactivityWarningOverlay({
    required this.secondsRemaining,
    required this.isAr,
    required this.onStillHere,
  });

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
      color: Colors.black.withValues(alpha: 0.75),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Container(
            margin: const EdgeInsets.all(32),
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 36),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(32),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black45,
                  blurRadius: 40,
                  offset: Offset(0, 16),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Animated timer circle
                Container(
                  width: 90,
                  height: 90,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF3C7),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xFFFFBC0D),
                      width: 4,
                    ),
                  ),
                  child: Center(
                    child: Text(
                      '$secondsRemaining',
                      style: const TextStyle(
                        fontSize: 36,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFFB45309),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 24),

                Text(
                  isAr ? 'هل ما زلت تطلب؟' : 'Are You Still There?',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFF111827),
                  ),
                ),

                const SizedBox(height: 10),

                Text(
                  isAr
                      ? 'ستنتهي جلستك ويتم مسح السلة لحماية خصوصيتك خلال $secondsRemaining ثانية.'
                      : 'Your session will expire in $secondsRemaining seconds to protect your privacy.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    color: Color(0xFF6B7280),
                    height: 1.3,
                  ),
                ),

                const SizedBox(height: 32),

                // "I'M STILL HERE!" McDonald's Yellow Button
                SizedBox(
                  width: double.infinity,
                  height: 60,
                  child: ElevatedButton(
                    onPressed: onStillHere,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFFBC0D),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      isAr ? 'نعم، ما زلت هنا!' : "I'M STILL HERE!",
                      style: const TextStyle(
                        color: Color(0xFF121212),
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }
}
