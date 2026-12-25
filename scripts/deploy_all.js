#!/usr/bin/env node
'use strict';

/**
 * Zayka Platform — Bulk Deploy Script
 * ====================================
 * Builds the Flutter web app ONCE, then deploys it to ALL client Firebase
 * Hosting projects and auto-triggers a browser cache-clear + reload on every
 * active user session via Firestore's AppUpdateService signal.
 *
 * Usage:
 *   node scripts/deploy_all.js                           # Deploy all clients
 *   node scripts/deploy_all.js --project chowming-6f158  # Deploy one client
 *   node scripts/deploy_all.js --no-build                # Skip flutter build
 *   node scripts/deploy_all.js --dry-run                 # Simulate everything
 *
 * Run --help for full flag list.
 *
 * Environment variables (copy scripts/deploy_all.env.example → .env in the
 * project root and source it, OR set them in your shell):
 *   ZAYKA_REGISTRY_SA_KEY_PATH  — path to registry project service account JSON
 *   ZAYKA_REGISTRY_PROJECT_ID   — Firebase project ID of the registry project
 *   ZAYKA_DEV_ADMIN_UID         — your platform-owner Firebase UID
 *   ZAYKA_FLUTTER_BIN           — optional override for Flutter binary path
 *
 * If the registry env vars are not set, the script falls back to reading
 * client project IDs from scripts/clients.json (see --help).
 */

const path     = require('path');
const fs       = require('fs');
const { execSync, spawnSync, spawn } = require('child_process');
const admin    = require('firebase-admin');
const { cert, applicationDefault, initializeApp: initAdminApp } = require('firebase-admin/app');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');

// ─── ANSI colours ─────────────────────────────────────────────────────────────
const C = {
  reset:  '\x1b[0m',
  bold:   '\x1b[1m',
  dim:    '\x1b[2m',
  green:  '\x1b[32m',
  yellow: '\x1b[33m',
  red:    '\x1b[31m',
  cyan:   '\x1b[36m',
  blue:   '\x1b[34m',
  white:  '\x1b[37m',
};

const ok   = (s) => `${C.green}✅ ${s}${C.reset}`;
const warn = (s) => `${C.yellow}⚠️  ${s}${C.reset}`;
const err  = (s) => `${C.red}❌ ${s}${C.reset}`;
const info = (s) => `${C.cyan}ℹ️  ${s}${C.reset}`;
const step = (s) => `${C.blue}▶  ${s}${C.reset}`;
const dim  = (s) => `${C.dim}${s}${C.reset}`;

// ─── Project root ─────────────────────────────────────────────────────────────
const ROOT = path.resolve(__dirname, '..');

// ─── Parse CLI flags ──────────────────────────────────────────────────────────
function parseArgs(argv) {
  const args = {
    help:            false,
    dryRun:          false,
    verbose:         false,
    noBuild:         false,
    noCacheClear:    false,
    deployQr:        false,
    deployKiosk:     false,
    deployFunctions: false,
    cacheOnly:       false,
    project:         null,       // deploy single project only
    skip:            [],         // project IDs to skip
    concurrency:     3,          // max simultaneous deploys
    message:         'App updated',
  };

  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = argv[i + 1];
    const consume = () => { i++; return next; };

    switch (a) {
      case '--help':         case '-h':  args.help            = true; break;
      case '--dry-run':      case '-n':  args.dryRun          = true; break;
      case '--verbose':      case '-v':  args.verbose         = true; break;
      case '--no-build':                 args.noBuild         = true; break;
      case '--no-cache-clear':           args.noCacheClear    = true; break;
      case '--deploy-qr':                args.deployQr        = true; break;
      case '--deploy-kiosk':             args.deployKiosk     = true; break;
      case '--deploy-functions':         args.deployFunctions = true; break;
      case '--cache-only':               args.cacheOnly       = true; break;
      case '--project':                  args.project         = consume(); break;
      case '--skip':                     args.skip.push(consume()); break;
      case '--message':                  args.message         = consume(); break;
      case '--concurrency':              args.concurrency     = parseInt(consume(), 10) || 3; break;
      default:
        if (a.startsWith('--')) console.warn(warn(`Unknown flag: ${a}`));
    }
  }
  return args;
}

