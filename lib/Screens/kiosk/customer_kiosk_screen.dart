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
import '../../services/kiosk/kiosk_fullscreen.dart';
import '../../services/pos/pos_order_settings_service.dart';
import '../../Widgets/notification.dart';
import 'kiosk_attract_screen.dart';
import 'kiosk_brand_theme.dart';
import 'kiosk_cart_screen.dart';
import 'kiosk_confirmation_screen.dart';
import 'kiosk_manager_panel_dialog.dart';
import 'kiosk_menu_screen.dart';
import 'kiosk_out_of_service_screen.dart';

class CustomerKioskScreen extends StatefulWidget {
  /// Optional callback invoked when a manager confirms exiting kiosk mode.
  /// When omitted (embedded in Admin/POS), the route is popped.
  final VoidCallback? onExitKiosk;

  /// Label displayed on the manager exit button.
  final String exitButtonLabel;

  const CustomerKioskScreen({
    super.key,
    this.onExitKiosk,
    this.exitButtonLabel = 'EXIT TO POS DESKTOP',
  });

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
  bool _fullscreenEscaped = false;
  bool _iosHintDismissed = false;

  @override
  void initState() {
    super.initState();
    OrderNotificationService.setCustomerKioskActive(true);
    WidgetsBinding.instance.addObserver(this);
    _enterImmersiveMode();
    _enableWakelock();
    setKioskFullscreenLockActive(true);
    setKioskFullscreenExitCallback(_handleFullscreenEscaped);
    unawaited(PosOrderSettingsService.instance.ensureLoaded());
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
    setKioskFullscreenExitCallback(null);
    setKioskFullscreenLockActive(false);
    _exitImmersiveMode();
    _disableWakelock();
    super.dispose();
  }

  void _handleFullscreenEscaped() {
    if (!mounted) return;
    setState(() => _fullscreenEscaped = true);
  }

  Future<void> _resumeFullscreenLock() async {
    final ok = await enterKioskFullscreenLock();
    if (!mounted) return;
    if (ok || isKioskFullscreenActive()) {
      setState(() => _fullscreenEscaped = false);
    }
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
      CustomerKioskService.instance.updateTelemetrySettings(live);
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
  DateTime _lastInteractionAt = DateTime.now();
  DateTime? _backgroundedAt;

  void _onUserPointerActivity({bool isTapUp = false}) {
    if (isTapUp &&
        kIsWeb &&
        !isKioskIosBrowserTab() &&
        isKioskFullscreenSupported() &&
        !isKioskFullscreenActive()) {
      unawaited(enterKioskFullscreenLock());
    }
    final kiosk = context.read<CustomerKioskProvider>();
    // Never auto-dismiss the "Are You Still There?" warning on accidental edge
    // movement — require the user to tap the explicit button.
    if (kiosk.inactivityWarningVisible) return;
    final now = DateTime.now();
    // Throttle resets during continuous drags/scrolls (at most once per second).
    if (now.difference(_lastInteractionAt).inMilliseconds < 1000) return;
    _lastInteractionAt = now;
    _resetInactivityTimer();
  }

  void _onConfirmStillHere() {
    _lastInteractionAt = DateTime.now();
    _resetInactivityTimer(dismissWarning: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _backgroundedAt ??= DateTime.now();
      _inactivityTimer?.cancel();
      _warningCountdownTimer?.cancel();
    } else if (state == AppLifecycleState.resumed) {
      final bg = _backgroundedAt;
      _backgroundedAt = null;
      if (bg != null && mounted) {
        final totalTimeout = _settingsLoaded
            ? _settings.inactivityTimeoutSeconds
            : 60;
        final elapsed = DateTime.now().difference(bg).inSeconds;
        final kiosk = context.read<CustomerKioskProvider>();
        if (elapsed >= totalTimeout &&
            kiosk.currentPage != KioskPage.attract &&
            kiosk.currentPage != KioskPage.confirmation &&
            !kiosk.isPaymentInProgress) {
          _handleCompleteSessionExpiry();
          return;
        }
      }
      _resetInactivityTimer();
    }
  }

  void _resetInactivityTimer({bool dismissWarning = false}) {
    _inactivityTimer?.cancel();
    _warningCountdownTimer?.cancel();

    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.inactivityWarningVisible) {
      if (dismissWarning) {
        kiosk.hideInactivityWarning();
      } else {
        return;
      }
    }

    if (kiosk.currentPage == KioskPage.attract ||
        kiosk.currentPage == KioskPage.confirmation ||
        kiosk.isOutOfService ||
        !kiosk.isBranchOpen ||
        kiosk.isPaymentInProgress) {
      return;
    }

    final totalTimeout =
        _settingsLoaded ? _settings.inactivityTimeoutSeconds : 60;
    final warningDuration =
        _settingsLoaded ? _settings.inactivityWarningSeconds : 15;
    final primaryWait = (totalTimeout - warningDuration).clamp(15, 300);

    _inactivityTimer =
        Timer(Duration(seconds: primaryWait), _triggerInactivityWarning);
  }

