import 'package:web/web.dart' as web;

/// Hard reloads the current page on Web.
void reloadWebApp() {
  try {
    web.window.location.reload();
  } catch (_) {}
}