// ─── Help text ─────────────────────────────────────────────────────────────────
function printHelp() {
  console.log(`
${C.bold}Zayka Bulk Deploy Script${C.reset}
Deploy the Flutter web app to ALL client Firebase Hosting projects.

${C.bold}Usage:${C.reset}
  node scripts/deploy_all.js [options]

${C.bold}Options:${C.reset}
  --project <id>       Deploy to a single Firebase project only
  --skip <id>          Skip a project (repeat for multiple)
  --no-build           Skip flutter build (use existing build/web)
  --no-cache-clear     Skip writing force_update signal to Firestore
  --deploy-qr          Also deploy qr-customer-app hosting target
  --deploy-kiosk       Also deploy standalone kiosk hosting target (build/kiosk_web)
  --deploy-functions   Deploy Cloud Functions to each client project
  --cache-only         Skip hosting deploy, write cache-clear signals only
  --concurrency <n>    Max parallel deploys (default: 3)
  --message <text>     Reason shown to users during cache-clear reload
  --dry-run            Simulate everything; no files or DB writes
  --verbose            Extra debug output
  --help               Show this help

${C.bold}Client List Sources (in priority order):${C.reset}
  1. Registry Firestore (if ZAYKA_REGISTRY_SA_KEY_PATH and ZAYKA_REGISTRY_PROJECT_ID are set)
  2. scripts/clients.json (fallback — see example below)

${C.bold}scripts/clients.json format:${C.reset}
  [
    { "projectId": "mddprod-2954f",   "name": "MDD Production" },
    { "projectId": "chowming-6f158",  "name": "Chowming" }
  ]

${C.bold}Environment Variables:${C.reset}
  ZAYKA_REGISTRY_SA_KEY_PATH   Path to registry service account JSON
  ZAYKA_REGISTRY_PROJECT_ID    Registry Firebase project ID
  ZAYKA_DEV_ADMIN_UID          Platform owner UID (written to force_update)
  ZAYKA_FLUTTER_BIN            Override flutter binary path
`);
}

// ─── Preflight Checks ─────────────────────────────────────────────────────────
function findFlutterBin() {
  const override = process.env.ZAYKA_FLUTTER_BIN;
  if (override) {
    if (fs.existsSync(override)) return override;
    console.error(err(`ZAYKA_FLUTTER_BIN points to non-existent path: ${override}`));
    process.exit(1);
  }
  // Common locations
  const candidates = [
    '/Users/jatinsingh/Developer/flutter/bin/flutter',
    path.join(process.env.HOME || '', 'Developer/flutter/bin/flutter'),
    path.join(process.env.HOME || '', 'flutter/bin/flutter'),
    'flutter', // on PATH
  ];
  for (const c of candidates) {
    try {
      const r = spawnSync(c, ['--version'], { encoding: 'utf8', timeout: 10_000 });
      if (r.status === 0) return c;
    } catch (_) {}
  }
  return null;
}

function findFirebaseBin() {
  // Try npx firebase-tools first (no global install needed)
  const npx = spawnSync('npx', ['firebase-tools', '--version'], { encoding: 'utf8', timeout: 15_000 });
  if (npx.status === 0) return ['npx', 'firebase-tools'];
  // Try global firebase
  const fb = spawnSync('firebase', ['--version'], { encoding: 'utf8', timeout: 10_000 });
  if (fb.status === 0) return ['firebase'];
  return null;
}

