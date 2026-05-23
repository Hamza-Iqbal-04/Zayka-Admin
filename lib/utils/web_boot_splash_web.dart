import 'package:web/web.dart' as web;

void hideWebBootSplash() {
  web.window.dispatchEvent(web.CustomEvent('qore-flutter-loading-ready'));
}
