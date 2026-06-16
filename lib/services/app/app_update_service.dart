import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../core/critical_modal_service.dart';

// Conditional imports for web-only APIs
import 'app_update_web_stub.dart'
    if (dart.library.js_interop) 'app_update_web_impl.dart' as web_update;

/// Service that listens for remote "force update" signals from Firestore
/// and clears the browser cache + hard-reloads for all active web clients.
///
/// **How it works:**
/// 1. Admin triggers [triggerForceUpdate] → writes a new `buildVersion` to
///    `app_config/force_update` in Firestore.
/// 2. Every active client listens to that document in real-time.
/// 3. When the `buildVersion` changes, the client:
///    - Clears all browser `Cache Storage` entries
///    - Unregisters service workers
///    - Hard-reloads the page
class AppUpdateService {
  static const String _configDoc = 'app_config';
  static const String _forceUpdateField = 'force_update';
  static const String _localVersionKey = 'last_known_build_version';
  static const Duration _shutdownSuppressionWindow = Duration(seconds: 45);

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  StreamSubscription<DocumentSnapshot>? _subscription;
  CriticalModalService? _criticalModalService;
  VoidCallback? _cancelDeferredReload;
  int? _pendingReloadVersion;
  String? _pendingReloadReason;
  int _lastKnownVersion = 0;
  bool _isInitialized = false;
  bool _baselineInitialized = false;
  bool _isReloading = false;
  DateTime? _sessionStartedAt;

  // ── Singleton ──
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;
  AppUpdateService._internal();

  void attachCriticalModalService(CriticalModalService service) {
    _criticalModalService = service;
    _flushDeferredReloadIfSafe();
  }

  /// Starts listening for force-update signals.
  /// Call once during app initialization, AFTER Firebase is ready.
  Future<void> startListening() async {
    if (!kIsWeb) return; // Only relevant for web deployments
    if (_isInitialized) return;
    _isInitialized = true;
    _sessionStartedAt = DateTime.now();

    // Load the last-known version from local storage
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastKnownVersion = prefs.getInt(_localVersionKey) ?? 0;
    } catch (e) {
      debugPrint('⚠️ [AppUpdateService] Error loading local version: $e');
    }

    debugPrint(
        '🔄 [AppUpdateService] Listening for force-update signals (current: $_lastKnownVersion)');

    // Delay listener attachment to prevent JS SDK assertion errors during hot restarts
    await Future.delayed(const Duration(seconds: 3));
    if (!_isInitialized || _isReloading) return;