function preflight(args) {
  console.log(`\n${C.bold}${C.cyan}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`);
  console.log(`  Zayka Bulk Deploy  ${args.dryRun ? C.yellow + '[DRY RUN — no changes]' : ''}${C.reset}`);
  console.log(`${C.cyan}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C.reset}\n`);

  // 1. Flutter
  const flutterBin = findFlutterBin();
  if (!flutterBin) {
    console.error(err('Flutter binary not found. Install Flutter or set ZAYKA_FLUTTER_BIN env var.'));
    process.exit(1);
  }
  console.log(ok(`Flutter found: ${flutterBin}`));

  // 2. Firebase CLI
  const firebaseBin = findFirebaseBin();
  if (!firebaseBin) {
    console.error(err('Firebase CLI not found. Run: npm install -g firebase-tools && firebase login'));
    process.exit(1);
  }

  // 3. Firebase authentication
  const authCheck = spawnSync(firebaseBin[0], [...firebaseBin.slice(1), 'projects:list', '--json'], {
    encoding: 'utf8', timeout: 30_000, cwd: ROOT,
  });
  if (authCheck.status !== 0) {
    console.error(err('Firebase CLI is not authenticated. Run: firebase login'));
    process.exit(1);
  }
  console.log(ok(`Firebase CLI authenticated (${firebaseBin.join(' ')})`));

  // 4. build/web must exist (or --no-build/cache-only skipped and we'll build it)
  if (!args.cacheOnly) {
    const buildWebExists = fs.existsSync(path.join(ROOT, 'build', 'web', 'index.html'));
    if (args.noBuild && !buildWebExists) {
      console.error(err('--no-build was specified but build/web/index.html does not exist. Run without --no-build first.'));
      process.exit(1);
    }
  }

  return { flutterBin, firebaseBin };
}

// ─── Client list ──────────────────────────────────────────────────────────────
async function loadClientList(args, verbose) {
  // Priority 1: Registry Firestore
  const saKeyPath   = process.env.ZAYKA_REGISTRY_SA_KEY_PATH;
  const registryPid = process.env.ZAYKA_REGISTRY_PROJECT_ID;

  if (saKeyPath && registryPid && fs.existsSync(saKeyPath)) {
    console.log(step('Loading client list from registry Firestore...'));
    try {
      const serviceAccount = JSON.parse(fs.readFileSync(saKeyPath, 'utf8'));
      const appName = `deploy-registry-${Date.now()}`;
      const registryApp = admin.initializeApp(
        { credential: admin.credential.cert(serviceAccount), projectId: registryPid },
        appName
      );
      const db = admin.firestore(registryApp);
      db.settings({ preferRest: true });

      const snapshot = await db.collection('clients')
        .where('status', '==', 'active')
        .get();

      await registryApp.delete();

      const clients = snapshot.docs.map(d => ({
        projectId:    d.data().projectId,
        name:         d.data().businessName || d.data().projectId,
        saKeyPath:    null, // registry doesn't store client SA keys
      }));

      console.log(ok(`Loaded ${clients.length} active clients from registry`));
      return clients;
    } catch (e) {
      console.warn(warn(`Registry load failed: ${e.message} — falling back to clients.json`));
    }
  }

  // Priority 2: scripts/clients.json
  const clientsJsonPath = path.join(ROOT, 'scripts', 'clients.json');
  if (fs.existsSync(clientsJsonPath)) {
    console.log(step('Loading client list from scripts/clients.json...'));
    try {
      const clients = JSON.parse(fs.readFileSync(clientsJsonPath, 'utf8'));
      if (!Array.isArray(clients)) throw new Error('clients.json must be a JSON array');
      console.log(ok(`Loaded ${clients.length} clients from scripts/clients.json`));
      return clients;
    } catch (e) {
      console.error(err(`Failed to parse scripts/clients.json: ${e.message}`));
      process.exit(1);
    }
  }

  console.error(err(
    'No client list found. Either:\n' +
    '  1. Set ZAYKA_REGISTRY_SA_KEY_PATH + ZAYKA_REGISTRY_PROJECT_ID env vars, OR\n' +
    '  2. Create scripts/clients.json (run --help for format)'
  ));
  process.exit(1);
}

