import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

/// Web implementation: clears all Cache Storage entries, localStorage,
/// sessionStorage, IndexedDB, unregisters service workers, and forces
/// a hard page reload with cache-busting.
void clearCacheAndReload() async {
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

  // 3. Clear localStorage (SharedPreferences, Flutter engine cache)
  try {
    web.window.localStorage.clear();
    debugPrint('🗑️ [WebUpdate] localStorage cleared');
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing localStorage: $e');
  }

  // 4. Clear sessionStorage
  try {
    web.window.sessionStorage.clear();
    debugPrint('🗑️ [WebUpdate] sessionStorage cleared');
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing sessionStorage: $e');
  }

  // 5. Clear IndexedDB databases (Firestore offline cache, hive, etc.)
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
            debugPrint('🗑️ [WebUpdate] Deleting IndexedDB: $nameStr');
            idb.deleteDatabase(nameStr);
          }
        }
      }
    } else {
      debugPrint('⚠️ [WebUpdate] indexedDB.databases() not supported in this browser.');
    }
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing IndexedDB: $e');
  }

  // 6. Small delay to ensure all async cache operations complete
  await Future.delayed(const Duration(milliseconds: 500));

  // 7. Hard reload with cache-busting query parameter
  debugPrint('🔄 [WebUpdate] Performing hard reload with cache bust...');
  final currentUrl = web.window.location.href;
  final uri = Uri.parse(currentUrl);
  final newParams = Map<String, String>.from(uri.queryParameters)
    ..['_cb'] = DateTime.now().millisecondsSinceEpoch.toString();
  final newUri = uri.replace(queryParameters: newParams);
  web.window.location.replace(newUri.toString());
}