    try {
      final docRef = _db.collection(_configDoc).doc(_forceUpdateField);
      final currentSnapshot = await docRef.get();
      if (currentSnapshot.exists) {
        final currentData = currentSnapshot.data();
        final remoteBuildVersion =
            _parseBuildVersion(currentData?['buildVersion']);
        final reason = currentData?['reason'] as String?;
        final triggeredThisSession =
            _wasTriggeredAfterSessionStart(currentData, remoteBuildVersion);

        if (_lastKnownVersion > 0 && remoteBuildVersion > _lastKnownVersion) {
          _baselineInitialized = true;
          await _reloadForVersion(remoteBuildVersion, reason);
          return;
        }

        if (_lastKnownVersion == 0 &&
            remoteBuildVersion > 0 &&
            triggeredThisSession) {
          _baselineInitialized = true;
          await _reloadForVersion(remoteBuildVersion, reason);
          return;
        }

        if (remoteBuildVersion > _lastKnownVersion) {
          await _saveLocalVersion(remoteBuildVersion);
        }
      }
      _baselineInitialized = true;

      await _cancelListener();
      _subscription = docRef.snapshots().listen((snapshot) {
        unawaited(_onSnapshot(snapshot));
      }, onError: (e) {
        if (AppErrorDialog.shouldSuppress(e)) return;
        debugPrint('⚠️ [AppUpdateService] Listener error: $e');
      });
    } catch (e) {
      if (AppErrorDialog.shouldSuppress(e)) return;
      debugPrint('⚠️ [AppUpdateService] Exception attaching listener: $e');
    }
  }

  Future<void> _onSnapshot(DocumentSnapshot snapshot) async {
    try {
      if (!snapshot.exists) return;

      final data = snapshot.data() as Map<String, dynamic>?;
      if (data == null) return;

      final int remoteBuildVersion = _parseBuildVersion(data['buildVersion']);
      final String? reason = data['reason'] as String?;
      if (remoteBuildVersion <= 0 || _isReloading) return;

      debugPrint(
          '🔄 [AppUpdateService] Remote buildVersion: $remoteBuildVersion, local: $_lastKnownVersion');

      // If the listener starts without a readable baseline (network race,
      // first install, or cleared local state), record the first snapshot only.
      if (!_baselineInitialized && _lastKnownVersion == 0) {
        _baselineInitialized = true;
        _lastKnownVersion = remoteBuildVersion;
        await _saveLocalVersion(remoteBuildVersion);
        return;
      }

      // If remote is newer, trigger cache clear + reload
      if (remoteBuildVersion > _lastKnownVersion) {
        _scheduleReloadForVersion(remoteBuildVersion, reason);
      }
    } catch (e) {
      if (AppErrorDialog.shouldSuppress(e)) return;
      debugPrint('⚠️ [AppUpdateService] Snapshot handling error: $e');
    }
  }

  Future<void> _reloadForVersion(int remoteBuildVersion, String? reason) async {
    if (_isReloading || remoteBuildVersion <= 0) return;
    _cancelDeferredReload?.call();
    _cancelDeferredReload = null;
    _pendingReloadVersion = null;
    _pendingReloadReason = null;
    _isReloading = true;
    AppErrorDialog.suppressTransientErrors(
      duration: _shutdownSuppressionWindow,
      reason: 'force update reload',
    );
    debugPrint(
        '🚀 [AppUpdateService] New version detected! Clearing cache and reloading...');
    debugPrint('📝 Reason: ${reason ?? "No reason provided"}');

    await _cancelListener();

    // Save the new version BEFORE reloading to prevent reload loops if the
    // browser refuses one of the cache-clear operations.
    await _saveLocalVersion(remoteBuildVersion);

    try {
      await web_update.clearCacheAndReload();
    } catch (e) {
      if (AppErrorDialog.isFirebaseShutdownNoise(e)) return;
      AppErrorDialog.clearTransientSuppression();
      _isReloading = false;
      debugPrint('⚠️ [AppUpdateService] Reload failed: $e');
      rethrow;
    }
  }

  void _scheduleReloadForVersion(int remoteBuildVersion, String? reason) {
    if (_isReloading || remoteBuildVersion <= 0) return;

    final critical = _criticalModalService;
    if (critical == null || !critical.blocksOperationalPopups) {
      unawaited(_reloadForVersion(remoteBuildVersion, reason));
      return;
    }

    if ((_pendingReloadVersion ?? 0) >= remoteBuildVersion) {
      return;
    }

    _cancelDeferredReload?.call();
    _pendingReloadVersion = remoteBuildVersion;
    _pendingReloadReason = reason;
    debugPrint(
      '⏳ [AppUpdateService] Update ready, waiting for critical flow to finish before reload.',
    );
    _cancelDeferredReload = critical.runAfterUnblocked(() {
      _cancelDeferredReload = null;
      _flushDeferredReloadIfSafe();
    });
  }

  void _flushDeferredReloadIfSafe() {
    if (_isReloading) return;
    final version = _pendingReloadVersion;
    if (version == null || version <= 0) return;
    final critical = _criticalModalService;
    if (critical != null && critical.blocksOperationalPopups) return;
    final reason = _pendingReloadReason;
    unawaited(_reloadForVersion(version, reason));
  }

  Future<void> reloadForWorkspaceRecovery() async {
    if (!kIsWeb || _isReloading) return;
    _isReloading = true;
    AppErrorDialog.suppressTransientErrors(
      duration: _shutdownSuppressionWindow,
      reason: 'workspace recovery reload',
    );
    await _cancelListener();

    try {
      await web_update.clearCacheAndReload();
    } catch (e) {
      if (AppErrorDialog.isFirebaseShutdownNoise(e)) return;
      AppErrorDialog.clearTransientSuppression();
      _isReloading = false;
      debugPrint('⚠️ [AppUpdateService] Workspace recovery reload failed: $e');
      rethrow;
    }
  }

  int _parseBuildVersion(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  bool _wasTriggeredAfterSessionStart(
    Map<String, dynamic>? data,
    int remoteBuildVersion,
  ) {
    final startedAt = _sessionStartedAt;
    if (startedAt == null || data == null) return false;

    final triggeredAt = data['triggeredAt'];
    if (triggeredAt is Timestamp) {
      return triggeredAt.toDate().isAfter(
            startedAt.subtract(const Duration(seconds: 2)),
          );
    }

    if (remoteBuildVersion <= 0) return false;
    return remoteBuildVersion >
        startedAt.subtract(const Duration(seconds: 2)).millisecondsSinceEpoch;
  }

  Future<void> _saveLocalVersion(int version) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_localVersionKey, version);
      _lastKnownVersion = version;
    } catch (e) {
      debugPrint('⚠️ [AppUpdateService] Error saving local version: $e');
    }
  }

  Future<void> _cancelListener() async {
    final subscription = _subscription;
    _subscription = null;
    if (subscription == null) return;

    try {
      await subscription.cancel();
    } catch (e) {
      if (AppErrorDialog.shouldSuppress(e)) return;
      debugPrint('⚠️ [AppUpdateService] Error cancelling listener: $e');
    }
  }

  /// Triggers a force update for ALL active clients.
  /// Only call this from admin/super_admin context.
  Future<void> triggerForceUpdate({
    required String triggeredBy,
    required bool isDevAdmin,
    String reason = 'App updated',
  }) async {
    if (!isDevAdmin) {
      throw StateError('Only the developer administrator can force updates.');
    }

    final buildVersion = DateTime.now().millisecondsSinceEpoch;
    final shouldReloadCurrentClient = kIsWeb;

    if (shouldReloadCurrentClient) {
      AppErrorDialog.suppressTransientErrors(
        duration: _shutdownSuppressionWindow,
        reason: 'force update trigger',
      );
      // Avoid observing our own local Firestore write before the write future
      // completes. The triggering browser reloads explicitly after success.
      await _cancelListener();
    }

    try {
      await _db.collection(_configDoc).doc(_forceUpdateField).set({
        'buildVersion': buildVersion,
        'buildId': buildVersion.toString(),
        'triggerId': buildVersion.toString(),
        'triggeredBy': triggeredBy,
        'triggeredAt': FieldValue.serverTimestamp(),
        'publishedAt': FieldValue.serverTimestamp(),
        'reason': reason,
        'message': reason,
        'action': 'clear_cache_and_reload',
        'clearCache': true,
        'reloadActiveClients': true,
        'updateMode': 'defer_until_safe_checkpoint',
        'graceSeconds': 0,
        'schemaVersion': 2,
      }).timeout(const Duration(seconds: 20));
    } catch (e) {
      if (AppErrorDialog.isFirebaseShutdownNoise(e)) return;
      AppErrorDialog.clearTransientSuppression();
      if (shouldReloadCurrentClient) {
        _isInitialized = false;
        _baselineInitialized = false;
        unawaited(startListening());
      }
      rethrow;
    }

    debugPrint(
        '✅ [AppUpdateService] Force update triggered: $buildVersion by $triggeredBy');

    if (shouldReloadCurrentClient) {
      _scheduleReloadForVersion(buildVersion, reason);
    }
  }

  /// Stops listening for force-update signals.
  void dispose() {
    unawaited(_cancelListener());
    _isInitialized = false;
    _baselineInitialized = false;
    _isReloading = false;
    _cancelDeferredReload?.call();
    _cancelDeferredReload = null;
    _pendingReloadVersion = null;
    _pendingReloadReason = null;
    _criticalModalService = null;
    _sessionStartedAt = null;
  }
}
