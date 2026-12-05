import 'package:flutter/foundation.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';

class AppLogger {
  /// Primarily for application-level logging (development tracing).
  static void info(String message) {
    debugPrint('ℹ️ [INFO] $message');
  }

  /// Primarily for application-level warnings.
  static void warning(String message) {
    debugPrint('⚠️ [WARNING] $message');
  }

  /// Alias for [warning].
  static void warn(String message) => warning(message);

  /// Reports non-fatal exceptions to Firebase Crashlytics and logs locally.
  static void error(
    String message, {
    dynamic error,
    StackTrace? stackTrace,
    Map<String, dynamic>? context,
  }) {
    try {
      debugPrint('⛔ [ERROR] $message');
      if (error != null) {
        debugPrint('Error Details: $error');
      }
      if (stackTrace != null) {
        debugPrint('Stack Trace:\n$stackTrace');
      }
      if (context != null) {
        debugPrint('Context: $context');
      }

      if (!kIsWeb) {
        try {
          FirebaseCrashlytics.instance.recordError(
            error ?? message,
            stackTrace,
            reason: message,
            information: context != null ? [context.toString()] : const [],
          ).catchError((e) {
            debugPrint('Failed to log to Crashlytics: $e');
          });
        } catch (e) {
          debugPrint('Crashlytics not initialized: $e');
        }
      } else {
        // Detailed formatting for browser console
        debugPrint('=== WEB EXCEPTION TELEMETRY ===');
        debugPrint('Message: $message');
        if (error != null) debugPrint('Error: $error');
        if (context != null) debugPrint('Context: $context');
        debugPrint('===============================');
      }
    } catch (e, st) {
      debugPrint('CRITICAL: AppLogger failed to process error: $e\n$st');
    }
  }
}
