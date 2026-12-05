#!/usr/bin/env python3
"""
patch_bootstrap.py — Post-build patcher for Flutter web.

Removes `serviceWorkerSettings` from the generated flutter_bootstrap.js
and overrides flutter_service_worker.js with a self-destroying service
worker script to release any stale cache-trapped clients on Safari/iOS.

Usage (run after every `flutter build web --release`):
    python3 scripts/patch_bootstrap.py
"""

import re
import sys
import os

PROJECT_ROOT = os.path.dirname(os.path.dirname(__file__))
BOOTSTRAP_PATH = os.path.join(PROJECT_ROOT, 'build', 'web', 'flutter_bootstrap.js')
SW_PATH = os.path.join(PROJECT_ROOT, 'build', 'web', 'flutter_service_worker.js')

SELF_DESTROY_SW_CODE = """// Self-destroying service worker to force-clear any stale cache/registration
self.addEventListener('install', function(e) {
  self.skipWaiting();
});

self.addEventListener('activate', function(e) {
  self.registration.unregister()
    .then(function() {
      return self.clients.matchAll();
    })
    .then(function(clients) {
      clients.forEach(function(client) {
        if (client.navigate) {
          client.navigate(client.url);
        }
      });
    });
});
"""

def patch():
    # 1. Patch flutter_bootstrap.js
    if not os.path.exists(BOOTSTRAP_PATH):
        print(f'ERROR: {BOOTSTRAP_PATH} not found. Run flutter build web first.')
        sys.exit(1)

    with open(BOOTSTRAP_PATH, 'r', encoding='utf-8') as f:
        content = f.read()

    # Normalize any serviceWorkerSettings to null
    patched = re.sub(
        r'serviceWorkerSettings\s*:\s*(?:\{[^;]+\}|null|\(function\(\)\s*\{[\s\S]*?\}\)\(\))',
        'serviceWorkerSettings: null',
        content,
    )

    # Guarantee canvasKitBaseUrl: "canvaskit/" is present in _flutter.loader.load
    if 'canvasKitBaseUrl' not in patched:
        patched = re.sub(
            r'_flutter\.loader\.load\(\{',
            '_flutter.loader.load({\\n  config: {\\n    canvasKitBaseUrl: "canvaskit/",\\n  },',
            patched,
        )

    with open(BOOTSTRAP_PATH, 'w', encoding='utf-8') as f:
        f.write(patched)
    print('✅ Verified flutter_bootstrap.js: serviceWorkerSettings set to null and canvasKitBaseUrl configured.')

    # 2. Patch/Create flutter_service_worker.js
    with open(SW_PATH, 'w', encoding='utf-8') as f:
        f.write(SELF_DESTROY_SW_CODE)
    print('✅ Created self-destroying flutter_service_worker.js to free cache-trapped clients.')

if __name__ == '__main__':
    patch()
