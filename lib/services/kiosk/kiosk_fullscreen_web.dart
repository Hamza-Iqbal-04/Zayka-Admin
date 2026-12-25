// lib/services/kiosk/kiosk_fullscreen_web.dart
import 'dart:js_interop';

@JS('__kioskIsFullscreenSupported')
external bool _jsIsFullscreenSupported();

@JS('__kioskIsFullscreen')
external bool _jsIsFullscreen();

@JS('__kioskIsIosBrowserTab')
external bool _jsIsIosBrowserTab();

@JS('__kioskEnterFullscreen')
external JSPromise<JSBoolean> _jsEnterFullscreen();

@JS('__kioskExitFullscreen')
external JSPromise<JSBoolean> _jsExitFullscreen();

@JS('__kioskSetLocked')
external void _jsSetLocked(bool locked);

@JS('__kioskOnFullscreenExited')
external set _jsOnFullscreenExited(JSFunction? callback);

bool isKioskFullscreenSupported() {
  try {
    return _jsIsFullscreenSupported();
  } catch (_) {
    return false;
  }
}

bool isKioskFullscreenActive() {
  try {
    return _jsIsFullscreen();
  } catch (_) {
    return true;
  }
}

bool isKioskIosBrowserTab() {
  try {
    return _jsIsIosBrowserTab();
  } catch (_) {
    return false;
  }
}

Future<bool> enterKioskFullscreenLock() async {
  try {
    final res = await _jsEnterFullscreen().toDart;
    return res.toDart;
  } catch (_) {
    return false;
  }
}

Future<void> exitKioskFullscreenLock() async {
  try {
    await _jsExitFullscreen().toDart;
  } catch (_) {}
}

void setKioskFullscreenLockActive(bool locked) {
  try {
    _jsSetLocked(locked);
  } catch (_) {}
}

void setKioskFullscreenExitCallback(void Function()? onExited) {
  try {
    if (onExited == null) {
      _jsOnFullscreenExited = null;
    } else {
      _jsOnFullscreenExited = (() {
        onExited();
      }).toJS;
    }
  } catch (_) {}
}
