{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    canvasKitBaseUrl: "canvaskit/",
  },
  serviceWorkerSettings: null,
  onEntrypointLoaded: async function(engineInitializer) {
    if (window.qoreSetSplashStatus) {
      window.qoreSetSplashStatus('Loading menu engine…');
    }
    try {
      const appRunner = await engineInitializer.initializeEngine();
      if (window.qoreSetSplashStatus) {
        window.qoreSetSplashStatus('Launching kiosk…');
      }
      setTimeout(function() {
        if (window.qoreHideBootSplash) window.qoreHideBootSplash();
      }, 12000);
      await appRunner.runApp();
      if (window.qoreHideBootSplash) window.qoreHideBootSplash();
    } catch (e) {
      console.error('[KioskBoot] Initialization failed:', e);
      if (window.qoreSetSplashStatus) {
        window.qoreSetSplashStatus('Failed to start kiosk. Please tap Reload.');
      }
      if (window.qoreShowSplashRetry) window.qoreShowSplashRetry();
    }
  }
}).catch(function(err) {
  console.error('[KioskBoot] Loader failure:', err);
  if (window.qoreSetSplashStatus) {
    window.qoreSetSplashStatus('Network error loading kiosk. Please tap Reload.');
  }
  if (window.qoreShowSplashRetry) window.qoreShowSplashRetry();
});
