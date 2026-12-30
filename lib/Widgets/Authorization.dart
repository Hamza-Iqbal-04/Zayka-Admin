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
import 'AppErrorDialog.dart';
import 'BranchFilterService.dart';
import 'FCM_Service.dart'; // ✅ Import FCM Service for token cleanup
import 'QoreLoadingScreen.dart';
import 'RestaurantStatusService.dart';
import 'notification.dart';
import '../services/core/critical_modal_service.dart';
import '../services/core/session_expiry_service.dart';
import '../services/inventory/ck_alert_service.dart';
import '../services/pos/pos_order_settings_service.dart';
import '../services/pos/pos_service.dart';
import '../services/print/printer_config_service.dart';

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
  DateTime? _sessionExpiresAt;
  String? _sessionUid;
  bool _sessionScheduleBound = false;
  bool _isSigningOut = false;
  String? _lastLogoutNotice;
  static const Duration _activityWriteInterval = Duration(minutes: 1);

  String? get lastLogoutNotice => _lastLogoutNotice;
  DateTime? get currentSessionExpiresAt => _sessionExpiresAt;
  bool get isSessionScheduleBound => _sessionScheduleBound;

  void clearLogoutNotice() {
    _lastLogoutNotice = null;
  }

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
  static const String _sessionUidKey = 'session_uid';
  static const String _sessionStartedAtKey = 'session_started_at_ms';
  static const String _sessionExpiresAtKey = 'session_expires_at_ms';
  static const String _sessionTimezoneKey = 'session_timezone';
  static const String _sessionScheduleBoundKey = 'session_schedule_bound';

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
      final cred = await _auth
          .signInWithEmailAndPassword(
              email: normalizedEmail, password: password)
          .timeout(const Duration(seconds: 20));

      // ✅ Anchor a fresh operating-day session (not a rolling idle timer).
      final uid = cred.user?.uid ?? _auth.currentUser?.uid ?? '';
      if (uid.isNotEmpty) {
        await startNewSession(uid);
      } else {
        await _updateLastActivity();
      }
      _lastLogoutNotice = null;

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

  bool _lastPinErrorIsCredentialFailure = false;

  /// True only when the last [signInWithPosPin] failure was caused by wrong or
  /// malformed credentials (not a server, IAM, or network error), so the UI
  /// does not lock cashiers out for backend hiccups.
  bool get lastPinErrorIsCredentialFailure => _lastPinErrorIsCredentialFailure;

  /// Signs in using a 4-6 digit Staff POS PIN via Cloud Function custom token,
  /// binding the session cleanly to the staff member's real email identity.
  Future<String?> signInWithPosPin(
    String pin, {
    FirebaseFunctions? functions,
  }) async {
    _lastPinErrorIsCredentialFailure = false;
    try {
      final cleanPin = pin.trim();
      if (!RegExp(r'^\d{4,6}$').hasMatch(cleanPin)) {
        _lastPinErrorIsCredentialFailure = true;
        return 'Enter a 4 to 6 digit numeric PIN.';
      }
      if (kIsWeb) {
        await _auth.setPersistence(Persistence.LOCAL);
      }

      final fn = functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');
      final callable = fn.httpsCallable(
        'loginWithPosPin',
        options: HttpsCallableOptions(timeout: const Duration(seconds: 25)),
      );

      // Retry once automatically on transient network/cold-start errors.
      HttpsCallableResult<Map<String, dynamic>>? result;
      FirebaseFunctionsException? lastFnError;
      for (var attempt = 1; attempt <= 2; attempt++) {
        try {
          result = await callable.call<Map<String, dynamic>>({'pin': cleanPin});
          lastFnError = null;
          break;
        } on FirebaseFunctionsException catch (e) {
          lastFnError = e;
          final transient = e.code == 'unavailable' ||
              e.code == 'deadline-exceeded' ||
              e.code == 'aborted';
          if (attempt < 2 && transient) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
            continue;
          }
          rethrow;
        }
      }
      if (result == null && lastFnError != null) {
        throw lastFnError;
      }

      final token = result?.data['customToken']?.toString().trim() ?? '';
      if (token.isEmpty) {
        return 'PIN login did not return a valid session token. Please sign in with email and password.';
      }

      final cred = await _auth
          .signInWithCustomToken(token)
          .timeout(const Duration(seconds: 20));
      final uid = cred.user?.uid ?? _auth.currentUser?.uid ?? '';
      try {
        if (uid.isNotEmpty) {
          await startNewSession(uid);
        } else {
          await _updateLastActivity();
        }
      } catch (sessionErr) {
        // Non-fatal: auth session succeeded; don't block login over metadata write.
        AppLogger.warning(
          'Non-fatal session metadata update failed after PIN login: $sessionErr',
        );
      }
      _lastLogoutNotice = null;
      return null;
    } on FirebaseFunctionsException catch (e) {
      final rawMsg = (e.message ?? '').trim();
      final isBareCode = rawMsg.isEmpty ||
          rawMsg.toLowerCase() == e.code.toLowerCase() ||
          rawMsg.toLowerCase() == 'internal';
      final details = e.details is Map ? Map<String, dynamic>.from(e.details as Map) : const <String, dynamic>{};
      final reason = details['reason']?.toString() ?? '';
      final traceId = details['traceId']?.toString() ?? '';

      switch (e.code) {
        case 'unauthenticated':
        case 'invalid-argument':
          _lastPinErrorIsCredentialFailure = true;
          return isBareCode ? 'Invalid POS PIN.' : rawMsg;
        case 'permission-denied':
        case 'resource-exhausted':
          return isBareCode
              ? 'PIN sign-in is temporarily unavailable for this account.'
              : rawMsg;
        case 'failed-precondition':
          if (reason == 'custom_token_signing_failed') {
            return isBareCode
                ? 'POS PIN sign-in requires server token signing permission. Please sign in with email and password or contact an administrator.'
                : rawMsg;
          }
          return isBareCode
              ? 'PIN login is not ready on this server yet. Please sign in with email and password.'
              : rawMsg;
        case 'unavailable':
        case 'deadline-exceeded':
        case 'aborted':
          return 'Cannot reach authentication server. Check your internet connection and retry.';
        case 'internal':
        case 'unknown':
        default:
          AppLogger.error(
            'POS PIN login backend error code=${e.code} reason=$reason trace=$traceId msg=$rawMsg',
          );
          if (!isBareCode) return rawMsg;
          return traceId.isNotEmpty
              ? 'PIN sign-in hit a server error ($traceId). Please sign in with email and password or try again.'
              : 'PIN sign-in hit a server error. Please sign in with email and password or try again.';
      }
    } on FirebaseAuthException catch (e) {
      AppLogger.error('POS PIN custom token sign-in failed: ${e.code} ${e.message}');
      switch (e.code) {
        case 'user-disabled':
          return 'This login has been disabled. Contact an administrator.';
        case 'network-request-failed':
          return 'Network error during PIN sign-in. Check your connection and retry.';
        case 'invalid-custom-token':
        case 'custom-token-mismatch':
          return 'PIN session token was rejected by the server. Please sign in with email and password or contact an administrator.';
        default:
          return 'Unable to complete PIN sign-in. Please sign in with email and password.';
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

  /// Initializes a fresh operating-day session anchored to [now] (or current UTC time).
  /// Never kicks staff out at restaurant closing time; uses post-close grace / 04:00 AM fallback.
  Future<void> startNewSession(
    String uid, {
    DateTime? now,
    Map<String, dynamic>? workingHours,
    List<dynamic>? holidayClosures,
    String timeZoneName = 'Asia/Qatar',
  }) async {
    try {
      final loginTime = (now ?? DateTime.now()).toUtc();
      final hasSchedule = workingHours != null && workingHours.isNotEmpty;
      final expiresAt = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginTime,
        workingHours: workingHours,
        holidayClosures: holidayClosures,
        timeZoneName: timeZoneName,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sessionUidKey, uid);
      await prefs.setInt(_sessionStartedAtKey, loginTime.millisecondsSinceEpoch);
      await prefs.setInt(_sessionExpiresAtKey, expiresAt.millisecondsSinceEpoch);
      await prefs.setString(_sessionTimezoneKey, timeZoneName);
      await prefs.setBool(_sessionScheduleBoundKey, hasSchedule);
      await prefs.setInt(_lastActivityKey, loginTime.millisecondsSinceEpoch);

      _sessionUid = uid;
      _sessionExpiresAt = expiresAt;
      _sessionScheduleBound = hasSchedule;
      _lastActivityWrite = loginTime;
      debugPrint(
        '🔐 Session started for $uid — expires at ${expiresAt.toIso8601String()} (tz: $timeZoneName, scheduleBound: $hasSchedule)',
      );
    } catch (e) {
      debugPrint('⚠️ Error starting operating-day session: $e');
    }
  }

  /// Refines the active session's expiry once the branch's real workingHours/holidayClosures
  /// load after login. Never shrinks a fresh login below SessionExpiryPolicy.minSessionAfterLogin.
  Future<void> bindBranchScheduleToSession({
    required String uid,
    required Map<String, dynamic> workingHours,
    required List<dynamic> holidayClosures,
    required String timeZoneName,
  }) async {
    if (uid.trim().isEmpty) return;
    if (workingHours.isEmpty && holidayClosures.isEmpty) return;
    if (_sessionScheduleBound && _sessionUid == uid) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final storedUid = prefs.getString(_sessionUidKey);
      if (storedUid != null && storedUid != uid) return;

      final startedMs = prefs.getInt(_sessionStartedAtKey);
      final startedAt = startedMs != null
          ? DateTime.fromMillisecondsSinceEpoch(startedMs, isUtc: true)
          : DateTime.now().toUtc();

      final expiresAt = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: startedAt,
        workingHours: workingHours,
        holidayClosures: holidayClosures,
        timeZoneName: timeZoneName,
      );

      await prefs.setString(_sessionUidKey, uid);
      await prefs.setInt(_sessionStartedAtKey, startedAt.millisecondsSinceEpoch);
      await prefs.setInt(_sessionExpiresAtKey, expiresAt.millisecondsSinceEpoch);
      await prefs.setString(_sessionTimezoneKey, timeZoneName);
      await prefs.setBool(_sessionScheduleBoundKey, true);

      _sessionUid = uid;
      _sessionExpiresAt = expiresAt;
      _sessionScheduleBound = true;
      debugPrint(
        '🔐 Session bound to branch schedule ($timeZoneName) — expires at ${expiresAt.toIso8601String()}',
      );
    } catch (e) {
      debugPrint('⚠️ Error binding branch schedule to session: $e');
    }
  }

  // ✅ Session Timeout: Update last activity timestamp (diagnostics only — NEVER extends expiry)
  Future<void> _updateLastActivity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastActivityWrite = DateTime.now().toUtc();
      await prefs.setInt(
          _lastActivityKey, _lastActivityWrite!.millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('⚠️ Error updating last activity: $e');
    }
  }

  /// Detailed operating-day session validation.
  Future<SessionValidationResult> checkSessionDetailed() async {
    try {
      final user = _auth.currentUser;
      if (user == null) {
        return const SessionValidationResult(
          isValid: false,
          reason: SessionExpiryReason.manualLogout,
        );
      }

      final prefs = await SharedPreferences.getInstance();
      final storedUid = prefs.getString(_sessionUidKey);
      final startedMs = prefs.getInt(_sessionStartedAtKey);
      final expiresMs = prefs.getInt(_sessionExpiresAtKey);
      final lastActivityMs = prefs.getInt(_lastActivityKey);
      final now = DateTime.now().toUtc();

      final result = SessionExpiryPolicy.evaluateSession(
        currentUid: user.uid,
        storedUid: storedUid,
        startedAt: startedMs != null
            ? DateTime.fromMillisecondsSinceEpoch(startedMs, isUtc: true)
            : null,
        expiresAt: expiresMs != null
            ? DateTime.fromMillisecondsSinceEpoch(expiresMs, isUtc: true)
            : null,
        lastActivityAt: lastActivityMs != null
            ? DateTime.fromMillisecondsSinceEpoch(lastActivityMs, isUtc: true)
            : null,
        now: now,
      );

      if (result.isValid && result.needsLegacyMigration) {
        // One-time migration for accounts that were previously logged in indefinitely.
        await startNewSession(user.uid, now: now);
      } else if (result.isValid && expiresMs != null) {
        _sessionUid = user.uid;
        _sessionExpiresAt =
            DateTime.fromMillisecondsSinceEpoch(expiresMs, isUtc: true);
        _sessionScheduleBound = prefs.getBool(_sessionScheduleBoundKey) ?? false;
      }

      if (!result.isValid) {
        debugPrint('🔒 Session expired: ${result.reason.name}');
      }
      return result;
    } catch (e) {
      debugPrint('⚠️ Error checking session validity: $e');
      return SessionValidationResult.valid; // Avoid spurious lockout on storage error
    }
  }

  // ✅ Session Timeout: Backwards-compatible boolean wrapper
  Future<bool> isSessionValid() async {
    final res = await checkSessionDetailed();
    return res.isValid;
  }

  // ✅ Session Timeout: Record activity for diagnostics (does NOT extend operating-day expiry)
  Future<void> recordActivity() async {
    final now = DateTime.now().toUtc();
    if (_lastActivityWrite != null &&
        now.difference(_lastActivityWrite!) < _activityWriteInterval) {
      return;
    }
    await _updateLastActivity();
  }

  // ✅ Session Timeout: Clear all session metadata on logout
  Future<void> _clearSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_lastActivityKey);
      await prefs.remove(_sessionUidKey);
      await prefs.remove(_sessionStartedAtKey);
      await prefs.remove(_sessionExpiresAtKey);
      await prefs.remove(_sessionTimezoneKey);
      await prefs.remove(_sessionScheduleBoundKey);
      _lastActivityWrite = null;
      _sessionExpiresAt = null;
      _sessionUid = null;
      _sessionScheduleBound = false;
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
      PosOrderSettingsService.instance.resetForLogout();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped POS order settings: $e');
    }

    try {
      PrinterConfigService.instance.resetWorkflowSyncForLogout();
    } catch (e) {
      debugPrint('⚠️ Logout cleanup skipped printer workflow sync: $e');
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

  // ✅ UPDATED: Sign Out with Token Cleanup, Reason Tracking & Safety
  Future<void> signOut({
    SessionExpiryReason reason = SessionExpiryReason.manualLogout,
  }) async {
    if (_isSigningOut) {
      AppErrorDialog.suppressTransientErrors(reason: 'logout already running');
      return;
    }
    _isSigningOut = true;
    _lastLogoutNotice = reason.userNotice;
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
  bool _isDeferringExpiry = false;
  String? _sessionError;
  Timer? _sessionWatchTimer;
  VoidCallback? _cancelDeferredLogout;
  RestaurantStatusService? _statusService;
  // Safari fix: auth stream timeout — if Firebase Auth IndexedDB is throttled
  // on Safari and authStateChanges() never emits, show login after 10 seconds
  // instead of staying on an infinite grey loading screen.
  bool _authStreamTimedOut = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Periodic check so desktop web / POS terminals kept open overnight
    // prompt for fresh login on the new operating day even without app resume.
    _sessionWatchTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (mounted && !_isCheckingSession) {
        _checkSession(allowDeferral: true);
      }
    });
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
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      final service = context.read<RestaurantStatusService>();
      if (_statusService != service) {
        _statusService?.removeListener(_onBranchStatusUpdated);
        _statusService = service;
        _statusService?.addListener(_onBranchStatusUpdated);
      }
    } catch (_) {}
  }

  void _onBranchStatusUpdated() {
    if (!mounted) return;
    final status = _statusService;
    if (status == null || status.isLoading || status.restaurantId == null) {
      return;
    }
    if (status.workingHours.isEmpty && status.holidayClosures.isEmpty) {
      return;
    }
    final authService = context.read<AuthService>();
    final user = authService.currentUser;
    if (user == null) return;
    if (authService.isSessionScheduleBound) return;
    unawaited(
      authService.bindBranchScheduleToSession(
        uid: user.uid,
        workingHours: status.workingHours,
        holidayClosures: status.holidayClosures,
        timeZoneName: status.timezone,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionWatchTimer?.cancel();
    _cancelDeferredLogout?.call();
    _statusService?.removeListener(_onBranchStatusUpdated);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Check operating-day session validity when app resumes from background
      _checkSession(allowDeferral: true);
    }
  }

  Future<void> _executeExpiredSignOut(SessionExpiryReason reason) async {
    if (!mounted) return;
    final authService = context.read<AuthService>();
    await authService.signOut(reason: reason);
  }

  Future<void> _checkSession({bool allowDeferral = false}) async {
    if (_sessionCheckInFlight) return;
    _sessionCheckInFlight = true;
    final authService = context.read<AuthService>();
    try {
      if (authService.currentUser != null) {
        final result = await authService.checkSessionDetailed();
        if (!result.isValid && mounted) {
          if (allowDeferral) {
            CriticalModalService? critical;
            try {
              critical = context.read<CriticalModalService>();
            } catch (_) {}
            if (critical != null && critical.blocksOperationalPopups) {
              // Do not interrupt an active checkout, payment, or register close modal.
              if (!_isDeferringExpiry) {
                _isDeferringExpiry = true;
                _cancelDeferredLogout?.call();
                _cancelDeferredLogout = critical.runAfterUnblocked(() {
                  _isDeferringExpiry = false;
                  _cancelDeferredLogout = null;
                  if (!mounted) return;
                  unawaited(_executeExpiredSignOut(result.reason));
                });
              }
              return;
            }
          }
          await _executeExpiredSignOut(result.reason);
        } else if (result.isValid) {
          await authService.recordActivity();
          _onBranchStatusUpdated();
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
            _isDeferringExpiry = false;
            _cancelDeferredLogout?.call();
            _cancelDeferredLogout = null;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted) return;
              // ✅ CRITICAL FIX: Reset all services to stop background listeners
              // BEFORE the user is nulled out in the UI tree.
              context.read<UserScopeService>().clearScope();
              context.read<OrderNotificationService>().reset();
              context.read<RestaurantStatusService>().resetForLogout();
              context.read<CKAlertService>().stopListening();
              context.read<BranchFilterService>().reset();
              context.read<PosService>().reset();
              PosOrderSettingsService.instance.resetForLogout();
              PrinterConfigService.instance.resetWorkflowSyncForLogout();
            });
          }
          return _faded(
            key: 'login',
            child: LoginScreen(sessionNotice: authService.lastLogoutNotice),
          );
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
