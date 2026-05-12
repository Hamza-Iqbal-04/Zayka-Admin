import 'dart:async';
import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:provider/provider.dart';

import '../main.dart';
import 'notification.dart';

class FcmService {
  static final FcmService _instance = FcmService._internal();
  factory FcmService() => _instance;
  FcmService._internal();

  static const String _webVapidKey =
      String.fromEnvironment('FIREBASE_WEB_VAPID_KEY');

  final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _isInitialized = false;
  bool _localNotificationsInitialized = false;
  bool _messageHandlersSetup = false;
  String? _currentEmail;
  String? _currentStaffDocumentId;
  StreamSubscription<String>? _tokenRefreshSubscription;
  final Set<String> _currentTokenOwnerIds = {};

  // ✅ NEW: Store pending notification for cold start scenarios
  static Map<String, dynamic>? _pendingNotificationData;

  /// Check if there's a pending notification to be processed
  static bool get hasPendingNotification => _pendingNotificationData != null;

  /// Get and clear pending notification data
  static Map<String, dynamic>? consumePendingNotification() {
    final data = _pendingNotificationData;
    _pendingNotificationData = null;
    return data;
  }

  Future<void> init(String userIdentifier, {String? staffDocumentId}) async {
    _setCurrentUser(userIdentifier, staffDocumentId: staffDocumentId);
    if (_isInitialized) return;

    try {
      await _initializeLocalNotifications();
      _setupMessageHandlers();

      // Browsers only show the permission prompt from a direct user gesture.
      // On web, init only checks existing permission; the banner button calls
      // requestPermissionAndRegister() to open the prompt.
      final NotificationSettings settings = kIsWeb
          ? await _fcm.getNotificationSettings()
          : await _fcm.requestPermission(
              alert: true,
              badge: true,
              sound: true,
              provisional: false,
            );

      debugPrint('FCM Permission: ${settings.authorizationStatus}');

      if (isPermissionAllowed(settings)) {
        await _registerTokenForCurrentUser();
      }

      // 4. ✅ CRITICAL FIX: Check for initial message SYNCHRONOUSLY
      // This ensures we capture cold-start notifications before init() returns
      final RemoteMessage? initialMessage = await _fcm.getInitialMessage();
      if (initialMessage != null) {
        debugPrint('🔴 FCM: Cold start notification found during init');
        _pendingNotificationData = initialMessage.data;
      }

      _isInitialized = true;
      debugPrint("✅ FCM Service: Initialized");
    } catch (e) {
      debugPrint("❌ FCM Init error: $e");
    }
  }

  Future<NotificationSettings> requestPermissionAndRegister(
    String userIdentifier, {
    String? staffDocumentId,
  }) async {
    _setCurrentUser(userIdentifier, staffDocumentId: staffDocumentId);
    await _initializeLocalNotifications();
    _setupMessageHandlers();

    final settings = await _fcm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    debugPrint(
        'FCM Permission after user action: ${settings.authorizationStatus}');

    if (isPermissionAllowed(settings)) {
      await _registerTokenForCurrentUser();
      _isInitialized = true;
    }

    return settings;
  }

  Future<NotificationSettings> getNotificationSettings() {
    return _fcm.getNotificationSettings();
  }

