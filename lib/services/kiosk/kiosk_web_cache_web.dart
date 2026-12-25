// lib/services/kiosk/kiosk_web_cache_web.dart
import 'dart:js_interop';

@JS('__kioskPrecacheImages')
external void _jsPrecacheImages(JSArray<JSString> urls);

@JS('__kioskClearImageCache')
external void _jsClearImageCache();

void precacheKioskImagesOnWeb(List<String> urls) {
  if (urls.isEmpty) return;
  try {
    final jsList = urls.map((u) => u.toJS).toList().toJS;
    _jsPrecacheImages(jsList);
  } catch (_) {}
}

Future<void> clearKioskImageCacheOnWeb() async {
  try {
    _jsClearImageCache();
  } catch (_) {}
}
