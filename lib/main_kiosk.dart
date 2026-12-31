// lib/main_kiosk.dart
// Standalone Customer Self-Service Kiosk Web App entrypoint.
// Build with:
//   flutter build web -t lib/main_kiosk.dart --output=build/kiosk_web --release
//
// Deployed to its own Firebase Hosting target (`hosting:kiosk`) and domain
// (https://chowking-kiosk.web.app). Loads Firebase project config dynamically
// from /__/firebase/init.json so one compiled build works safely across QA,
// staging, production, and multi-client hosting sites.

import 'dart:async';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'Screens/kiosk/customer_kiosk_screen.dart';
import 'Screens/kiosk/kiosk_brand_theme.dart';
import 'Screens/kiosk/kiosk_setup_screen.dart';
import 'Widgets/BranchFilterService.dart';
import 'firebase_options.dart';
import 'providers/customer_kiosk_provider.dart';
import 'services/core/branch_query_snapshot_helper.dart';
import 'services/core/firebase_web_config.dart';
import 'services/core/firestore_session_guard.dart' as session_guard;
import 'services/core/user_scope_service.dart';
import 'services/kiosk/customer_kiosk_service.dart';
import 'services/kiosk/kiosk_fullscreen.dart';

const String _kBoundBranchPrefKey = 'kiosk_bound_branch_id';

void _configureFirestoreForKioskWeb() {
  try {
    if (session_guard.isFirestoreAlreadyConfigured()) {
      return;
    }
    // Always disable IndexedDB persistence on web to prevent Safari / iOS /
    // iPadOS WebKit IndexedDB lock conflicts and query hangs.
    FirebaseFirestore.instance.settings = const Settings(
      persistenceEnabled: false,
      cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      ignoreUndefinedProperties: true,
    );
    session_guard.markFirestoreConfigured();
  } catch (e) {
    debugPrint('⚠️ [KioskApp] Firestore web settings skipped: $e');
  }
}

bool _isNonFatalWebError(Object error) {
  final msg = error.toString();
  return msg.contains('ResizeObserver') ||
      msg.contains('NotSupportedError') ||
      msg.contains('wakeLock') ||
      msg.contains('requestFullscreen') ||
      msg.contains('orientation') ||
      msg.contains('AbortError');
}

Future<void> main() async {
  runZonedGuarded<Future<void>>(
    () async {
      usePathUrlStrategy();
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (FlutterErrorDetails details) {
        if (_isNonFatalWebError(details.exception)) return;
        FlutterError.presentError(details);
      };

      PlatformDispatcher.instance.onError = (error, stack) {
        if (_isNonFatalWebError(error)) return true;
        debugPrint('❌ [KioskApp] PlatformDispatcher error: $error');
        return true;
      };

      ErrorWidget.builder = (FlutterErrorDetails details) {
        debugPrint(
          '❌ [KioskApp] Widget error: ${details.exceptionAsString()}',
        );
        return const Material(
          color: KioskBrandTheme.creamCanvas,
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.refresh_rounded,
                    size: 48,
                    color: KioskBrandTheme.primaryRed,
                  ),
                  SizedBox(height: 12),
                  Text(
                    'Something went wrong. Please ask staff for assistance.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
        );
      };

      Object? initError;
      bool isFirebaseMissing;
      try {
        isFirebaseMissing = Firebase.apps.isEmpty;
      } catch (_) {
        // Safari/WebKit throws before firebase-app.js is injected; safe to initialize.
        isFirebaseMissing = true;
      }
      if (isFirebaseMissing) {
        try {
          final dynamicOptions = await fetchHostingFirebaseConfig();
          await Firebase.initializeApp(
            options: dynamicOptions ?? DefaultFirebaseOptions.currentPlatform,
          );
        } catch (e) {
          initError = e;
          debugPrint('❌ [KioskApp] Firebase init failed: $e');
        }
      }

      if (initError == null) {
        _configureFirestoreForKioskWeb();
        BranchQuerySnapshotHelper.registerTypeRecipes();
      }

      String? urlBranchId;
      try {
        final raw = (Uri.base.queryParameters['branch'] ?? '').trim();
        urlBranchId = raw.isEmpty ? null : raw;
      } catch (_) {}

      runApp(
        KioskStandaloneApp(
          initError: initError?.toString(),
          urlBranchId: urlBranchId,
        ),
      );
    },
    (error, stack) {
      if (_isNonFatalWebError(error)) return;
      debugPrint('❌ [KioskApp] Uncaught zone error: $error');
    },
  );
}

class KioskStandaloneApp extends StatefulWidget {
  final String? initError;
  final String? urlBranchId;

  const KioskStandaloneApp({
    super.key,
    this.initError,
    this.urlBranchId,
  });

  @override
  State<KioskStandaloneApp> createState() => _KioskStandaloneAppState();
}

class _KioskStandaloneAppState extends State<KioskStandaloneApp> {
  final UserScopeService _userScope = UserScopeService();
  final BranchFilterService _branchFilter = BranchFilterService();
  final CustomerKioskProvider _kioskProvider = CustomerKioskProvider();

