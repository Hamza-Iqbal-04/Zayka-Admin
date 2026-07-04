// lib/services/core/firestore_session_guard.dart
//
// Conditional export: picks the web implementation on Flutter web builds,
// and a no-op stub on native (Android, iOS, macOS, etc.).
//
// Uses dart.library.js_interop (not dart.library.html) because dart:html
// is deprecated in Dart 3.x and does not resolve reliably on Safari with
// the WasmJS/JS compiler backend used by Flutter 3.29+.
export 'firestore_session_guard_stub.dart'
    if (dart.library.js_interop) 'firestore_session_guard_web.dart';