  void _triggerInactivityWarning() {
    if (!mounted) return;
    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.currentPage == KioskPage.attract ||
        kiosk.currentPage == KioskPage.confirmation ||
        kiosk.isOutOfService ||
        !kiosk.isBranchOpen ||
        kiosk.isPaymentInProgress ||
        kiosk.inactivityWarningVisible) {
      return;
    }

    final warningDuration =
        _settingsLoaded ? _settings.inactivityWarningSeconds : 15;

    setState(() {
      _warningSecondsRemaining = warningDuration;
    });
    kiosk.showInactivityWarning(warningDuration);

    _warningCountdownTimer?.cancel();
    _warningCountdownTimer =
        Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }

      final currentKiosk = context.read<CustomerKioskProvider>();
      if (currentKiosk.isPaymentInProgress ||
          currentKiosk.currentPage == KioskPage.attract ||
          currentKiosk.currentPage == KioskPage.confirmation) {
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

  void _exitKiosk() {
    if (!mounted) return;
    unawaited(exitKioskFullscreenLock());
    context.read<CustomerKioskProvider>().deactivate();
    if (widget.onExitKiosk != null) {
      widget.onExitKiosk!();
    } else {
      Navigator.of(context).pop();
    }
  }

  void _showManagerPanel() {
    KioskManagerPanelDialog.show(
      context,
      exitButtonLabel: widget.exitButtonLabel,
    ).then((confirmedExit) {
      if (!mounted) return;
      if (confirmedExit == true) {
        _exitKiosk();
      } else if (_fullscreenEscaped && isKioskFullscreenActive()) {
        setState(() => _fullscreenEscaped = false);
      }
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false, // Disallow system back gestures
      child: Scaffold(
        backgroundColor: KioskBrandTheme.creamCanvas,
        body: Listener(
          // Reset timer on taps, drags, and scrolling (throttled inside handler)
          onPointerDown: (_) => _onUserPointerActivity(),
          onPointerUp: (_) => _onUserPointerActivity(isTapUp: true),
          onPointerMove: (_) => _onUserPointerActivity(),
          onPointerSignal: (_) => _onUserPointerActivity(),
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
                      onExitConfirmed: _exitKiosk,
                    ),

                  // Inactivity Grace Countdown Overlay ("Are you still there?")
                  if (kiosk.inactivityWarningVisible && !isClosed)
                    _InactivityWarningOverlay(
                      secondsRemaining: _warningSecondsRemaining,
                      totalWarningSeconds: _settingsLoaded
                          ? _settings.inactivityWarningSeconds
                          : 15,
                      isAr: kiosk.isArabic,
                      onStillHere: _onConfirmStillHere,
                      onStartOver: _handleCompleteSessionExpiry,
                    ),

                  // Fullscreen Escape Lock Shield (cannot dismiss without resuming
                  // fullscreen or authenticating with Admin PIN/Password)
                  if (_fullscreenEscaped && kIsWeb)
                    _FullscreenLockOverlay(
                      isAr: kiosk.isArabic,
                      onResumeFullscreen: _resumeFullscreenLock,
                      onManagerExit: _showManagerPanel,
                    ),

                  // iPad / iPhone Safari regular-tab hint: iOS requires
                  // "Add to Home Screen" for true borderless fullscreen.
                  if (kIsWeb &&
                      !_iosHintDismissed &&
                      !_fullscreenEscaped &&
                      isKioskIosBrowserTab() &&
                      kiosk.currentPage == KioskPage.attract)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: SafeArea(
                        top: false,
                        child: Center(
                          child: Material(
                            color: const Color(0xE61E1E1E),
                            borderRadius: BorderRadius.circular(14),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.ios_share_rounded,
                                    color: Colors.white,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  const Flexible(
                                    child: Text(
                                      'For true fullscreen on iPad: Share → Add to Home Screen, then turn on Guided Access.',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  IconButton(
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    padding: EdgeInsets.zero,
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      color: Colors.white70,
                                      size: 18,
                                    ),
                                    onPressed: () =>
                                        setState(() => _iosHintDismissed = true),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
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
          onTap: () {
            kiosk.setOrderType(KioskOrderType.takeaway);
            kiosk.goToPage(KioskPage.menu);
          },
          onSelectOrderType: (_) {
            kiosk.setOrderType(KioskOrderType.takeaway);
            kiosk.goToPage(KioskPage.menu);
          },
          onManagerLongPress: _showManagerPanel,
        );

      case KioskPage.diningOption:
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

class _FullscreenLockOverlay extends StatelessWidget {
  final bool isAr;
  final VoidCallback onResumeFullscreen;
  final VoidCallback onManagerExit;

  const _FullscreenLockOverlay({
    required this.isAr,
    required this.onResumeFullscreen,
    required this.onManagerExit,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.86),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.fromLTRB(28, 32, 28, 28),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(28),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.4),
                    blurRadius: 32,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: KioskBrandTheme.primaryRedTint,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.fullscreen_rounded,
                      color: KioskBrandTheme.primaryRed,
                      size: 40,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    isAr ? 'وضع ملء الشاشة مقفل' : 'Kiosk Fullscreen Locked',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: KioskBrandTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isAr
                        ? 'لا يمكن الخروج من الكشك بدون كلمة مرور المدير. اضغط أدناه للمتابعة في وضع ملء الشاشة.'
                        : 'Exiting kiosk mode requires the admin PIN or password. Tap below to resume fullscreen ordering.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: KioskBrandTheme.textSecondary,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton.icon(
                      onPressed: onResumeFullscreen,
                      icon: const Icon(
                        Icons.fullscreen_rounded,
                        color: Colors.white,
                        size: 24,
                      ),
                      label: Text(
                        isAr ? 'العودة لملء الشاشة' : 'RESUME FULLSCREEN',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.7,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: KioskBrandTheme.primaryRed,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        elevation: 0,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    onPressed: onManagerExit,
                    icon: const Icon(
                      Icons.admin_panel_settings_rounded,
                      size: 18,
                      color: KioskBrandTheme.textSecondary,
                    ),
                    label: Text(
                      isAr
                          ? 'خروج المدير (رمز سري)'
                          : 'Admin Unlock / Exit',
                      style: const TextStyle(
                        color: KioskBrandTheme.textSecondary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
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

class _InactivityWarningOverlay extends StatelessWidget {
  final int secondsRemaining;
  final int totalWarningSeconds;
  final bool isAr;
  final VoidCallback onStillHere;
  final VoidCallback onStartOver;

  const _InactivityWarningOverlay({
    required this.secondsRemaining,
    required this.totalWarningSeconds,
    required this.isAr,
    required this.onStillHere,
    required this.onStartOver,
  });

  @override
  Widget build(BuildContext context) {
    final safeTotal = totalWarningSeconds > 0 ? totalWarningSeconds : 15;
    final progress = (secondsRemaining / safeTotal).clamp(0.0, 1.0);
    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        color: Colors.black.withValues(alpha: 0.72),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(28),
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
                  const ChowkingBrandLogo(height: 48),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: 88,
                    height: 88,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 7,
                          backgroundColor: KioskBrandTheme.primaryRedTint,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            KioskBrandTheme.primaryRed,
                          ),
                        ),
                        Center(
                          child: Text(
                            '$secondsRemaining',
                            style: const TextStyle(
                              fontSize: 32,
                              fontWeight: FontWeight.w900,
                              color: KioskBrandTheme.primaryRed,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    isAr ? 'هل ما زلت تطلب؟' : 'Are You Still There?',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w900,
                      color: KioskBrandTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isAr
                        ? 'ستنتهي جلستك ويتم مسح السلة خلال $secondsRemaining ثانية.'
                        : 'Your order will reset in $secondsRemaining seconds if there is no response.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14.5,
                      color: KioskBrandTheme.textSecondary,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      onPressed: onStillHere,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: KioskBrandTheme.primaryRed,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 0,
                      ),
                      child: Text(
                        isAr ? 'نعم، متابعة الطلب' : "I'M STILL HERE",
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: onStartOver,
                    style: TextButton.styleFrom(
                      foregroundColor: KioskBrandTheme.primaryRed,
                    ),
                    child: Text(
                      isAr ? 'البدء من جديد' : 'Start Over',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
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
