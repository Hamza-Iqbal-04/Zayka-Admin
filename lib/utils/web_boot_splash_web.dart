import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

/// Hides the HTML boot-splash overlay that was injected in index.html.
///
/// Uses [package:web] and [dart:js_interop] to dispatch a [CustomEvent] that
/// the JS boot loader is already listening for ('qore-flutter-loading-ready').
/// This is the most reliable and modern Dart-to-JS communication mechanism
/// for web and works across all browsers including Safari/iOS, replacing legacy
/// deprecated APIs.
void hideWebBootSplash() {
  // Primary: dispatch the CustomEvent the boot-loader is already listening for.
  try {
    web.window.dispatchEvent(web.CustomEvent('qore-flutter-loading-ready'));
  } catch (e) {
    debugPrint('⚠️ [Boot Splash] dispatchEvent failed: $e');
  }

  // Secondary: call the direct JS function as a belt-and-suspenders fallback.
  try {
    final windowObj = web.window as JSObject;
    if (windowObj.hasProperty('qoreHideBootSplash'.toJS).toDart) {
      windowObj.callMethod('qoreHideBootSplash'.toJS);
    }
  } catch (e) {
    // Non-fatal — CustomEvent above is the primary mechanism.
    debugPrint('⚠️ [Boot Splash] qoreHideBootSplash call failed: $e');
  }
}