// ─── Flutter build ────────────────────────────────────────────────────────────
function runFlutterBuild(flutterBin, args) {
  if (args.noBuild) {
    console.log(info('--no-build: Skipping flutter build, using existing build/web'));
    return;
  }
  console.log(`\n${step('Building Flutter web app (flutter build web --release)...')}`);
  console.log(dim('This takes ~2-3 minutes. The result will be deployed to ALL clients.'));

  if (args.dryRun) {
    console.log(dim('  [dry-run] Would run: flutter build web --release --pwa-strategy=none'));
    return;
  }

  const startMs = Date.now();
  const result = spawnSync(flutterBin, ['build', 'web', '--release', '--pwa-strategy=none'], {
    encoding: 'utf8',
    stdio: 'inherit',
    cwd: ROOT,
    timeout: 600_000, // 10 min max
  });

  if (result.status !== 0) {
    console.error(err('Flutter build failed. Fix build errors before deploying.'));
    process.exit(1);
  }
  const elapsed = Math.round((Date.now() - startMs) / 1000);
  console.log(ok(`Flutter build complete (${elapsed}s)`));

  // Stamp release.json so AppUpdateService can read buildId
  const releasePath = path.join(ROOT, 'scripts', 'prepare_admin_web_release.js');
  if (fs.existsSync(releasePath)) {
    try {
      const buildId = Date.now().toString();
      spawnSync(process.execPath, [releasePath, `--build-id=${buildId}`, `--message=${args.message}`], {
        encoding: 'utf8', stdio: 'pipe', cwd: ROOT,
      });
      console.log(ok(`release.json stamped (buildId: ${buildId})`));
    } catch (_) {
      console.warn(warn('Could not stamp release.json — continuing anyway'));
    }
  }

  // Patch flutter_bootstrap.js and service worker
  const patchJsPath = path.join(ROOT, 'scripts', 'patch_bootstrap.js');
  const patchPath = path.join(ROOT, 'scripts', 'patch_bootstrap.py');
  if (fs.existsSync(patchJsPath)) {
    try {
      spawnSync(process.execPath, [patchJsPath], { encoding: 'utf8', stdio: 'inherit', cwd: ROOT });
      console.log(ok('Bootstrap & Service Worker patched for cache safety'));
    } catch (_) {
      console.warn(warn('Could not run patch_bootstrap.js — continuing anyway'));
    }
  } else if (fs.existsSync(patchPath)) {
    try {
      spawnSync('python3', [patchPath], { encoding: 'utf8', stdio: 'inherit', cwd: ROOT });
      console.log(ok('Bootstrap & Service Worker patched for cache safety'));
    } catch (_) {
      console.warn(warn('Could not run patch_bootstrap.py — continuing anyway'));
    }
  }
}

// ─── Deploy a single client's hosting ────────────────────────────────────────
function deployHosting(client, firebaseBin, args) {
  const targets = ['--only', 'hosting:admin'];
  if (args.deployQr) targets[1] += ',hosting:qr';
  if (args.deployKiosk) targets[1] += ',hosting:kiosk';

  if (args.dryRun) {
    return { ok: true, msg: `[dry-run] Would deploy ${targets[1]} to ${client.projectId}` };
  }

  const result = spawnSync(
    firebaseBin[0],
    [
      ...firebaseBin.slice(1),
      'deploy',
      ...targets,
      `--project=${client.projectId}`,
      '--non-interactive',
    ],
    {
      encoding: 'utf8',
      stdio:    'pipe',
      cwd:      ROOT,
      timeout:  300_000, // 5 min
    }
  );

  if (result.status !== 0) {
    return {
      ok:  false,
      msg: (result.stderr || result.stdout || 'Unknown error').substring(0, 400),
    };
  }
  return { ok: true, msg: 'Hosting deployed' };
}

