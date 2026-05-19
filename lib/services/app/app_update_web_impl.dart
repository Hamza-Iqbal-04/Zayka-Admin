import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

/// Web implementation: clears deploy/runtime caches, unregisters service
/// workers, and forces a hard page reload with cache-busting.
///
/// Auth and preference storage are intentionally preserved. A force update
/// should refresh the running app, not unexpectedly sign out every user.
Future<void> clearCacheAndReload() async {
  debugPrint('🧹 [WebUpdate] Starting full cache clear & reload...');

  // 1. Clear all Cache Storage entries (used by service workers / PWA)
  try {
    final caches = web.window.caches;
    final keysPromise = caches.keys();
    final cacheNamesJS = await keysPromise.toDart;
    final cacheNames = cacheNamesJS.toDart;
    for (var i = 0; i < cacheNames.length; i++) {
      final nameJS = cacheNames[i];
      final name = nameJS.toDart;
      debugPrint('🗑️ [WebUpdate] Deleting cache: $name');
      await caches.delete(name).toDart;
    }
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing caches: $e');
  }

  // 2. Unregister all service workers
  try {
    final sw = web.window.navigator.serviceWorker;
    final registrationsJS = await sw.getRegistrations().toDart;
    final registrations = registrationsJS.toDart;
    for (final registration in registrations) {
      debugPrint('🗑️ [WebUpdate] Unregistering service worker');
      await registration.unregister().toDart;
    }
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error unregistering service workers: $e');
  }

  // 3. Remove known Flutter service-worker markers without clearing auth,
  // theme, branch filter, or other user preferences stored in localStorage.
  try {
    for (final key in const [
      'flutter_service_worker',
      'flutter_service_worker_version',
      'flutter.flutter_service_worker_version',
    ]) {
      web.window.localStorage.removeItem(key);
      web.window.sessionStorage.removeItem(key);
    }
    debugPrint('🗑️ [WebUpdate] Flutter service worker markers cleared');
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing worker markers: $e');
  }

  // 4. Clear volatile app cache databases, while preserving Firebase Auth.
  try {
    final idb = web.window.indexedDB;
    final idbObject = idb as JSObject;

    // Check if databases() exists
    if (idbObject.hasProperty('databases'.toJS).toDart) {
      final databasesPromise = idbObject.callMethod('databases'.toJS);
      if (databasesPromise != null) {
        final dbsJS = await (databasesPromise as JSPromise).toDart;
        final dbs = (dbsJS as JSArray).toDart;
        for (final dbInfo in dbs) {
          final dbInfoObject = dbInfo as JSObject;
          final name = dbInfoObject.getProperty('name'.toJS);
          if (name != null) {
            final nameStr = (name as JSString).toDart;
            if (!_shouldDeleteIndexedDb(nameStr)) {
              debugPrint('🔒 [WebUpdate] Preserving IndexedDB: $nameStr');
              continue;
            }
            debugPrint('🗑️ [WebUpdate] Deleting IndexedDB: $nameStr');
            idb.deleteDatabase(nameStr);
          }
        }
      }
    } else {
      debugPrint(
          '⚠️ [WebUpdate] indexedDB.databases() not supported in this browser.');
    }
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing IndexedDB: $e');
  }

  // 5. Small delay to ensure all async cache operations complete
  await Future.delayed(const Duration(milliseconds: 500));

  // 6. Hard reload with cache-busting query parameter
  debugPrint('🔄 [WebUpdate] Performing hard reload with cache bust...');
  try {
    final currentUrl = web.window.location.href;
    final uri = Uri.parse(currentUrl);
    final newParams = Map<String, String>.from(uri.queryParameters)
      ..['_cb'] = DateTime.now().millisecondsSinceEpoch.toString();
    final newUri = uri.replace(queryParameters: newParams);
    web.window.location.replace(newUri.toString());
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Cache-bust reload failed, using fallback: $e');
    try {
      web.window.location.reload();
    } catch (fallbackError) {
      debugPrint('⚠️ [WebUpdate] Fallback reload failed: $fallbackError');
    }
  }
}

bool _shouldDeleteIndexedDb(String name) {
  final lower = name.toLowerCase();
  if (lower == 'firebaselocalstoragedb' ||
      lower.contains('auth') ||
      lower.contains('firestore')) {
    return false;
  }
  return lower.contains('flutter') ||
      lower.contains('cache') ||
      lower.contains('hive') ||
      lower.contains('firebase-heartbeat');
}
