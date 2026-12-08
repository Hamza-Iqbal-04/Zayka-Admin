/// Non-web no-op implementation of browser OS fullscreen helpers.
bool get isBrowserFullscreenSupported => false;

/// Whether the browser document is currently in OS fullscreen mode.
bool get isBrowserFullscreen => false;

/// Requests OS browser fullscreen mode. Returns whether fullscreen became active.
Future<bool> enterBrowserFullscreen() async => false;

/// Exits OS browser fullscreen mode if currently active.
Future<void> exitBrowserFullscreen() async {}

/// Attempts to close the browser window/tab (permitted for script-opened / kiosk windows).
Future<bool> attemptCloseBrowserWindow() async => false;

/// Emits fullscreen state changes triggered by browser UI, ESC, or F11.
Stream<bool> watchBrowserFullscreenChanges() => const Stream<bool>.empty();