  static bool isPermissionAllowed(NotificationSettings settings) {
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  void _setCurrentUser(String userIdentifier, {String? staffDocumentId}) {
    final identifier = userIdentifier.trim();
    final staffId = (staffDocumentId ?? '').trim();
    _currentEmail = identifier;
    _currentStaffDocumentId = staffId.isNotEmpty ? staffId : identifier;
  }

  Future<void> _initializeLocalNotifications() async {
    if (_localNotificationsInitialized) return;

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings();

    const InitializationSettings initializationSettings =
        InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );

    await flutterLocalNotificationsPlugin.initialize(
      initializationSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        if (response.payload != null) {
          try {
            final decoded = jsonDecode(response.payload!);
            if (decoded is Map<String, dynamic>) {
              _handleNotificationTap(decoded);
            }
          } catch (e) {
            debugPrint("Notification Payload Error: $e");
          }
        }
      },
    );
    _localNotificationsInitialized = true;
  }

  void _setupMessageHandlers() {
    if (_messageHandlersSetup) return;
    _messageHandlersSetup = true;

    // Handle foreground messages
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      debugPrint('🔵 FCM Foreground Message: ${message.messageId}');
      final context = navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      final notifService =
          Provider.of<OrderNotificationService>(context, listen: false);
      final scopeService =
          Provider.of<UserScopeService>(context, listen: false);
      notifService.handleFCMOrder(message.data, scopeService);
    });

    // Handle background notification tap (app was in background, not terminated)
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      debugPrint('🟡 FCM Notification Tapped (Background)');
      _handleNotificationTap(message.data);
    });

    // NOTE: getInitialMessage() for terminated state is now handled in init()
    // to ensure synchronous capture before init() returns
  }

  void _handleNotificationTap(Map<String, dynamic> data) {
    final orderId = data['orderId'];
    if (orderId == null) return;

    debugPrint("🚀 Notification Tapped. Order: $orderId");

    final context = navigatorKey.currentContext;

    // If no context available (should not happen for background tap, but just in case)
    if (context == null) {
      debugPrint("📦 No context - storing notification for later processing");
      _pendingNotificationData = data;
      return;
    }

    // ✅ For background tap (onMessageOpenedApp), services should already be available
    // Try to show the dialog directly
    try {
      final notifService =
          Provider.of<OrderNotificationService>(context, listen: false);
      final scopeService =
          Provider.of<UserScopeService>(context, listen: false);

      if (scopeService.isLoaded && notifService.isInitialized) {
        debugPrint("✅ Services ready - showing order dialog directly");
        notifService.handleFCMOrder(data, scopeService);
      } else {
        // Services not ready, store for when they are
        debugPrint("⏳ Services not ready - storing for later");
        _pendingNotificationData = data;
      }
    } catch (e) {
      debugPrint("⚠️ Error accessing services: $e - storing notification");
      _pendingNotificationData = data;
    }
  }

  /// Process any pending notification. Call this after full app initialization.
  /// Returns true if a notification was processed.
  static bool processPendingNotification(
    OrderNotificationService notifService,
    UserScopeService scopeService,
  ) {
    final data = consumePendingNotification();
    if (data == null) return false;

    final orderId = data['orderId'];
    if (orderId == null) return false;

    debugPrint("🔔 Processing pending notification for order: $orderId");

    if (scopeService.isLoaded) {
      notifService.handleFCMOrder(data, scopeService);
      return true;
    } else {
      debugPrint(
          "⚠️ Scope not loaded yet - notification may be handled by backup listener");
      return false;
    }
  }

  Future<void> _registerTokenForCurrentUser() async {
    final ownerIds = _tokenOwnerIds();
    if (ownerIds.isEmpty) return;

    final token = await _getTokenSafely();
    if (token == null || token.isEmpty) {
      debugPrint('⚠️ FCM token unavailable for current device.');
      return;
    }

    _currentTokenOwnerIds
      ..clear()
      ..addAll(ownerIds);

    await _saveTokenToDatabase(ownerIds, token);

    await _tokenRefreshSubscription?.cancel();
    _tokenRefreshSubscription = _fcm.onTokenRefresh.listen(
      (newToken) => _saveTokenToDatabase(_tokenOwnerIds(), newToken),
      onError: (error) => debugPrint('⚠️ FCM token refresh error: $error'),
    );
  }

  Set<String> _tokenOwnerIds() {
    return {
      if ((_currentStaffDocumentId ?? '').trim().isNotEmpty)
        _currentStaffDocumentId!.trim(),
      if ((_currentEmail ?? '').trim().isNotEmpty) _currentEmail!.trim(),
    };
  }

  Future<String?> _getTokenSafely() async {
    try {
      if (kIsWeb && _webVapidKey.isNotEmpty) {
        return await _fcm.getToken(vapidKey: _webVapidKey);
      }
      return await _fcm.getToken();
    } catch (e) {
      if (kIsWeb && _webVapidKey.isEmpty) {
        debugPrint(
          '⚠️ FCM Web token failed. Configure FIREBASE_WEB_VAPID_KEY '
          'with the public Web Push certificate from Firebase Console.',
        );
      }
      debugPrint('❌ Error getting FCM token: $e');
      return null;
    }
  }

  Future<void> _saveTokenToDatabase(Set<String> ownerIds, String token) async {
    try {
      for (final ownerId in ownerIds) {
        await _db
            .collection('staff')
            .doc(ownerId)
            .collection('tokens')
            .doc(token)
            .set({
          'token': token,
          'lastUpdated': FieldValue.serverTimestamp(),
          'platform': defaultTargetPlatform.toString(),
          'isWeb': kIsWeb,
          'app': 'admin',
          'staffDocumentId': _currentStaffDocumentId,
          'userIdentifier': _currentEmail,
        }, SetOptions(merge: true));
      }

      // Best-effort compatibility with older rider/staff flows that still read
      // a root fcmToken field. Branch managers may not have root write access,
      // so this is deliberately non-critical.
      final primaryOwnerId = _currentStaffDocumentId;
      if (primaryOwnerId != null && primaryOwnerId.trim().isNotEmpty) {
        try {
          await _db.collection('staff').doc(primaryOwnerId).update({
            'fcmToken': token,
            'fcmTokens': FieldValue.arrayUnion([token]),
            'lastFcmTokenUpdatedAt': FieldValue.serverTimestamp(),
          });
        } catch (e) {
          debugPrint('ℹ️ Root FCM token update skipped: $e');
        }
      }

      debugPrint(
          '✅ FCM Token saved for ${ownerIds.length} staff key(s): ...${token.substring(token.length - 6)}');
    } catch (e) {
      debugPrint('❌ Error saving FCM token: $e');
    }
  }

  // ✅ NEW: Delete Token on Sign Out
  Future<void> deleteToken() async {
    try {
      final ownerIds = {
        ..._currentTokenOwnerIds,
        ..._tokenOwnerIds(),
      };
      final String? token = ownerIds.isEmpty ? null : await _getTokenSafely();
      if (token != null && ownerIds.isNotEmpty) {
        for (final ownerId in ownerIds) {
          await _db
              .collection('staff')
              .doc(ownerId)
              .collection('tokens')
              .doc(token)
              .delete()
              .catchError((_) {});
        }

        final primaryOwnerId = _currentStaffDocumentId;
        if (primaryOwnerId != null && primaryOwnerId.trim().isNotEmpty) {
          await _db.collection('staff').doc(primaryOwnerId).update({
            'fcmTokens': FieldValue.arrayRemove([token]),
            'fcmToken': FieldValue.delete(),
          }).catchError((_) {});
        }
        debugPrint("🗑️ FCM Token deleted from staff token stores.");
      }
      await _tokenRefreshSubscription?.cancel();
      _tokenRefreshSubscription = null;
      _currentTokenOwnerIds.clear();
      _isInitialized = false;
      _currentEmail = null;
      _currentStaffDocumentId = null;
    } catch (e) {
      debugPrint("❌ Error deleting FCM token: $e");
    }
  }
}
