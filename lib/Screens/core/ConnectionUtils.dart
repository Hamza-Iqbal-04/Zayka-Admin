import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/core/internet_probe.dart';

class OfflineOperationException implements Exception {
  final String message;
  final String? action;

  const OfflineOperationException(this.message, {this.action});

  @override
  String toString() => message;
}

/// Utility class to check for actual internet access
class ConnectionUtils {
  static final Connectivity _connectivity = Connectivity();

  @visibleForTesting
  static bool? isMockOnline;

  static DateTime? _lastProbeTime;
  static bool _lastProbeResult = true;
  static DateTime? _offlineHintUntil;

  /// Records a short-lived offline hint after an actual Firestore/network
  /// timeout so web clients (where `navigator.onLine` stays true on dead WAN
  /// or DevTools throttling) switch straight to offline queueing instead of
  /// repeating multi-second hangs on every tap.
  static void markOfflineHint({Duration duration = const Duration(seconds: 20)}) {
    _offlineHintUntil = DateTime.now().add(duration);
    _lastProbeResult = false;
    _lastProbeTime = DateTime.now();
  }

  /// Clears any active offline hint (e.g. after a confirmed online response).
  static void clearOfflineHint() {
    _offlineHintUntil = null;
  }

  /// Checks if there is actual internet access by pinging a reliable server.
  /// Results are cached for 15 seconds to keep POS/KDS operations sub-50ms.
  static Future<bool> hasInternetConnection() async {
    if (isMockOnline != null) return isMockOnline!;
    final hintUntil = _offlineHintUntil;
    if (hintUntil != null && DateTime.now().isBefore(hintUntil)) {
      return false;
    }
    try {
      final connectivity = await _connectivity
          .checkConnectivity()
          .timeout(const Duration(seconds: 2));
      if (connectivity.isEmpty ||
          connectivity.every((result) => result == ConnectivityResult.none)) {
        _lastProbeResult = false;
        return false;
      }

      final now = DateTime.now();
      if (_lastProbeTime != null &&
          now.difference(_lastProbeTime!) < const Duration(seconds: 15)) {
        return _lastProbeResult;
      }

      _lastProbeTime = now;
      _lastProbeResult = await hasInternetProbe();
      if (_lastProbeResult) _offlineHintUntil = null;
      return _lastProbeResult;
    } on TimeoutException {
      return _lastProbeResult;
    } catch (e) {
      debugPrint('Connection check error: $e');
      return false;
    }
  }

  static Future<void> requireOnline({String? action}) async {
    final online = await hasInternetConnection();
    if (!online) {
      final detail = action == null || action.trim().isEmpty
          ? 'This action needs internet.'
          : 'Cannot $action while offline.';
      throw OfflineOperationException(
        '$detail Please reconnect and try again.',
        action: action,
      );
    }
  }

  static bool isOfflineError(Object error) {
    if (error is OfflineOperationException) return true;
    final text = error.toString().toLowerCase();
    return text.contains('offline') ||
        text.contains('network') ||
        text.contains('unavailable') ||
        text.contains('deadline-exceeded') ||
        text.contains('timeout');
  }

  /// Monitors the connectivity state (Wifi/Mobile) and verifies internet access.
  static Stream<bool> get connectionStream async* {
    // Check initial state
    yield await hasInternetConnection();

    // connectivity_plus 7.x reports a List<ConnectivityResult>, but on web/hot
    // restart some browser adapters can still emit the older single-result
    // shape. The package stream casts before our listener can handle it, which
    // causes an unhandled TypeError. Web already has the periodic checkNow()
    // probe in ConnectivityService, so skip this fragile browser stream there.
    if (kIsWeb) return;

    // Listen to network interface changes
    await for (final _ in _connectivity.onConnectivityChanged) {
      // Wait a moment for the network to stabilize before pinging
      await Future.delayed(const Duration(seconds: 2));
      yield await hasInternetConnection();
    }
  }
}

class ConnectivityService extends ChangeNotifier {
  bool _isOnline = true;
  bool _isChecking = false;
  bool _started = false;
  int _offlineProbeFailures = 0;
  DateTime? _lastChangedAt;
  Timer? _timer;
  StreamSubscription<bool>? _subscription;

  bool get isOnline => _isOnline;
  bool get isOffline => !_isOnline;
  bool get isChecking => _isChecking;
  DateTime? get lastChangedAt => _lastChangedAt;

  Future<void> startMonitoring() async {
    if (_started) return;
    _started = true;
    await checkNow();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => checkNow());
    _subscription = ConnectionUtils.connectionStream.distinct().listen(
          _applyProbeResult,
          onError: (_) => _applyProbeResult(false),
        );
  }

  Future<bool> checkNow() async {
    if (_isChecking) return _isOnline;
    _isChecking = true;
    notifyListeners();
    final online = await ConnectionUtils.hasInternetConnection();
    _isChecking = false;
    _applyProbeResult(online);
    // Always notify after _isChecking resets so the RETRY button
    // re-enables in the UI even when the online state didn't change
    // (e.g. user tapped Retry but still offline). Without this call,
    // _setOnline() early-exits when value == _isOnline, leaving the
    // button stuck in the "CHECKING" label indefinitely.
    notifyListeners();
    return online;
  }

  void _applyProbeResult(bool online) {
    if (online) {
      _offlineProbeFailures = 0;
      _setOnline(true);
      return;
    }

    _offlineProbeFailures += 1;
    if (_isOnline && _offlineProbeFailures < 2) {
      notifyListeners();
      return;
    }
    _setOnline(false);
  }

  void _setOnline(bool value) {
    if (_isOnline == value && !_isChecking) return;
    _isOnline = value;
    _lastChangedAt = DateTime.now();
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _subscription?.cancel();
    super.dispose();
  }
}

/// A wrapper widget that displays a red banner when offline.
/// Wrap your MaterialApp's `builder` or `home` with this.
class OfflineBanner extends StatefulWidget {
  final Widget child;

  const OfflineBanner({super.key, required this.child});

  @override
  State<OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<OfflineBanner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<ConnectivityService>().startMonitoring();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<ConnectivityService>(
      builder: (context, connectivity, _) {
        return Column(
          children: [
            Expanded(child: widget.child),
            AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              height: connectivity.isOnline ? 0 : 44,
              width: double.infinity,
              color: Colors.red.shade700,
              child: connectivity.isOnline
                  ? null
                  : SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.wifi_off_rounded,
                                color: Colors.white, size: 17),
                            const SizedBox(width: 8),
                            Flexible(
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final isNarrow = constraints.maxWidth < 420;
                                  return Text(
                                    isNarrow
                                        ? 'Offline — changes blocked'
                                        : 'Offline mode: showing cached data. Orders, stock & payroll changes blocked.',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              height: 28,
                              child: TextButton(
                                onPressed: connectivity.isChecking
                                    ? null
                                    : connectivity.checkNow,
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10),
                                  foregroundColor: Colors.white,
                                  disabledForegroundColor:
                                      Colors.white.withValues(alpha: 0.6),
                                  side: const BorderSide(color: Colors.white),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                ),
                                child: Text(
                                  connectivity.isChecking
                                      ? 'CHECKING'
                                      : 'RETRY',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            )
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}
