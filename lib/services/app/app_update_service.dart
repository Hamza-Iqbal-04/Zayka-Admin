import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  StreamSubscription<DocumentSnapshot>? _subscription;
  int _lastKnownVersion = 0;
  bool _isInitialized = false;

  // ── Singleton ──
  static final AppUpdateService _instance = AppUpdateService._internal();
  factory AppUpdateService() => _instance;
  AppUpdateService._internal();

  /// Starts listening for force-update signals.
  /// Call once during app initialization, AFTER Firebase is ready.
  Future<void> startListening() async {
    if (!kIsWeb) return; // Only relevant for web deployments
    if (_isInitialized) return;
    _isInitialized = true;

    // Load the last-known version from local storage
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastKnownVersion = prefs.getInt(_localVersionKey) ?? 0;
    } catch (e) {
      debugPrint('⚠️ [AppUpdateService] Error loading local version: $e');
    }

    debugPrint(
        '🔄 [AppUpdateService] Listening for force-update signals (current: $_lastKnownVersion)');

    _subscription = _db
        .collection(_configDoc)
        .doc(_forceUpdateField)
        .snapshots()
        .listen(_onSnapshot, onError: (e) {
      debugPrint('⚠️ [AppUpdateService] Listener error: $e');
    });
  }

  void _onSnapshot(DocumentSnapshot snapshot) async {
    if (!snapshot.exists) return;

    final data = snapshot.data() as Map<String, dynamic>?;
    if (data == null) return;

    final int remoteBuildVersion = data['buildVersion'] as int? ?? 0;
    final String? reason = data['reason'] as String?;

    debugPrint(
        '🔄 [AppUpdateService] Remote buildVersion: $remoteBuildVersion, local: $_lastKnownVersion');

    // First time — just record the version, don't reload
    if (_lastKnownVersion == 0) {
      _lastKnownVersion = remoteBuildVersion;
      await _saveLocalVersion(remoteBuildVersion);
      return;
    }

    // If remote is newer, trigger cache clear + reload
    if (remoteBuildVersion > _lastKnownVersion) {
      debugPrint(
          '🚀 [AppUpdateService] New version detected! Clearing cache and reloading...');
      debugPrint('📝 Reason: ${reason ?? "No reason provided"}');

      // Save the new version BEFORE reloading to prevent reload loops
      await _saveLocalVersion(remoteBuildVersion);

      // Clear cache and reload (web-only)
      web_update.clearCacheAndReload();
    }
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

  /// Triggers a force update for ALL active clients.
  /// Only call this from admin/super_admin context.
  Future<void> triggerForceUpdate({
    required String triggeredBy,
    String reason = 'App updated',
  }) async {
    final buildVersion = DateTime.now().millisecondsSinceEpoch;

    await _db.collection(_configDoc).doc(_forceUpdateField).set({
      'buildVersion': buildVersion,
      'triggeredBy': triggeredBy,
      'triggeredAt': FieldValue.serverTimestamp(),
      'reason': reason,
    });

    debugPrint(
        '✅ [AppUpdateService] Force update triggered: $buildVersion by $triggeredBy');
  }

  /// Stops listening for force-update signals.
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    _isInitialized = false;
  }
}
