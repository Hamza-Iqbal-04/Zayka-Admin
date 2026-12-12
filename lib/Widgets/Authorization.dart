import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import '../firebase_options.dart';
import 'package:flutter/foundation.dart';
import '../utils/app_logger.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../Screens/core/LoginScreen.dart';
import '../main.dart';
import '../constants.dart';
import 'AppErrorDialog.dart';
import 'BranchFilterService.dart';
import 'FCM_Service.dart'; // ✅ Import FCM Service for token cleanup
import 'QoreLoadingScreen.dart';
import 'RestaurantStatusService.dart';
import 'notification.dart';
import '../services/inventory/ck_alert_service.dart';
import '../services/pos/pos_service.dart';

// Auth Service
class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  // ✅ FIX: Use late final so the SAME stream instance is always returned.
  // Previously this was a getter (`=> _auth.authStateChanges()`) which created
  // a NEW stream object on every call. StreamBuilder would detect the new object,
  // reset to ConnectionState.waiting, briefly show the loading scaffold and
  // DESTROY HomeScreen — resetting _currentIndex to 0 on every route pop.
  late final Stream<User?> userStream = _auth.authStateChanges();
  User? get currentUser => _auth.currentUser;
  DateTime? _lastActivityWrite;
  bool _isSigningOut = false;
  static const Duration _activityWriteInterval = Duration(minutes: 1);

  /// Creates a new staff authentication account without signing out the current admin.
  /// Uses a temporary secondary Firebase app instance.
  Future<User?> createStaffAuth(String email, String password) async {
    FirebaseApp? tempApp;
    try {
      final appName = 'tempApp_${DateTime.now().millisecondsSinceEpoch}';
      final activeOptions = Firebase.apps.isNotEmpty
          ? Firebase.app().options
          : DefaultFirebaseOptions.currentPlatform;
      tempApp = await Firebase.initializeApp(
        name: appName,
        options: activeOptions,
      );
      final tempAuth = FirebaseAuth.instanceFor(app: tempApp);
      final cred = await tempAuth.createUserWithEmailAndPassword(
          email: email.trim().toLowerCase(), password: password);
      debugPrint('✅ Staff Auth account created successfully for $email');
      return cred.user;
    } catch (e, stack) {
      AppLogger.error('Error creating staff auth', error: e, stackTrace: stack, context: {'email': email});
      rethrow;
    } finally {
      if (tempApp != null) {
        // On Web, immediate app deletion destroys active auth requests in flight.
        // Delay deletion so Firebase backend finishes user registration cleanly.
        final appToDelete = tempApp;
        Future.delayed(const Duration(seconds: 3), () async {
          try {
            await appToDelete.delete();
          } catch (_) {}
        });
      }
    }
  }

  /// Deletes a staff authentication account using a temporary secondary app instance.
  /// Primarily used for rolling back an Auth creation if Firestore save fails.
  Future<void> deleteStaffAuth(String email, String password) async {
    FirebaseApp? tempApp;
    try {
      final appName = 'tempDelApp_${DateTime.now().millisecondsSinceEpoch}';
      final activeOptions = Firebase.apps.isNotEmpty
          ? Firebase.app().options
          : DefaultFirebaseOptions.currentPlatform;
      tempApp = await Firebase.initializeApp(
        name: appName,
        options: activeOptions,
      );
      final tempAuth = FirebaseAuth.instanceFor(app: tempApp);
      // Must sign in to delete current user in client-side SDK
      await tempAuth.signInWithEmailAndPassword(
          email: email.trim().toLowerCase(), password: password);
      await tempAuth.currentUser?.delete();
      debugPrint('✅ Rollback: Deleted orphan auth account for $email');
    } catch (e, stack) {
      AppLogger.error('Error during auth rollback', error: e, stackTrace: stack, context: {'email': email});
    } finally {
      if (tempApp != null) {
        final appToDelete = tempApp;
        Future.delayed(const Duration(seconds: 3), () async {
          try {
            await appToDelete.delete();
          } catch (_) {}
        });
      }
    }
  }

  // Session management keys
  static const String _lastActivityKey = 'last_activity_timestamp';

  Future<String?> signInWithEmailAndPassword(
      String email, String password) async {
    try {
      final normalizedEmail = email.trim().toLowerCase();
      if (normalizedEmail.isEmpty || password.isEmpty) {
        return 'Email and password are required.';
      }
      if (kIsWeb) {
        await _auth.setPersistence(
            Persistence.LOCAL); // ✅ Ensure persistence only on web
      }
      await _auth
          .signInWithEmailAndPassword(
              email: normalizedEmail, password: password)
          .timeout(const Duration(seconds: 20));

      // ✅ Record login activity for session timeout
      await _updateLastActivity();

      return null;
    } on FirebaseException catch (e) {
      switch (e.code) {
        case 'user-not-found':
        case 'wrong-password':
        case 'invalid-credential':
          return 'Invalid email or password.';
        case 'user-disabled':
          return 'This login has been disabled. Please contact your administrator.';
        case 'too-many-requests':
          return 'Too many attempts. Please wait a few minutes and try again.';
        case 'network-request-failed':
          return 'Network error. Please check your internet connection and try again.';
        default:
          return 'An error occurred. Please try again. (${e.code})';
      }
    } on TimeoutException {
      return 'Login timed out. Please check your internet connection and try again.';
    } catch (e, stack) {
      AppLogger.error('Unexpected error during login', error: e, stackTrace: stack, context: {'email': email});
      return 'An unexpected error occurred: $e';
    }
  }

  /// Signs in using a 4-6 digit Staff POS PIN via Cloud Function custom token,
  /// binding the session cleanly to the staff member's real email identity.
  Future<String?> signInWithPosPin(
    String pin, {
    FirebaseFunctions? functions,
  }) async {
    try {
      final cleanPin = pin.trim();
      if (!RegExp(r'^\d{4,6}$').hasMatch(cleanPin)) {
        return 'Enter a 4 to 6 digit numeric PIN.';
      }
      if (kIsWeb) {
        await _auth.setPersistence(Persistence.LOCAL);
      }

      final fn = functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');
      final callable = fn.httpsCallable(
        'loginWithPosPin',
        options: HttpsCallableOptions(timeout: const Duration(seconds: 20)),
      );
      final result = await callable.call<Map<String, dynamic>>({'pin': cleanPin});
      final token = result.data['customToken']?.toString().trim() ?? '';
      if (token.isEmpty) {
        return 'PIN login did not return a valid session token.';
      }

      await _auth
          .signInWithCustomToken(token)
          .timeout(const Duration(seconds: 20));
      await _updateLastActivity();
      return null;
    } on FirebaseFunctionsException catch (e) {
      switch (e.code) {
        case 'unauthenticated':
        case 'invalid-argument':
        case 'permission-denied':
        case 'resource-exhausted':
          return e.message ?? 'Invalid POS PIN.';
        case 'unavailable':
        case 'deadline-exceeded':
          return 'Cannot reach authentication server. Check your internet connection and retry.';
        default:
          return e.message ?? 'PIN sign-in failed (${e.code}).';
      }
    } on TimeoutException {
      return 'PIN login timed out. Please check your internet connection and try again.';
    } catch (e, stack) {
      AppLogger.error(
        'Unexpected error during POS PIN login',
        error: e,
        stackTrace: stack,
      );
      return 'Unable to sign in with PIN. Please try again.';
    }
  }

  /// Sets or clears a staff member's 4-6 digit POS login PIN server-side.
  Future<void> setStaffPosPin({
    required String staffId,
    String? pin,
    bool clear = false,
    FirebaseFunctions? functions,
  }) async {
    final fn = functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');
    final callable = fn.httpsCallable(
      'setStaffPosPin',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 20)),
    );
    final trimmedId = staffId.trim();
    final normalizedId =
        trimmedId.contains('@') ? trimmedId.toLowerCase() : trimmedId;
    try {
      await callable.call<Map<String, dynamic>>({
        'staffId': normalizedId,
        'pin': pin?.trim() ?? '',
        'clear': clear,
      });
    } on FirebaseFunctionsException catch (e) {
      final msg = e.message?.trim() ?? '';
      if (msg.isEmpty || msg.toLowerCase() == 'internal') {
        throw Exception(
          'Unable to save POS PIN right now (${e.code}). Please refresh the page and try again.',
        );
      }
      throw Exception(msg);
    }
  }

  // ✅ Session Timeout: Update last activity timestamp
  Future<void> _updateLastActivity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastActivityWrite = DateTime.now();
      await prefs.setInt(
          _lastActivityKey, _lastActivityWrite!.millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('⚠️ Error updating last activity: $e');
    }
  }

  // ✅ Session Timeout: Check if session is still valid
  Future<bool> isSessionValid() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastActivityMs = prefs.getInt(_lastActivityKey);

      if (lastActivityMs == null) {
        // No recorded activity - consider session valid (first login)
        await _updateLastActivity();
        return true;
      }

      final lastActivity = DateTime.fromMillisecondsSinceEpoch(lastActivityMs);
      final now = DateTime.now();
      final sessionAge = now.difference(lastActivity);

      // Check against session timeout from constants (default 24 hours)
      if (sessionAge > AppConstants.sessionTimeout) {
        debugPrint('🔒 Session expired: ${sessionAge.inHours} hours old');
        return false;
      }

      return true;
    } catch (e) {
      debugPrint('⚠️ Error checking session validity: $e');
      return true; // On error, allow session to prevent lockout
    }
  }

  // ✅ Session Timeout: Update activity on user interaction
  Future<void> recordActivity() async {
    final now = DateTime.now();
    if (_lastActivityWrite != null &&
        now.difference(_lastActivityWrite!) < _activityWriteInterval) {
      return;
    }
    await _updateLastActivity();
  }

  // ✅ Session Timeout: Clear session on logout
  Future<void> _clearSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_lastActivityKey);
      _lastActivityWrite = null;
    } catch (e) {
      debugPrint('⚠️ Error clearing session: $e');
    }
  }

  Future<void> _resetLiveAppServicesBeforeLogout() async {
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;

    try {
      context.read<OrderNotificationService>().reset();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped order notifications: $e');
    }

    try {
      context.read<RestaurantStatusService>().resetForLogout();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped restaurant status: $e');
    }

    try {
      context.read<CKAlertService>().stopListening();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped CK alerts: $e');
    }

    try {
      context.read<PosService>().reset();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped POS: $e');
    }

    try {
      context.read<BranchFilterService>().reset();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped branch filter: $e');
    }

    try {
      await context.read<UserScopeService>().clearScope();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped user scope: $e');
    }
  }

  // ✅ UPDATED: Sign Out with Token Cleanup & Safety
  Future<void> signOut() async {
    if (_isSigningOut) {
      AppErrorDialog.suppressTransientErrors(reason: 'logout already running');
      return;
    }
    _isSigningOut = true;
    AppErrorDialog.suppressTransientErrors(reason: 'logout');

    // Capture user context BEFORE sign-out for safe async cleanup
    final user = _auth.currentUser;

    try {
      // 1. Stop screen/listener state while the user is still authenticated.
      // This prevents stale Firestore streams from throwing permission-denied
      // after FirebaseAuth has already removed the session.
      await _resetLiveAppServicesBeforeLogout();

      if (user != null) {
        try {
          debugPrint("🚪 Attempting to delete FCM token for ${user.uid}...");
          await FcmService().deleteToken();
        } catch (e, stack) {
          AppLogger.error('Error deleting token during logout', error: e, stackTrace: stack, context: {'uid': user.uid});
        }
      } else {
        await FcmService().deleteToken();
      }

      // 2. Clear session data
      await _clearSession();

      // 3. Perform Firebase Sign Out
      // This triggers the userStream, which AuthWrapper listens to.
      await _auth.signOut();

      // ✅ Ensure navigation stack is cleared so user returns to LoginScreen
      // from any pushed sub-screens (like Settings or Staff Management).
      navigatorKey.currentState?.popUntil((route) => route.isFirst);
    } catch (e) {
      debugPrint("⚠️ Logout completed with cleanup warning: $e");
      try {
        await _auth.signOut();
      } catch (signOutError, stack) {
        AppLogger.error('Firebase sign-out failed', error: signOutError, stackTrace: stack);
      }
    } finally {
      Future.delayed(const Duration(seconds: 2), () {
        _isSigningOut = false;
      });
    }
  }
}

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> with WidgetsBindingObserver {
  bool _isCheckingSession = true;
  bool _sessionCheckInFlight = false;
  bool _didResetSignedOutState = false;
  String? _sessionError;
  // Safari fix: auth stream timeout — if Firebase Auth IndexedDB is throttled
  // on Safari and authStateChanges() never emits, show login after 10 seconds
  // instead of staying on an infinite grey loading screen.
  bool _authStreamTimedOut = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Safari/iOS fix: if Firebase Auth stream stays in ConnectionState.waiting
    // for more than 10 seconds (IndexedDB throttled), treat it as signed-out
    // so the user sees the login screen instead of a blank grey screen.
    Future.delayed(const Duration(seconds: 10), () {
      if (mounted && _isCheckingSession && !_authStreamTimedOut) {
        setState(() => _authStreamTimedOut = true);
        debugPrint('⚠️ [AuthWrapper] Auth stream timed out on Safari — showing login.');
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Check session validity when app resumes from background
      _checkSession();
    }
  }

  Future<void> _checkSession() async {
    if (_sessionCheckInFlight) return;
    _sessionCheckInFlight = true;
    final authService = context.read<AuthService>();
    try {
      if (authService.currentUser != null) {
        final isValid = await authService.isSessionValid();
        if (!isValid && mounted) {
          await authService.signOut();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Session expired. Please log in again.'),
                backgroundColor: Colors.orange,
              ),
            );
          }
        } else if (isValid) {
          await authService.recordActivity();
        }
      }
      if (mounted) {
        setState(() {
          _isCheckingSession = false;
          _sessionError = null;
        });
      }
    } catch (e) {
      debugPrint('⚠️ Session check failed: $e');
      if (mounted) {
        setState(() {
          _isCheckingSession = false;
          _sessionError =
              'Could not verify the saved session. Please try again.';
        });
      }
    } finally {
      _sessionCheckInFlight = false;
    }
  }

  // ─── helpers ────────────────────────────────────────────────────────────────

  static const Duration _fadeDuration = Duration(milliseconds: 240);

  /// Wraps [child] in an [AnimatedSwitcher] so every state transition fades
  /// in smoothly instead of producing a blank white frame.
  Widget _faded({required String key, required Widget child}) {
    return AnimatedSwitcher(
      duration: _fadeDuration,
      switchInCurve: Curves.easeIn,
      switchOutCurve: Curves.easeOut,
      child: KeyedSubtree(key: ValueKey(key), child: child),
    );
  }

  Widget _buildLoading(String status) => _faded(
        key: 'loading-$status',
        child: QoreLoadingScreen(
          title: 'Qore Admin',
          message: 'Preparing your workspace',
          status: status,
        ),
      );

  Widget _buildSessionError() => _faded(
        key: 'session-error',
        child: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, color: Colors.red, size: 56),
                  const SizedBox(height: 16),
                  Text(
                    _sessionError!,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: () {
                      setState(() {
                        _isCheckingSession = true;
                        _sessionError = null;
                      });
                    },
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final authService = Provider.of<AuthService>(context, listen: false);

    return StreamBuilder<User?>(
      stream: authService.userStream,
      builder: (context, snapshot) {
        // ── Stream still connecting ─────────────────────────────────────────
        // On Safari, Firebase Auth reads from IndexedDB which can be throttled,
        // causing the stream to stay in ConnectionState.waiting for a long time.
        // If the timeout fires first, we fall through to the signed-out path.
        if (snapshot.connectionState != ConnectionState.active &&
            !_authStreamTimedOut) {
          return _buildLoading('Connecting securely');
        }

        final User? user = snapshot.data;

        // ── Signed out ──────────────────────────────────────────────────────
        if (user == null) {
          _isCheckingSession = true;
          _sessionError = null;
          // We use addPostFrameCallback to ensure we don't modify the
          // provider state (notifyListeners) while the widget tree is still building.
          // This prevents the "Access Denied" glitch and "setState during build" errors.
          if (!_didResetSignedOutState) {
            _didResetSignedOutState = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted) return;
              // ✅ CRITICAL FIX: Reset all services to stop background listeners
              // BEFORE the user is nulled out in the UI tree.
              context.read<UserScopeService>().clearScope();
              context.read<OrderNotificationService>().reset();
              context.read<PosService>().reset();
            });
          }
          return _faded(key: 'login', child: const LoginScreen());
        }

        // ── Signed in ───────────────────────────────────────────────────────
        _didResetSignedOutState = false;

        // First-load session check
        if (_isCheckingSession) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _checkSession();
          });
          return _buildLoading('Restoring session');
        }

        if (_sessionError != null) {
          return _buildSessionError();
        }

        // All good — hand off to workspace loader
        return _faded(
          key: 'scope-loader',
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => authService.recordActivity(),
            onPointerSignal: (_) => authService.recordActivity(),
            child: ScopeLoader(user: user),
          ),
        );
      },
    );
  }
}
