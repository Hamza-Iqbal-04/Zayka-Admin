import 'package:flutter/foundation.dart';

class FirestoreIndexLogger {
  static final Set<String> _loggedKeys = <String>{};

  static final RegExp _consoleUrlPattern = RegExp(
    r'https:\/\/console\.firebase\.google\.com[^\s\]\)"<>]+',
    caseSensitive: false,
  );

  static bool isMissingIndexError(Object? error) {
    if (error == null) return false;
    final text = _errorText(error).toLowerCase();
    return text.contains('requires an index') ||
        text.contains('create it here') ||
        (text.contains('failed-precondition') && text.contains('index'));
  }

  static String? extractConsoleUrl(Object? error) {
    if (error == null) return null;
    final match = _consoleUrlPattern.firstMatch(_errorText(error));
    return match?.group(0)?.replaceAll('&amp;', '&');
  }

  static void logIfMissingIndex(
    Object? error, {
    String operation = 'Firestore query',
    StackTrace? stackTrace,
  }) {
    if (!isMissingIndexError(error)) return;

    final url = extractConsoleUrl(error);
    final key = url ?? '$operation|${_singleLine(_errorText(error!))}';
    if (!_loggedKeys.add(key)) return;

    debugPrint(
      '[Firestore Index Required] $operation needs a composite index.',
      wrapWidth: 1024,
    );

    if (url != null && url.isNotEmpty) {
      debugPrint('[Firestore Index Link] $url', wrapWidth: 4096);
      if (kDebugMode) {
        // Keep the raw URL visible/clickable in Chrome and IDE consoles.
        // ignore: avoid_print
        print('[Firestore Index Link] $url');
      }
    } else {
      debugPrint(
        '[Firestore Index Error] ${_singleLine(_errorText(error!))}',
        wrapWidth: 4096,
      );
    }

    if (stackTrace != null) {
      debugPrint('[Firestore Index Stack] $stackTrace', wrapWidth: 1024);
    }
  }

  static String _errorText(Object error) {
    final parts = <String>[error.toString()];
    try {
      final message = (error as dynamic).message;
      if (message != null) parts.add(message.toString());
    } catch (_) {}
    try {
      final code = (error as dynamic).code;
      if (code != null) parts.add(code.toString());
    } catch (_) {}
    return parts.join('\n');
  }

  static String _singleLine(String value) {
    return value.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
