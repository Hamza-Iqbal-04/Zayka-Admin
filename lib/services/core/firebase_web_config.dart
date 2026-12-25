// lib/services/core/firebase_web_config.dart
// Shared dynamic Firebase Hosting config loader (/__/firebase/init.json)
// used by both the Admin app (main.dart) and the standalone Kiosk app
// (main_kiosk.dart) so every Firebase Hosting site / custom domain boots
// against the right Firebase project automatically.

import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Fetches the Firebase config served by Firebase Hosting at runtime.
/// Retries on transient network hiccups. On non-localhost web origins, throws
/// rather than silently falling back to the compiled production project.
Future<FirebaseOptions?> fetchHostingFirebaseConfig() async {
  // Only applicable on web. On mobile, always use the compiled options.
  if (!kIsWeb) return null;
  final host = Uri.base.host.toLowerCase();
  final isLocalhost = host == 'localhost' || host == '127.0.0.1' || host.isEmpty;

  Object? lastError;
  for (int attempt = 1; attempt <= 2; attempt++) {
    final client = http.Client();
    try {
      final response = await client
          .get(Uri.parse('/__/firebase/init.json'))
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) {
        if (isLocalhost) {
          debugPrint(
            'ℹ️ [Firebase] /__/firebase/init.json returned ${response.statusCode} '
            '— using compiled fallback (local dev mode)',
          );
          return null;
        }
        lastError = StateError(
          '/__/firebase/init.json returned HTTP ${response.statusCode}',
        );
        continue;
      }
      final Map<String, dynamic> raw =
          jsonDecode(response.body) as Map<String, dynamic>;
      final projectId = (raw['projectId'] as String? ?? '').trim();
      if (projectId.isEmpty) {
        lastError = StateError('/__/firebase/init.json missing projectId');
        continue;
      }
      debugPrint(
        '✅ [Firebase] Dynamic config loaded for project: $projectId',
      );
      return FirebaseOptions(
        apiKey: raw['apiKey'] as String? ?? '',
        appId: raw['appId'] as String? ?? '',
        messagingSenderId: raw['messagingSenderId'] as String? ?? '',
        projectId: projectId,
        authDomain: raw['authDomain'] as String?,
        storageBucket: raw['storageBucket'] as String?,
        measurementId: raw['measurementId'] as String?,
      );
    } catch (e) {
      lastError = e;
      debugPrint(
        '⚠️ [Firebase] Attempt $attempt fetching /__/firebase/init.json failed: $e',
      );
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    } finally {
      client.close();
    }
  }

  if (isLocalhost) {
    debugPrint(
      'ℹ️ [Firebase] Could not fetch /__/firebase/init.json ($lastError) '
      '— using compiled fallback config (local dev)',
    );
    return null;
  }

  throw StateError(
    'Failed to load Firebase Hosting configuration (/__/firebase/init.json): '
    '$lastError. Refusing to fall back to production config on $host.',
  );
}
