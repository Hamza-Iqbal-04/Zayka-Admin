// lib/services/core/firestore_session_guard_web.dart
//
// Web implementation using package:web (modern dart:js_interop successor).
// This replaces the deprecated universal_html / dart:html sessionStorage
// access that was causing grey-screen crashes on Safari with Flutter 3.29+.
//
// package:web is already a direct dependency (see pubspec.yaml: web: ^1.1.1).

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:web/web.dart' as web;

/// Returns `true` if Firestore settings were already configured during this
/// browser session (prevents re-configuring the JS Firestore instance on
/// hot-restart, which causes IndexedDB lock / assertion errors in Safari).
bool isFirestoreAlreadyConfigured() {
  try {
    // Safely get sessionStorage without implicit null check assertions 
    // that happen if Safari blocks it and returns null for a non-nullable type.
    final windowObj = web.window as JSObject;
    if (!windowObj.hasProperty('sessionStorage'.toJS).toDart) return false;
    final storageNode = windowObj.getProperty('sessionStorage'.toJS);
    if (storageNode.isUndefinedOrNull) return false;
    
    final storage = storageNode as web.Storage;
    return storage.getItem('firestoreSettingsConfigured') == 'true';
  } catch (_) {
    // sessionStorage can throw in private-browsing or when storage is blocked.
    return false;
  }
}

/// Marks Firestore settings as configured in sessionStorage.
void markFirestoreConfigured() {
  try {
    final windowObj = web.window as JSObject;
    if (!windowObj.hasProperty('sessionStorage'.toJS).toDart) return;
    final storageNode = windowObj.getProperty('sessionStorage'.toJS);
    if (storageNode.isUndefinedOrNull) return;
    
    final storage = storageNode as web.Storage;
    storage.setItem('firestoreSettingsConfigured', 'true');
  } catch (_) {
    // Non-fatal if sessionStorage is blocked (private browsing, Safari ITP).
  }
}

/// Clears the Firestore configuration marker (called on fresh boot to allow
/// re-configuration after a force-reload).
void clearFirestoreConfigured() {
  try {
    final windowObj = web.window as JSObject;
    if (!windowObj.hasProperty('sessionStorage'.toJS).toDart) return;
    final storageNode = windowObj.getProperty('sessionStorage'.toJS);
    if (storageNode.isUndefinedOrNull) return;
    
    final storage = storageNode as web.Storage;
    storage.removeItem('firestoreSettingsConfigured');
  } catch (_) {}
}
