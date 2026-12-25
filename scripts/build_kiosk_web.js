#!/usr/bin/env node
// Builds the standalone Customer Kiosk Flutter Web app into build/kiosk_web
// using lib/main_kiosk.dart and overlays the dedicated web_kiosk/ shell so
// Admin's web/ and build/web/ remain completely untouched.

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const root = path.resolve(__dirname, '..');
const webDir = path.join(root, 'web');
const webKioskDir = path.join(root, 'web_kiosk');
const outDir = path.join(root, 'build', 'kiosk_web');
const pubspecPath = path.join(root, 'pubspec.yaml');

function argValue(name) {
  const prefix = `--${name}=`;
  const arg = process.argv.find((item) => item.startsWith(prefix));
  return arg ? arg.slice(prefix.length).trim() : '';
}

function readVersion() {
  try {
    const pubspec = fs.readFileSync(pubspecPath, 'utf8');
    const match = pubspec.match(/^version:\s*([^\s#]+)/m);
    return match ? match[1].trim() : 'unknown';
  } catch (_) {
    return 'unknown';
  }
}

function copyIfExists(src, dest) {
  if (!fs.existsSync(src)) return;
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.copyFileSync(src, dest);
}

function copyDir(src, dest) {
  if (!fs.existsSync(src)) return;
  fs.mkdirSync(dest, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    const s = path.join(src, entry.name);
    const d = path.join(dest, entry.name);
    if (entry.isDirectory()) copyDir(s, d);
    else fs.copyFileSync(s, d);
  }
}

const skipBuild = process.argv.includes('--no-build');
const treeShakeIcons = process.argv.includes('--tree-shake-icons');

// Backup Admin's web/ template files temporarily ONLY during flutter build web
// so flutter_bootstrap.js tokens ({{flutter_js}}, {{flutter_build_config}}) and
// index.html ($FLUTTER_BASE_HREF) get expanded by Flutter's own web compiler.
const templateFiles = ['index.html', 'manifest.json', 'flutter_bootstrap.js'];
const backups = new Map();

try {
  if (!skipBuild) {
    for (const file of templateFiles) {
      const target = path.join(webDir, file);
      const kioskSrc = path.join(webKioskDir, file);
      if (fs.existsSync(target)) {
        backups.set(target, fs.readFileSync(target));
      }
      fs.copyFileSync(kioskSrc, target);
    }

    const args = [
      'build',
      'web',
      '-t',
      'lib/main_kiosk.dart',
      '--output=build/kiosk_web',
      '--release',
      '--no-source-maps',
    ];
    if (!treeShakeIcons) args.push('--no-tree-shake-icons');

    console.log(`Running: flutter ${args.join(' ')}`);
    const result = spawnSync('flutter', args, {
      cwd: root,
      stdio: 'inherit',
      shell: process.platform === 'win32',
    });
    if (result.status !== 0) {
      process.exit(result.status || 1);
    }
  } else if (!fs.existsSync(path.join(outDir, 'index.html'))) {
    console.error('build/kiosk_web/index.html not found; run without --no-build first.');
    process.exit(1);
  }

  // Ensure kiosk assets, image-only cache SW & icons exist and Admin's FCM service worker is excluded.
  copyIfExists(path.join(webKioskDir, 'kiosk_image_sw.js'), path.join(outDir, 'kiosk_image_sw.js'));
  copyIfExists(path.join(webDir, 'chowking.webp'), path.join(outDir, 'chowking.webp'));
  copyIfExists(path.join(webDir, 'favicon.png'), path.join(outDir, 'favicon.png'));
  copyDir(path.join(webDir, 'icons'), path.join(outDir, 'icons'));

  const swPath = path.join(outDir, 'firebase-messaging-sw.js');
  if (fs.existsSync(swPath)) fs.unlinkSync(swPath);

  const now = new Date();
  const buildId =
    argValue('build-id') ||
    process.env.BUILD_ID ||
    now.toISOString().replace(/[-:.TZ]/g, '').slice(0, 14);
  const release = {
    app: 'kiosk',
    buildId,
    version: argValue('version') || readVersion(),
    publishedAt: now.toISOString(),
    message: argValue('message') || 'Kiosk web updated',
  };
  fs.writeFileSync(
    path.join(outDir, 'release.json'),
    `${JSON.stringify(release, null, 2)}\n`,
  );

  console.log(`\nKiosk web build prepared: ${outDir}`);
  console.log(`Release manifest: ${release.buildId} (${release.version})`);
  console.log('Deploy with:');
  console.log('  firebase hosting:sites:create chowking-kiosk --project qa-chowking   (first time only)');
  console.log('  firebase deploy --only hosting:kiosk --project qa-chowking --non-interactive');
} finally {
  // ALWAYS restore Admin's web/ files even if the build fails or is aborted.
  for (const [target, buf] of backups.entries()) {
    fs.writeFileSync(target, buf);
  }
}
