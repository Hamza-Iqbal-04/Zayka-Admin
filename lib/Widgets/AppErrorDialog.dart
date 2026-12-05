import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../main.dart';

class AppErrorDialog {
  static GlobalKey<NavigatorState>? navigatorKey;
  static Future<void> Function(String title, String body)? notificationRecorder;
  static bool _isShowing = false;
  static String? _lastMessage;
  static DateTime? _lastShownAt;
  static DateTime? _suppressTransientUntil;
  static String? _suppressReason;

  static void suppressTransientErrors({
    Duration duration = const Duration(seconds: 8),
    String reason = 'app lifecycle change',
  }) {
    _suppressTransientUntil = DateTime.now().add(duration);
    _suppressReason = reason;
  }

  static void clearTransientSuppression() {
    _suppressTransientUntil = null;
    _suppressReason = null;
  }

  static bool isFirebaseShutdownNoise(dynamic error) {
    final message = _rawMessage(error).toLowerCase();
    return message.contains('firebase is shutting down') ||
        message.contains('firestore has already been terminated') ||
        message.contains('client has already been terminated') ||
        message.contains('firebase app has been deleted') ||
        message.contains('app has already been deleted');
  }

  static bool shouldSuppress(dynamic error) {
    if (error == null) return true;
    final message = _rawMessage(error).toLowerCase();
    if (message.contains('trying to render a disposed engineflutterview') ||
        message.contains('!isdisposed') ||
        message.contains('aborttrigger') ||
        message.contains('engineflutterview') ||
        message.contains('shifted_box.dart') ||
        message.contains('transformed == position') ||
        message.contains('!_debugduringdeviceupdate') ||
        message.contains('renderflex overflowed')) {
      // Bypassed debugPrint here to avoid infinite loops and flooding the console at 60fps
      return true;
    }

    if (isFirebaseShutdownNoise(error)) {
      debugPrint('ℹ️ Suppressed Firebase lifecycle shutdown error: $error');
      return true;
    }

    // Web / Safari non-fatal browser capability rejections
    if (message.contains('orientation.lock') ||
        message.contains('screen.orientation') ||
        message.contains('requestfullscreen') ||
        message.contains('notsupportederror') ||
        message.contains('wakelock')) {
      debugPrint('ℹ️ Suppressed web browser hardware/capability error: $error');
      return true;
    }

    final until = _suppressTransientUntil;
    if (until == null || DateTime.now().isAfter(until)) return false;


    final isAuthLifecycleNoise = message.contains('permission-denied') ||
        message.contains('missing or insufficient permissions') ||
        message.contains('does not have permission') ||
        message.contains('access denied') ||
        message.contains('unauthenticated') ||
        message.contains('user-token-expired') ||
        message.contains('auth/user-token-expired') ||
        message.contains('not authenticated');

    if (isAuthLifecycleNoise) {
      debugPrint(
          'ℹ️ Suppressed transient auth error during $_suppressReason: $error');
      return true;
    }
    return false;
  }

  static bool isSystemError(dynamic error) {
    if (error is Error) return true;
    final message = _rawMessage(error).toLowerCase();
    return message.contains('assertion failed') ||
        message.contains('file:///') ||
        message.contains('package:') ||
        message.contains('setstate() or markneedsbuild') ||
        message.contains('looking up a deactivated widget') ||
        message.contains('context.select') ||
        message.contains('provider-') ||
        message.contains('stack trace') ||
        message.contains('null check operator') ||
        message.contains('nosuchmethoderror') ||
        message.contains('typeerror') ||
        message.contains('tried to call a non-function') ||
        message.contains('cannot read properties of undefined') ||
        message.contains('symbol(_name)');
  }

  static Future<void> show(
    BuildContext context,
    dynamic error, {
    String? title,
  }) async {
    if (shouldSuppress(error)) return;
    if (!context.mounted) return;

    bool isDev = false;
    try {
      final scope = context.read<UserScopeService>();
      isDev = scope.isDevAdmin;
    } catch (_) {}

    if (isSystemError(error) && !isDev) {
      debugPrint('ℹ️ Suppressed system error popup for non-dev user: $error');
      return;
    }

    await _showWithContext(context, error, title: title);
  }

