import 'dart:async';

import 'package:flutter/material.dart';

import '../services/core/web_fullscreen.dart' as web_fs;

typedef FullscreenEnterFn = Future<bool> Function();
typedef FullscreenExitFn = Future<void> Function();
typedef FullscreenBoolGetter = bool Function();
typedef FullscreenChangesFn = Stream<bool> Function();

class KioskModeProvider extends ChangeNotifier {
  KioskModeProvider({
    FullscreenBoolGetter? isBrowserFullscreenSupportedFn,
    FullscreenBoolGetter? isBrowserFullscreenFn,
    FullscreenEnterFn? enterBrowserFullscreenFn,
    FullscreenExitFn? exitBrowserFullscreenFn,
    FullscreenEnterFn? closeBrowserWindowFn,
    FullscreenChangesFn? browserFullscreenChangesFn,
  })  : _isBrowserFullscreenSupportedFn =
            isBrowserFullscreenSupportedFn ??
                (() => web_fs.isBrowserFullscreenSupported),
        _isBrowserFullscreenFn =
            isBrowserFullscreenFn ?? (() => web_fs.isBrowserFullscreen),
        _enterBrowserFullscreenFn =
            enterBrowserFullscreenFn ?? web_fs.enterBrowserFullscreen,
        _exitBrowserFullscreenFn =
            exitBrowserFullscreenFn ?? web_fs.exitBrowserFullscreen,
        _closeBrowserWindowFn =
            closeBrowserWindowFn ?? web_fs.attemptCloseBrowserWindow {
    _isBrowserFullscreen = _isBrowserFullscreenFn();
    final changes =
        (browserFullscreenChangesFn ?? web_fs.watchBrowserFullscreenChanges)();
    _fullscreenSub = changes.listen((active) {
      if (_isBrowserFullscreen != active) {
        _isBrowserFullscreen = active;
        notifyListeners();
      }
    });
  }

  final FullscreenBoolGetter _isBrowserFullscreenSupportedFn;
  final FullscreenBoolGetter _isBrowserFullscreenFn;
  final FullscreenEnterFn _enterBrowserFullscreenFn;
  final FullscreenExitFn _exitBrowserFullscreenFn;
  final FullscreenEnterFn _closeBrowserWindowFn;
  StreamSubscription<bool>? _fullscreenSub;

  bool _isFullscreen = false;
  bool _isKioskUser = false;
  bool _isBrowserFullscreen = false;

  bool get isFullscreen => _isFullscreen;
  bool get isKioskUser => _isKioskUser;
  bool get isKioskModeActive => _isKioskUser || _isFullscreen;

  /// True when the current browser/environment supports OS-level fullscreen.
  bool get isBrowserFullscreenSupported => _isBrowserFullscreenSupportedFn();

  /// Live OS/browser fullscreen state (hides Chrome tabs, URL bar & taskbar).
  bool get isBrowserFullscreen => _isBrowserFullscreen;

  void setFullscreen(bool value) {
    if (_isFullscreen != value) {
      _isFullscreen = value;
      notifyListeners();
    }
  }

  void setKioskUser(bool value) {
    if (_isKioskUser != value) {
      _isKioskUser = value;
      notifyListeners();
    }
  }

  /// Requests browser OS fullscreen (must be called from a user tap/click).
  Future<bool> enterBrowserFullscreen() async {
    final active = await _enterBrowserFullscreenFn();
    final resolved = active || _isBrowserFullscreenFn();
    if (_isBrowserFullscreen != resolved) {
      _isBrowserFullscreen = resolved;
      notifyListeners();
    }
    return resolved;
  }

  /// Exits browser OS fullscreen if currently active.
  Future<void> exitBrowserFullscreen() async {
    await _exitBrowserFullscreenFn();
    final resolved = _isBrowserFullscreenFn();
    if (_isBrowserFullscreen != resolved) {
      _isBrowserFullscreen = resolved;
      notifyListeners();
    }
  }

  /// Toggles OS browser fullscreen while keeping the app's navigation layout intact.
  Future<void> toggleBrowserFullscreen() async {
    final currentlyActive = _isBrowserFullscreenFn() || _isBrowserFullscreen;
    if (currentlyActive) {
      await exitBrowserFullscreen();
    } else {
      await enterBrowserFullscreen();
    }
  }

  /// Exits both legacy kiosk-fullscreen layout and OS browser fullscreen.
  /// For dedicated kiosk users (`isKioskUser`), callers should not allow minimizing out of kiosk.
  Future<void> exitAllFullscreen() async {
    final changedLayout = _isFullscreen;
    _isFullscreen = false;
    await _exitBrowserFullscreenFn();
    final resolvedBrowser = _isBrowserFullscreenFn();
    final changedBrowser = _isBrowserFullscreen != resolvedBrowser;
    _isBrowserFullscreen = resolvedBrowser;
    if (changedLayout || changedBrowser) {
      notifyListeners();
    }
  }

  /// Attempts to close the kiosk window cleanly after sign-out.
  Future<bool> attemptCloseWindow() async {
    return _closeBrowserWindowFn();
  }

  @override
  void dispose() {
    _fullscreenSub?.cancel();
    super.dispose();
  }
}
