// lib/utils/safe_web_map.dart
// Conditional export: picks web implementation on web, stub on native VM.

export 'safe_web_map_stub.dart'
    if (dart.library.js_interop) 'safe_web_map_web.dart';
