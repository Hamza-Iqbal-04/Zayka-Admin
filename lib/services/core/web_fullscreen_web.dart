import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Whether this browser context permits entering OS fullscreen mode.
bool get isBrowserFullscreenSupported {
  try {
    return web.document.fullscreenEnabled;
  } catch (_) {
    return false;
  }
}

/// Whether the document is currently displaying in OS fullscreen mode.
bool get isBrowserFullscreen {
  try {
    return web.document.fullscreenElement != null;
  } catch (_) {
    return false;
  }
}

/// Requests OS browser fullscreen on the root HTML element (hides Chrome tabs,
/// address bar, and Windows taskbar). Must be called inside a user gesture.
Future<bool> enterBrowserFullscreen() async {
  try {
    final root = web.document.documentElement;
    if (root == null) return false;
    await root.requestFullscreen().toDart;
    return isBrowserFullscreen;
  } catch (_) {
    return isBrowserFullscreen;
  }
}

/// Exits OS browser fullscreen if currently active.
Future<void> exitBrowserFullscreen() async {
  try {
    if (web.document.fullscreenElement != null) {
      await web.document.exitFullscreen().toDart;
    }
  } catch (_) {}
}

/// Attempts to close the current browser tab/window (effective on PWA/kiosk windows).
Future<bool> attemptCloseBrowserWindow() async {
  try {
    web.window.close();
    return true;
  } catch (_) {
    return false;
  }
}

/// Emits updates whenever Chrome/Edge enters or exits fullscreen (including F11 / ESC).
Stream<bool> watchBrowserFullscreenChanges() {
  late StreamController<bool> controller;
  JSFunction? handler;

  controller = StreamController<bool>.broadcast(
    onListen: () {
      handler = ((web.Event _) {
        if (!controller.isClosed) {
          controller.add(isBrowserFullscreen);
        }
      }).toJS;
      web.document.addEventListener('fullscreenchange', handler);
    },
    onCancel: () {
      if (handler != null) {
        web.document.removeEventListener('fullscreenchange', handler);
        handler = null;
      }
    },
  );

  return controller.stream;
}
