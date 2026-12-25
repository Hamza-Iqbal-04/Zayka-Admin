// lib/services/kiosk/kiosk_web_cache.dart
// Conditional export for web persistent image caching (kiosk_image_sw.js + JS Image warmup).

export 'kiosk_web_cache_stub.dart'
    if (dart.library.js_interop) 'kiosk_web_cache_web.dart';
