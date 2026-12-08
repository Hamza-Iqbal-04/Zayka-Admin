import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/providers/kiosk_mode_provider.dart';

void main() {
  group('KioskModeProvider browser fullscreen', () {
    test('toggleBrowserFullscreen enters and exits OS fullscreen while keeping layout', () async {
      bool browserFs = false;
      final changes = StreamController<bool>.broadcast();
      addTearDown(changes.close);

      final provider = KioskModeProvider(
        isBrowserFullscreenSupportedFn: () => true,
        isBrowserFullscreenFn: () => browserFs,
        enterBrowserFullscreenFn: () async {
          browserFs = true;
          changes.add(true);
          return true;
        },
        exitBrowserFullscreenFn: () async {
          browserFs = false;
          changes.add(false);
        },
        browserFullscreenChangesFn: () => changes.stream,
      );
      addTearDown(provider.dispose);

      expect(provider.isBrowserFullscreenSupported, isTrue);
      expect(provider.isBrowserFullscreen, isFalse);
      expect(provider.isFullscreen, isFalse);

      await provider.toggleBrowserFullscreen();
      expect(provider.isBrowserFullscreen, isTrue);
      // Must NOT hide the left navigation menu when toggling browser fullscreen
      expect(provider.isFullscreen, isFalse);

      await provider.toggleBrowserFullscreen();
      expect(provider.isBrowserFullscreen, isFalse);
      expect(provider.isFullscreen, isFalse);
    });

    test('external fullscreenchange (ESC/F11) syncs without clearing kiosk user lock', () async {
      bool browserFs = true;
      final changes = StreamController<bool>.broadcast();
      addTearDown(changes.close);

      final provider = KioskModeProvider(
        isBrowserFullscreenSupportedFn: () => true,
        isBrowserFullscreenFn: () => browserFs,
        enterBrowserFullscreenFn: () async => true,
        exitBrowserFullscreenFn: () async {},
        browserFullscreenChangesFn: () => changes.stream,
      );
      addTearDown(provider.dispose);

      provider.setKioskUser(true);
      expect(provider.isBrowserFullscreen, isTrue);
      expect(provider.isKioskModeActive, isTrue);

      // Simulate pressing ESC in Chrome
      browserFs = false;
      changes.add(false);
      await Future<void>.delayed(Duration.zero);

      expect(provider.isBrowserFullscreen, isFalse);
      expect(provider.isKioskUser, isTrue);
      expect(provider.isKioskModeActive, isTrue);
    });

    test('exitAllFullscreen clears both kiosk layout flag and browser fullscreen', () async {
      bool browserFs = true;
      final provider = KioskModeProvider(
        isBrowserFullscreenSupportedFn: () => true,
        isBrowserFullscreenFn: () => browserFs,
        enterBrowserFullscreenFn: () async => true,
        exitBrowserFullscreenFn: () async {
          browserFs = false;
        },
        browserFullscreenChangesFn: () => const Stream<bool>.empty(),
      );
      addTearDown(provider.dispose);

      provider.setFullscreen(true);
      expect(provider.isFullscreen, isTrue);
      expect(provider.isBrowserFullscreen, isTrue);

      await provider.exitAllFullscreen();
      expect(provider.isFullscreen, isFalse);
      expect(provider.isBrowserFullscreen, isFalse);
    });

    test('attemptCloseWindow delegates to injected browser close handler', () async {
      int closeCalls = 0;
      final provider = KioskModeProvider(
        isBrowserFullscreenSupportedFn: () => true,
        isBrowserFullscreenFn: () => true,
        enterBrowserFullscreenFn: () async => true,
        exitBrowserFullscreenFn: () async {},
        closeBrowserWindowFn: () async {
          closeCalls++;
          return true;
        },
        browserFullscreenChangesFn: () => const Stream<bool>.empty(),
      );
      addTearDown(provider.dispose);

      provider.setKioskUser(true);
      expect(provider.isKioskUser, isTrue);

      final closed = await provider.attemptCloseWindow();
      expect(closed, isTrue);
      expect(closeCalls, 1);
      // Kiosk user status remains intact until UserScopeService clears on sign-out
      expect(provider.isKioskUser, isTrue);
    });
  });
}