  bool _bootstrapping = true;
  bool _isKioskRunning = false;
  String? _boundBranchId;
  String? _bootError;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _kioskProvider.dispose();
    _branchFilter.dispose();
    _userScope.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (widget.initError != null) {
      setState(() {
        _bootError = 'Firebase configuration failed to load: ${widget.initError}';
        _bootstrapping = false;
      });
      return;
    }

    try {
      SharedPreferences? prefs;
      String savedBranch = '';
      try {
        prefs = await SharedPreferences.getInstance();
        savedBranch = (prefs.getString(_kBoundBranchPrefKey) ?? '').trim();
      } catch (e) {
        debugPrint('⚠️ [KioskApp] SharedPreferences unavailable: $e');
      }

      final candidateBranch = (widget.urlBranchId ?? '').isNotEmpty
          ? widget.urlBranchId!
          : savedBranch;

      _boundBranchId = candidateBranch.isEmpty ? null : candidateBranch;

      final user = FirebaseAuth.instance.currentUser;
      if (user != null) {
        final loaded = await _userScope.loadUserScope(user);
        if (loaded && candidateBranch.isNotEmpty) {
          final isAllowed = _userScope.isSuperAdmin ||
              _userScope.isDevAdmin ||
              _userScope.branchIds.contains(candidateBranch);
          if (isAllowed) {
            final branchSnap = await FirebaseFirestore.instance
                .collection('Branch')
                .doc(candidateBranch)
                .get()
                .timeout(const Duration(seconds: 6));
            if (!branchSnap.exists) {
              try {
                await prefs?.remove(_kBoundBranchPrefKey);
              } catch (_) {}
              if (mounted) {
                setState(() {
                  _boundBranchId = null;
                  _bootError =
                      'The previously paired branch was removed. Please select an active branch.';
                  _bootstrapping = false;
                });
              }
              return;
            }
            final settings = await CustomerKioskService.instance
                .getSettings(branchId: candidateBranch);
            if (settings.kioskEnabled && mounted) {
              _kioskProvider.activate(
                branchId: candidateBranch,
                orderType: KioskOrderType.takeaway,
                settings: settings,
              );
              try {
                await prefs?.setString(_kBoundBranchPrefKey, candidateBranch);
              } catch (_) {}
              setState(() {
                _boundBranchId = candidateBranch;
                _isKioskRunning = true;
                _bootstrapping = false;
              });
              return;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('⚠️ [KioskApp] Auto-resume skipped: $e');
      _bootError = null;
    }

    if (mounted) {
      setState(() => _bootstrapping = false);
    }
  }

  Future<void> _handleLaunch(String branchId, KioskSettings settings) async {
    unawaited(enterKioskFullscreenLock());
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kBoundBranchPrefKey, branchId);
    } catch (e) {
      debugPrint('⚠️ [KioskApp] Could not persist bound branch: $e');
    }
    _kioskProvider.activate(
      branchId: branchId,
      orderType: KioskOrderType.takeaway,
      settings: settings,
    );
    if (!mounted) return;
    setState(() {
      _boundBranchId = branchId;
      _isKioskRunning = true;
      _bootError = null;
    });
  }

  void _handleExitToSetup() {
    if (!mounted) return;
    setState(() {
      _isKioskRunning = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<UserScopeService>.value(value: _userScope),
        ChangeNotifierProvider<BranchFilterService>.value(value: _branchFilter),
        ChangeNotifierProvider<CustomerKioskProvider>.value(
          value: _kioskProvider,
        ),
      ],
      child: MaterialApp(
        title: 'Chowking Kiosk',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
            seedColor: KioskBrandTheme.primaryRed,
            primary: KioskBrandTheme.primaryRed,
            brightness: Brightness.light,
          ),
          scaffoldBackgroundColor: KioskBrandTheme.creamCanvas,
          fontFamily: 'Roboto',
        ),
        home: _buildHome(),
      ),
    );
  }

  Widget _buildHome() {
    if (_bootstrapping) {
      return const Scaffold(
        backgroundColor: KioskBrandTheme.creamCanvas,
        body: Center(
          child: CircularProgressIndicator(color: KioskBrandTheme.primaryRed),
        ),
      );
    }

    if (widget.initError != null) {
      return Scaffold(
        backgroundColor: KioskBrandTheme.creamCanvas,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.cloud_off_rounded,
                  size: 52,
                  color: KioskBrandTheme.primaryRed,
                ),
                const SizedBox(height: 16),
                Text(
                  _bootError ?? 'Unable to initialize Kiosk.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_isKioskRunning) {
      return CustomerKioskScreen(
        onExitKiosk: _handleExitToSetup,
        exitButtonLabel: 'EXIT TO SETUP',
      );
    }

    return KioskSetupScreen(
      initialBranchId: _boundBranchId,
      initialError: _bootError,
      onLaunchKiosk: _handleLaunch,
    );
  }
}
