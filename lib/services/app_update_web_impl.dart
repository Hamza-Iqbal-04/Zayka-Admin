import 'dart:html' as html;
import 'dart:js' as js;
import 'package:flutter/foundation.dart';

/// Web implementation: clears all Cache Storage entries,
/// unregisters service workers, and forces a hard page reload.
void clearCacheAndReload() async {
  debugPrint('🧹 [WebUpdate] Starting cache clear & reload...');

  try {
    // 1. Clear all Cache Storage entries (used by service workers / PWA)
    final cacheExists = js.context.hasProperty('caches');
    if (cacheExists) {
      await html.window.caches?.keys().then((cacheNames) async {
        for (final name in cacheNames) {
          debugPrint('🗑️ [WebUpdate] Deleting cache: $name');
          await html.window.caches?.delete(name);
        }
      });
    }
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error clearing caches: $e');
  }

  try {
    // 2. Unregister all service workers
    final sw = html.window.navigator.serviceWorker;
    if (sw != null) {
      final registrations = await sw.getRegistrations();
      for (final registration in registrations) {
        debugPrint('🗑️ [WebUpdate] Unregistering service worker');
        await registration.unregister();
      }
    }
  } catch (e) {
    debugPrint('⚠️ [WebUpdate] Error unregistering service workers: $e');
  }

  // 3. Small delay to ensure cache operations complete
  await Future.delayed(const Duration(milliseconds: 300));

  // 4. Hard reload the page (bypass browser cache)
  debugPrint('🔄 [WebUpdate] Performing hard reload...');
  html.window.location.reload();
}
