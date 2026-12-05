// lib/utils/safe_web_map_web.dart
// Web implementation: converts JS / LegacyJavaScriptObject to Dart Maps/Lists.

import 'dart:js_interop';

dynamic dartifyJsObject(dynamic value) {
  if (value == null) return null;
  if (value is Map ||
      value is List ||
      value is num ||
      value is String ||
      value is bool) {
    return value;
  }
  try {
    if (value is JSAny) {
      return value.dartify();
    }
  } catch (_) {}
  return value;
}
