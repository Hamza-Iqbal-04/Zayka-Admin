// lib/services/kiosk/kiosk_fullscreen.dart
// Conditional export for browser Fullscreen + Keyboard Lock + Wake Lock.

export 'kiosk_fullscreen_stub.dart'
    if (dart.library.js_interop) 'kiosk_fullscreen_web.dart';
