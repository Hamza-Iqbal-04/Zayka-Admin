import 'dart:js_interop';
import 'package:web/web.dart' as web;

/// Web implementation: gathers browser/device info for bug reports.
/// Uses package:web (dart:js_interop) instead of the deprecated dart:html
/// for Safari/WasmJS compatibility with Flutter 3.29+.
Map<String, dynamic> getWebDeviceInfo() {
  try {
    final nav = web.window.navigator;
    final screen = web.window.screen;
    return {
      'userAgent': nav.userAgent,
      'screenSize': '${screen.width}x${screen.height}',
      'windowSize':
          '${web.window.innerWidth}x${web.window.innerHeight}',
      'language': nav.language,
      'url': web.window.location.href,
    };
  } catch (e) {
    return {'error': e.toString()};
  }
}

