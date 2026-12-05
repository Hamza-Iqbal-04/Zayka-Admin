#!/usr/bin/env node

const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const pubspecPath = path.join(root, 'pubspec.yaml');
const webReleasePath = path.join(root, 'web', 'release.json');
const buildReleasePath = path.join(root, 'build', 'web', 'release.json');

function readVersion() {
  try {
    const pubspec = fs.readFileSync(pubspecPath, 'utf8');
    const match = pubspec.match(/^version:\s*([^\s#]+)/m);
    return match ? match[1].trim() : 'unknown';
  } catch (_) {
    return 'unknown';
  }
}

function argValue(name) {
  const prefix = `--${name}=`;
  const arg = process.argv.find((item) => item.startsWith(prefix));
  return arg ? arg.slice(prefix.length).trim() : '';
}

function writeJson(filePath, payload) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, `${JSON.stringify(payload, null, 2)}\n`);
}

const now = new Date();
const buildId =
  argValue('build-id') ||
  process.env.BUILD_ID ||
  now.toISOString().replace(/[-:.TZ]/g, '').slice(0, 14);
const message =
  argValue('message') || process.env.RELEASE_MESSAGE || 'App updated';
const version = argValue('version') || process.env.APP_VERSION || readVersion();
const updateMode =
  argValue('update-mode') ||
  process.env.UPDATE_MODE ||
  'defer_until_safe_checkpoint';

const release = {
  buildId,
  version,
  publishedAt: now.toISOString(),
  minSupportedBuildId: buildId,
  updateMode,
  message,
};

writeJson(webReleasePath, release);
if (fs.existsSync(path.join(root, 'build', 'web'))) {
  writeJson(buildReleasePath, release);
}

console.log(`Admin release manifest prepared: ${buildId}`);
console.log(`- ${path.relative(root, webReleasePath)}`);
if (fs.existsSync(buildReleasePath)) {
  console.log(`- ${path.relative(root, buildReleasePath)}`);
}
console.log('');
console.log('Recommended release order:');
console.log('1. flutter build web --release');
console.log('2. node scripts/prepare_admin_web_release.js --message="App updated"');
console.log('3. firebase deploy --only hosting:admin --project mddprod-2954f');
console.log('4. Trigger Force Update All Clients from Settings, or write the same buildId to app_config/force_update.');