// ─── Trigger cache-clear + reload via Firestore ───────────────────────────────
async function triggerCacheClear(client, args, buildVersion) {
  if (args.noCacheClear) return { ok: true, msg: '--no-cache-clear: skipped' };
  if (args.dryRun)       return { ok: true, msg: '[dry-run] Would write force_update' };

  const saKeyPath = client.saKeyPath || process.env.ZAYKA_CLIENT_SA_KEY_PATH;
  let credential;

  if (saKeyPath && fs.existsSync(saKeyPath)) {
    const sa = JSON.parse(fs.readFileSync(saKeyPath, 'utf8'));
    credential = (admin.credential?.cert || cert)(sa);
  } else {
    try {
      credential = (admin.credential?.applicationDefault || applicationDefault)();
    } catch (_) {
      return {
        ok:  false,
        msg: 'No credentials for Firestore write. Set ZAYKA_CLIENT_SA_KEY_PATH or configure ADC.',
      };
    }
  }

  const appName = `deploy-client-${client.projectId}-${Date.now()}`;
  let clientApp;
  try {
    const initFn = admin.initializeApp || initAdminApp;
    clientApp = initFn(
      { credential, projectId: client.projectId },
      appName
    );
    const db = admin.firestore ? admin.firestore(clientApp) : getFirestore(clientApp);
    db.settings({ preferRest: true });

    const triggeredBy = process.env.ZAYKA_DEV_ADMIN_UID || 'zayka-deploy-script';
    const serverTimestamp = admin.firestore?.FieldValue?.serverTimestamp || FieldValue.serverTimestamp;

    await db.collection('app_config').doc('force_update').set({
      buildVersion,
      buildId:             buildVersion.toString(),
      triggerId:           buildVersion.toString(),
      triggeredBy,
      triggeredAt:         serverTimestamp(),
      publishedAt:         serverTimestamp(),
      reason:              args.message,
      message:             args.message,
      action:              'clear_cache_and_reload',
      clearCache:          true,
      reloadActiveClients: true,
      updateMode:          'defer_until_safe_checkpoint',
      graceSeconds:        0,
      schemaVersion:       2,
    });

    return { ok: true, msg: 'Cache-clear signal sent (buildVersion: ' + buildVersion + ')' };
  } catch (e) {
    return { ok: false, msg: `Firestore write failed: ${e.message}` };
  } finally {
    if (clientApp) {
      try { await clientApp.delete(); } catch (_) {}
    }
  }
}

// ─── Concurrency limiter ──────────────────────────────────────────────────────
async function runWithConcurrency(tasks, limit) {
  const results = [];
  const executing = new Set();
  for (const task of tasks) {
    const p = task().then(r => { executing.delete(p); return r; });
    executing.add(p);
    results.push(p);
    if (executing.size >= limit) {
      await Promise.race(executing);
    }
  }
  return Promise.all(results);
}

// ─── Deploy a single client's cloud functions ────────────────────────────────
function deployCloudFunctions(client, firebaseBin, args) {
  if (args.dryRun) {
    return { ok: true, msg: `[dry-run] Would deploy functions to ${client.projectId}` };
  }

  const result = spawnSync(
    firebaseBin[0],
    [
      ...firebaseBin.slice(1),
      'deploy',
      '--only',
      'functions',
      `--project=${client.projectId}`,
      '--non-interactive',
    ],
    {
      encoding: 'utf8',
      stdio:    'pipe',
      cwd:      ROOT,
      timeout:  600_000, // 10 min max
    }
  );

  if (result.status !== 0) {
    return {
      ok:  false,
      msg: (result.stderr || result.stdout || 'Unknown error').substring(0, 400),
    };
  }
  return { ok: true, msg: 'Functions deployed' };
}