  static void showGlobal(
    dynamic error, {
    String? title,
    StackTrace? stackTrace,
  }) {
    if (shouldSuppress(error)) return;
    final context = navigatorKey?.currentContext;
    if (context == null) {
      debugPrint('⚠️ AppErrorDialog skipped: navigator context unavailable');
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final currentContext = navigatorKey?.currentContext;
      if (currentContext == null || !currentContext.mounted) return;

      bool isDev = false;
      try {
        final scope = currentContext.read<UserScopeService>();
        isDev = scope.isDevAdmin;
      } catch (_) {}

      if (isSystemError(error) && !isDev) {
        debugPrint('ℹ️ Suppressed system error popup for non-dev user: $error');
        return;
      }

      _showWithContext(currentContext, error, title: title);
    });
  }

  static Future<void> _showWithContext(
    BuildContext context,
    dynamic error, {
    String? title,
  }) async {
    try {
      if (shouldSuppress(error)) return;
      if (!context.mounted) return;

      bool hasLocalizations = false;
      try {
        hasLocalizations = Localizations.of<MaterialLocalizations>(context, MaterialLocalizations) != null;
      } catch (_) {}
      if (!hasLocalizations) {
        debugPrint('⚠️ AppErrorDialog skipped: MaterialLocalizations not found in context.');
        return;
      }
      final message = friendlyMessage(error);
      if (!_shouldShow(message)) return;

      _isShowing = true;
      _lastMessage = message;
      _lastShownAt = DateTime.now();

      final resolvedTitle = title ?? titleFor(message);
      final recorder = notificationRecorder;
      if (recorder != null) {
        unawaited(recorder(resolvedTitle, message).catchError((error) {
          debugPrint('Unable to record app error notification: $error');
        }));
      }
      final theme = Theme.of(context);
      final isDark = theme.brightness == Brightness.dark;
      final color = colorFor(message);

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: isDark ? const Color(0xFF303134) : Colors.white,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
          contentPadding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          actionsPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          title: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(iconFor(message), color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  resolvedTitle,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: theme.textTheme.titleLarge?.color,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            message,
            style: TextStyle(
              height: 1.45,
              color: theme.textTheme.bodyMedium?.color,
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              style: FilledButton.styleFrom(
                backgroundColor: color,
                foregroundColor: Colors.white,
              ),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } catch (e, stack) {
      debugPrint('⚠️ Error showing AppErrorDialog: $e\n$stack');
    } finally {
      _isShowing = false;
    }
  }

  static bool _shouldShow(String message) {
    final now = DateTime.now();
    if (_isShowing) return false;
    if (_lastMessage == message &&
        _lastShownAt != null &&
        now.difference(_lastShownAt!) < const Duration(seconds: 2)) {
      return false;
    }
    return true;
  }

  static String friendlyMessage(dynamic error) {
    var message = _rawMessage(error);
    message = message
        .replaceAll(RegExp(r'^Exception:\s*'), '')
        .replaceAll(RegExp(r'^\[[^\]]+\]\s*'), '')
        .replaceAll(RegExp(r'^FirebaseException\s*\([^)]*\):\s*'), '')
        .replaceAll(RegExp(r'^PlatformException\s*\([^)]*\):\s*'), '')
        // Strip Dart's internal 'Bad state:' prefix that leaks into user-visible text
        .replaceAll(RegExp(r'^Bad state:\s*'), '')
        .trim();

    final normalized = message.toLowerCase();
    // Pricing integrity / fraud flag — specific actionable message
    if (normalized.contains('pricing integrity') ||
        normalized.contains('fraudflag') ||
        normalized.contains('requires review')) {
      return 'This order has a pricing discrepancy and cannot be processed. Please cancel and re-enter the order, or ask your manager to review it in the Orders screen.';
    }
    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      return 'Permission denied. Please contact your administrator.';
    }
    if (isFirebaseShutdownNoise(error)) {
      return 'The app is refreshing. Please wait a moment.';
    }
    if (normalized.contains('indexeddb') ||
        normalized.contains('indexeddbtransactionerror') ||
        normalized.contains('allocate target') ||
        normalized.contains('version change') ||
        normalized.contains('upgradeneeded') ||
        normalized.contains('aborterror')) {
      return 'The browser workspace cache needs a refresh. Reload the app once, then try again.';
    }
    if (normalized.contains('requires an index') ||
        normalized.contains('create index') ||
        (normalized.contains('failed-precondition') && normalized.contains('index'))) {
      return 'This lookup needs a Firestore index before it can run. Please deploy the required indexes and try again.';
    }
    if (normalized.contains('deadline-exceeded') ||
        normalized.contains('unavailable') ||
        normalized.contains('network') ||
        normalized.contains('timeout') ||
        normalized.contains('connection')) {
      return 'Network issue. Please check the connection and try again.';
    }
    if ((normalized.contains('minified:') &&
            normalized.contains('listened by')) ||
        normalized.contains('exception was thrown by minified')) {
      return 'This dashboard section could not refresh. Please reload or try again.';
    }
    if (normalized.contains('null check operator used on a null value')) {
      return 'This screen could not refresh safely. Please reload or try again.';
    }
    if (normalized.contains('assertion failed') ||
        normalized.contains('file:///') ||
        normalized.contains('package:') ||
        normalized.contains('setstate() or markneedsbuild') ||
        normalized.contains('looking up a deactivated widget') ||
        normalized.contains('context.select') ||
        normalized.contains('provider-') ||
        normalized.contains('stack trace')) {
      return 'This screen could not refresh safely. Please reload or try again.';
    }
    if (normalized.contains('already has a completed attendance record')) {
      return 'This staff member already clocked out for this attendance date. To change the time or status, open Attendance and regularize the existing record.';
    }
    if (normalized.contains('not scheduled to work today')) {
      return 'This staff member is not scheduled today. Enable Allow Unscheduled Clock-Ins in Attendance Settings, or assign a shift first.';
    }
    if (normalized.contains('cannot unlock a payroll run with recorded disbursements') ||
        normalized.contains('recorded disbursements')) {
      return 'Cannot unlock this payroll run because payments have already been disbursed. To maintain accounting reconciliation, process an adjustment via Payroll Corrections or void recorded payments first.';
    }
    if (normalized.contains('already unlocked') ||
        normalized.contains('already reopened')) {
      return 'This payroll run is already unlocked and open for adjustments.';
    }
    if (normalized.contains('cannot unlock a cancelled') ||
        normalized.contains('cannot unlock a voided')) {
      return 'Cancelled or voided payroll runs cannot be unlocked.';
    }
    if (normalized.contains('payroll run') && normalized.contains('not exist')) {
      return 'This payroll run record was not found. Please refresh the history tab.';
    }
    if (normalized.contains('dart exception') ||
        normalized.contains('dart error') ||
        normalized.contains('javascript error')) {
      return 'The operation encountered a connection or runtime issue. Please refresh the dashboard and try again.';
    }
    if (message.isEmpty) return 'Something went wrong. Please try again.';
    return message;
  }

  static String _rawMessage(dynamic error) {
    if (error == null) return '';
    if (error is FirebaseException) {
      final msg = error.message?.trim();
      if (msg != null && msg.isNotEmpty && msg != error.code) {
        return msg;
      }
      return error.message ?? error.code;
    }
    return error.toString();
  }

  static String titleFor(String message) {
    final normalized = message.toLowerCase();
    if (normalized.contains('pricing discrepancy') ||
        normalized.contains('pricing integrity')) {
      return 'Pricing Review Required';
    }
    if (normalized.contains('disbursement') ||
        (normalized.contains('payroll') && normalized.contains('unlock'))) {
      return 'Payroll Locked';
    }
    if (normalized.contains('permission')) return 'Permission Needed';
    if (normalized.contains('index') || normalized.contains('setup')) {
      return 'Setup Needed';
    }
    if (normalized.contains('network') || normalized.contains('connection')) {
      return 'Connection Issue';
    }
    if (normalized.contains('already clocked out') ||
        normalized.contains('already completed')) {
      return 'Already Completed';
    }
    if (normalized.contains('not scheduled')) return 'Not Scheduled';
    if (normalized.contains('required') ||
        normalized.contains('select') ||
        normalized.contains('invalid')) {
      return 'Action Needed';
    }
    return 'Notice';
  }

  static IconData iconFor(String message) {
    final normalized = message.toLowerCase();
    if (normalized.contains('pricing discrepancy') ||
        normalized.contains('pricing integrity')) {
      return Icons.price_check_rounded;
    }
    if (normalized.contains('permission')) return Icons.lock_outline_rounded;
    if (normalized.contains('network') || normalized.contains('connection')) {
      return Icons.wifi_off_rounded;
    }
    if (normalized.contains('already')) return Icons.info_outline_rounded;
    if (normalized.contains('required') ||
        normalized.contains('select') ||
        normalized.contains('invalid')) {
      return Icons.error_outline_rounded;
    }
    return Icons.warning_amber_rounded;
  }

  static Color colorFor(String message) {
    final normalized = message.toLowerCase();
    if (normalized.contains('pricing discrepancy') ||
        normalized.contains('pricing integrity')) {
      return Colors.orange.shade800;
    }
    if (normalized.contains('already')) return Colors.blueGrey;
    if (normalized.contains('network') || normalized.contains('connection')) {
      return Colors.amber.shade800;
    }
    if (normalized.contains('not scheduled')) return Colors.orange.shade700;
    return Colors.red.shade600;
  }
}

Future<void> showAppErrorDialog(
  BuildContext context,
  dynamic error, {
  String? title,
}) {
  return AppErrorDialog.show(context, error, title: title);
}
