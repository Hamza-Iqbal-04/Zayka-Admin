{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    canvasKitBaseUrl: "canvaskit/",
  },
  serviceWorkerSettings: null,
  onEntrypointLoaded: async function(engineInitializer) {
    console.log('[Boot] Initializing engine...');
    if (window.qoreSetSplashStatus) {
      window.qoreSetSplashStatus('Initializing engine…');
    }
    
    try {
      // Let the engine automatically select the best compatible renderer (CanvasKit bundled locally)
      const appRunner = await engineInitializer.initializeEngine();
      
      console.log('[Boot] Starting application...');
      if (window.qoreSetSplashStatus) {
        window.qoreSetSplashStatus('Starting application…');
      }
      
      // Failsafe: if Safari hangs on runApp or never paints the first frame, hide the splash
      // after 12 seconds so the user can see any underlying Flutter error or white screen.
      setTimeout(function() {
        if (window.qoreHideBootSplash) {
          console.warn('[Boot] Failsafe triggered: hiding splash screen forcefully.');
          window.qoreHideBootSplash();
        }
      }, 12000);

      await appRunner.runApp();
      console.log('[Boot] App running, hiding splash.');
      
      // The splash screen is usually hidden by Dart code, but we hide it here as a robust fallback
      // once the Flutter engine guarantees the app is running.
      if (window.qoreHideBootSplash) {
        window.qoreHideBootSplash();
      }
    } catch (e) {
      console.error('[Boot] Flutter initialization failed:', e);
      if (window.qoreSetSplashStatus) {
        window.qoreSetSplashStatus('Failed to start application. Please tap Reload.');
      }
      if (window.qoreShowSplashRetry) {
        window.qoreShowSplashRetry();
      }
    }
  }
}).catch(function(err) {
  console.error('[Boot] Flutter loader encountered a critical failure:', err);
  if (window.qoreSetSplashStatus) {
    window.qoreSetSplashStatus('Network error loading app assets. Please tap Reload.');
  }
  if (window.qoreShowSplashRetry) {
    window.qoreShowSplashRetry();
  }
});