// ─── Deploy one client (called in parallel) ───────────────────────────────────
async function deployClient(client, firebaseBin, args, buildVersion, idx, total) {
  const prefix = `[${idx}/${total}] ${client.name || client.projectId}`;
  console.log(`\n${step(prefix + ' — starting...')}`);

  const result = {
    projectId: client.projectId,
    name:      client.name || client.projectId,
    hosting:   null,
    functions: null,
    cacheClr:  null,
    overall:   'pending',
    startMs:   Date.now(),
  };

  // Step 1: Deploy hosting
  if (args.cacheOnly) {
    result.hosting = { ok: true, msg: 'Skipped (cache-only)' };
  } else {
    const hostingResult = deployHosting(client, firebaseBin, args);
    result.hosting = hostingResult;

    if (!hostingResult.ok) {
      console.log(err(`  ${prefix} — hosting deploy failed: ${hostingResult.msg}`));
      result.overall = 'failed';
      return result;
    }
    console.log(ok(`  ${prefix} — hosting deployed`));
  }

  // Step 1.5: Deploy Cloud Functions (if requested)
  if (args.deployFunctions) {
    console.log(step(`  ${prefix} — deploying cloud functions...`));
    const functionsResult = deployCloudFunctions(client, firebaseBin, args);
    result.functions = functionsResult;
    if (!functionsResult.ok) {
      console.log(err(`  ${prefix} — functions deploy failed: ${functionsResult.msg}`));
      result.overall = 'failed';
      return result;
    }
    console.log(ok(`  ${prefix} — functions deployed`));
  }

  // Step 2: Trigger cache-clear
  const cacheResult = await triggerCacheClear(client, args, buildVersion);
  result.cacheClr = cacheResult;

  if (!cacheResult.ok) {
    // Non-fatal: hosting/functions was deployed successfully; cache-clear failure just means
    // users won't auto-reload (they'll get it on next visit or manual refresh)
    console.log(warn(`  ${prefix} — cache-clear signal failed (non-fatal): ${cacheResult.msg}`));
    result.overall = 'partial';
  } else {
    console.log(ok(`  ${prefix} — cache-clear signal sent`));
    result.overall = 'success';
  }

  result.elapsedMs = Date.now() - result.startMs;
  return result;
}

// ─── Print final summary table ────────────────────────────────────────────────
function printSummary(results, totalMs) {
  const succeeded = results.filter(r => r.overall === 'success').length;
  const partial   = results.filter(r => r.overall === 'partial').length;
  const failed    = results.filter(r => r.overall === 'failed').length;
  const skipped   = results.filter(r => r.overall === 'skipped').length;

  console.log(`\n${C.bold}${C.cyan}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`);
  console.log(`  Deployment Summary`);
  console.log(`${C.cyan}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C.reset}`);

  const colW = 36;
  const showFuncs = results.some(r => r.functions !== null);
  let header = `${'Client'.padEnd(colW)} ${'Hosting'.padEnd(12)} `;
  if (showFuncs) header += `${'Functions'.padEnd(12)} `;
  header += `${'Cache-Clear'.padEnd(14)} Elapsed`;

  console.log(dim(header));
  console.log(dim('─'.repeat(header.length)));

  for (const r of results) {
    const name   = (r.name || r.projectId).substring(0, colW - 1).padEnd(colW);
    let hostCol, funcCol = '', cacheCol;

    if (r.overall === 'skipped') {
      hostCol  = C.yellow + 'SKIPPED'.padEnd(12) + C.reset;
      if (showFuncs) funcCol = C.yellow + 'SKIPPED'.padEnd(12) + C.reset + ' ';
      cacheCol = C.yellow + 'SKIPPED'.padEnd(14) + C.reset;
    } else {
      hostCol  = r.hosting?.ok
        ? (r.hosting.msg.includes('Skipped') ? C.dim + 'SKIPPED'.padEnd(12) + C.reset : C.green + 'OK'.padEnd(12) + C.reset)
        : C.red   + 'FAILED'.padEnd(12) + C.reset;

      if (showFuncs) {
        funcCol = r.functions
          ? (r.functions.ok ? C.green + 'OK'.padEnd(12) + C.reset : C.red + 'FAILED'.padEnd(12) + C.reset)
          : C.dim + 'SKIPPED'.padEnd(12) + C.reset;
        funcCol += ' ';
      }

      cacheCol = r.cacheClr?.ok
        ? C.green + 'OK'.padEnd(14) + C.reset
        : C.yellow + 'WARN'.padEnd(14) + C.reset;
    }

    const elapsed = r.elapsedMs ? `${Math.round(r.elapsedMs / 1000)}s` : '—';
    console.log(`${name} ${hostCol} ${funcCol}${cacheCol} ${elapsed}`);
  }

  console.log(dim('─'.repeat(header.length)));
  console.log(
    `\n  Total: ${results.length}   ` +
    `${C.green}✅ ${succeeded} succeeded${C.reset}   ` +
    (partial   ? `${C.yellow}⚡ ${partial} partial${C.reset}   ` : '') +
    (failed    ? `${C.red}❌ ${failed} failed${C.reset}   ` : '') +
    (skipped   ? `${C.yellow}⏭  ${skipped} skipped${C.reset}` : '') +
    `\n  Total time: ${Math.round(totalMs / 1000)}s`
  );

  if (failed > 0) {
    console.log(`\n${C.red}Failed projects:${C.reset}`);
    results.filter(r => r.overall === 'failed').forEach(r => {
      console.log(`  ❌ ${r.name} (${r.projectId})`);
      console.log(dim(`     ${r.hosting?.msg || ''}`));
    });
  }

  if (partial > 0) {
    console.log(`\n${C.yellow}Partial (hosting OK, cache-clear failed):${C.reset}`);
    results.filter(r => r.overall === 'partial').forEach(r => {
      console.log(`  ⚡ ${r.name} — ${r.cacheClr?.msg || ''}`);
      console.log(dim(`     Users will get the update on next page load.`));
    });
  }

  console.log('');
}

