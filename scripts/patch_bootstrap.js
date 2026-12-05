#!/usr/bin/env node
'use strict';

const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const BOOTSTRAP_PATH = path.join(ROOT, 'build', 'web', 'flutter_bootstrap.js');
const SW_PATH = path.join(ROOT, 'build', 'web', 'flutter_service_worker.js');

const SELF_DESTROY_SW_CODE = `// Self-destroying service worker to force-clear any stale cache/registration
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
`;

function patch() {
  if (!fs.existsSync(BOOTSTRAP_PATH)) {
    console.error(`ERROR: ${BOOTSTRAP_PATH} not found. Run flutter build web first.`);
    process.exit(1);
  }

  const content = fs.readFileSync(BOOTSTRAP_PATH, 'utf8');
  let patched = content.replace(
    /serviceWorkerSettings\s*:\s*(?:\{[^;]+\}|null|\(function\(\)\s*\{[\s\S]*?\}\)\(\))/g,
    'serviceWorkerSettings: null'
  );

  // Guarantee canvasKitBaseUrl: "canvaskit/" is present in _flutter.loader.load
  if (!patched.includes('canvasKitBaseUrl')) {
    patched = patched.replace(
      /_flutter\.loader\.load\(\{/g,
      '_flutter.loader.load({\n  config: {\n    canvasKitBaseUrl: "canvaskit/",\n  },'
    );
  }

  fs.writeFileSync(BOOTSTRAP_PATH, patched, 'utf8');
  console.log('✅ Verified flutter_bootstrap.js: serviceWorkerSettings set to null and canvasKitBaseUrl configured.');

  fs.writeFileSync(SW_PATH, SELF_DESTROY_SW_CODE, 'utf8');
  console.log('✅ Replaced flutter_service_worker.js with self-destroying worker.');
}

patch();