// ─── Main ─────────────────────────────────────────────────────────────────────
async function main() {
  const args = parseArgs(process.argv.slice(2));

  if (args.help) { printHelp(); process.exit(0); }

  // Validate concurrency
  if (args.concurrency < 1 || args.concurrency > 10) {
    console.error(err('--concurrency must be between 1 and 10'));
    process.exit(1);
  }

  // Pre-flight
  const { flutterBin, firebaseBin } = preflight(args);

  // Load clients
  let clients = await loadClientList(args, args.verbose);

  // Apply --project filter
  if (args.project) {
    clients = clients.filter(c => c.projectId === args.project);
    if (clients.length === 0) {
      console.error(err(`No client found with projectId: ${args.project}`));
      process.exit(1);
    }
  }

  // Apply --skip filter
  if (args.skip.length > 0) {
    const skipped = clients.filter(c => args.skip.includes(c.projectId));
    clients = clients.filter(c => !args.skip.includes(c.projectId));
    skipped.forEach(c => console.log(warn(`Skipping: ${c.name || c.projectId}`)));
  }

  // Deduplicate by projectId
  const seen = new Set();
  clients = clients.filter(c => {
    if (seen.has(c.projectId)) { console.warn(warn(`Duplicate projectId removed: ${c.projectId}`)); return false; }
    seen.add(c.projectId); return true;
  });

  if (clients.length === 0) {
    console.error(err('No clients to deploy to after applying filters.'));
    process.exit(1);
  }

  console.log(info(`Deploying to ${clients.length} client(s) with concurrency=${args.concurrency}`));
  if (args.dryRun) console.log(`\n${C.yellow}${C.bold}⚠️  DRY RUN — No files will be uploaded or Firestore documents written.${C.reset}\n`);

  // Build Flutter app once (unless cache-only is requested)
  if (!args.cacheOnly) {
    runFlutterBuild(flutterBin, args);
  } else {
    console.log(info('--cache-only: Skipping flutter build step.'));
  }

  // Single buildVersion timestamp shared across all deploys so AppUpdateService
  // treats this as a single coherent release
  const buildVersion = Date.now();
  console.log(info(`Release buildVersion: ${buildVersion}`));

  // Deploy all clients with concurrency
  const startMs = Date.now();
  const skippedResults = args.skip.map(id => ({
    projectId: id, name: id, hosting: null, cacheClr: null, overall: 'skipped',
  }));

  const tasks = clients.map((client, i) => () =>
    deployClient(client, firebaseBin, args, buildVersion, i + 1, clients.length)
  );

  const deployResults = await runWithConcurrency(tasks, args.concurrency);
  const allResults = [...deployResults, ...skippedResults];

  printSummary(allResults, Date.now() - startMs);

  const failed = deployResults.filter(r => r.overall === 'failed').length;
  process.exit(failed > 0 ? 1 : 0);
}

main().catch(e => {
  console.error(err(`Fatal error: ${e.message}`));
  if (process.env.VERBOSE || process.argv.includes('--verbose')) console.error(e.stack);
  process.exit(2);
});
