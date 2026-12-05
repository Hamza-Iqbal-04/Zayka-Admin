#!/usr/bin/env node
/**
 * Zayka Platform — Client Provisioning Script
 * ============================================
 * Industry-grade automated onboarding for new restaurant clients.
 *
 * Usage:
 *   node provision_client.js --help
 *   node provision_client.js \
 *     --name "Al Rayyan Restaurant" \
 *     --project-id zayka-alrayyan-prod \
 *     --admin-email admin@alrayyan.com \
 *     --admin-name "Ahmad Al Rayyan" \
 *     --branch-name "Main Branch" \
 *     --tier elite \
 *     --subscription-days 365
 *
 * Requirements:
 *   - Node.js >= 18
 *   - Firebase CLI authenticated (firebase login)
 *   - google-cloud/firestore, firebase-admin, firebase-tools installed
 *   - Service account key for registry project (ZAYKA_REGISTRY_SA_KEY_PATH env var)
 *   - ZAYKA_DEV_ADMIN_UID env var set (the platform owner's Firebase UID)
 *
 * See README.md for full setup instructions.
 */

'use strict';

const path    = require('path');
const fs      = require('fs');
const { execSync, spawnSync } = require('child_process');

// ─── Load helpers ────────────────────────────────────────────────────────────
const { parseArgs }          = require('./lib/cli_args');
const { validateInputs }     = require('./lib/validator');
const { ProvisioningLogger } = require('./lib/logger');
const { RegistryClient }     = require('./lib/registry_client');
const { FirestoreSeeder }    = require('./lib/firestore_seeder');
const { FirebaseCli }        = require('./lib/firebase_cli');
const { buildSummaryReport } = require('./lib/report');
const { TIER_PRESETS }       = require('./lib/feature_presets');

// ─── Main ────────────────────────────────────────────────────────────────────
async function main() {
  const args = parseArgs(process.argv.slice(2));

  // --help / --dry-run header
  if (args.help) {
    printHelp();
    process.exit(0);
  }

  const log = new ProvisioningLogger({ verbose: args.verbose, dryRun: args.dryRun });

  log.banner('Zayka Client Provisioning', args.dryRun);

  if (args.rulesDeployOnly) {
    if (!args.projectId) {
      log.error('--project-id is required for rules deployment');
      process.exit(1);
    }
    log.section('Security Rules Deployment Only');
    const cli = new FirebaseCli({ log, dryRun: args.dryRun });
    await cli.preflight();
    await cli.deployRulesAndIndexes(args.projectId);
    log.banner(`✅ Security rules successfully deployed for "${args.projectId}"`, false);
    process.exit(0);
  }

  // ─── 1. Validate all inputs before doing anything ────────────────────────
  log.section('Step 1 / 8 — Input Validation');
  const validationErrors = validateInputs(args);
  if (validationErrors.length > 0) {
    log.error('Input validation failed:');
    validationErrors.forEach(e => log.error(`  • ${e}`));
    process.exit(1);
  }
  log.success('All inputs validated');

  // ─── 2. Pre-flight checks ─────────────────────────────────────────────────
  log.section('Step 2 / 8 — Pre-flight Checks');
  const cli = new FirebaseCli({ log, dryRun: args.dryRun });
  await cli.preflight();

  // ─── 3. Check for duplicate in registry ──────────────────────────────────
  log.section('Step 3 / 8 — Registry Duplicate Check');
  const registry = new RegistryClient({ log, dryRun: args.dryRun });
  await registry.init();
  await registry.assertNotExists(args.projectId, args.adminEmail);

  // ─── 4. Create or verify Firebase project ────────────────────────────────
  log.section('Step 4 / 8 — Firebase Project');
  const projectInfo = await cli.ensureProject({
    projectId:   args.projectId,
    displayName: args.name,
  });

  // ─── 5. Enable required GCP APIs & Firebase services ─────────────────────
  log.section('Step 5 / 8 — Firebase Services & Rules');
  await cli.enableServices(args.projectId);
  await cli.deployRulesAndIndexes(args.projectId);

  // ─── 6. Seed Firestore ────────────────────────────────────────────────────
  log.section('Step 6 / 8 — Firestore Seed');
  const seeder = new FirestoreSeeder({ log, dryRun: args.dryRun });
  await seeder.init(args.projectId);

  const branchId  = seeder.generateId();
  const adminUid  = await seeder.createAdminUser({
    email:       args.adminEmail,
    displayName: args.adminName,
    phone:       args.adminPhone,
    projectId:   args.projectId,
  });

  const seedResult = await seeder.seedAll({
    projectId:        args.projectId,
    clientName:       args.name,
    branchId,
    branchName:       args.branchName,
    branchPhone:      args.branchPhone,
    branchAddress:    args.branchAddress,
    branchCity:       args.branchCity,
    branchCountry:    args.branchCountry || 'QA',
    currency:         args.currency      || 'QAR',
    adminEmail:       args.adminEmail,
    adminName:        args.adminName,
    adminUid,
    tier:             args.tier,
    subscriptionDays: args.subscriptionDays,
    devAdminUid:      process.env.ZAYKA_DEV_ADMIN_UID,
    provisionedBy:    process.env.ZAYKA_PROVISIONER_NAME || 'zayka-ops',
    recaptchaKey:     args.recaptchaKey  || '',  // ✔ Dynamic App Check key
  });

  // ─── 7. Register client in master registry ────────────────────────────────
  log.section('Step 7 / 8 — Client Registry');
  const clientId = await registry.register({
    projectId:        args.projectId,
    businessName:     args.name,
    adminEmail:       args.adminEmail,
    adminName:        args.adminName,
    adminUid,
    tier:             args.tier,
    subscriptionDays: args.subscriptionDays,
    branchId,
    branchName:       args.branchName,
    branchCity:       args.branchCity,
    branchCountry:    args.branchCountry || 'QA',
    provisionedBy:    process.env.ZAYKA_PROVISIONER_NAME || 'zayka-ops',
  });

  // ─── 8. Generate summary report ───────────────────────────────────────────
  log.section('Step 8 / 8 — Summary Report');
  const report = buildSummaryReport({
    clientId,
    projectId:    args.projectId,
    businessName: args.name,
    adminEmail:   args.adminEmail,
    adminName:    args.adminName,
    adminUid,
    branchId,
    branchName:   args.branchName,
    tier:         args.tier,
    subscriptionDays: args.subscriptionDays,
    dryRun:       args.dryRun,
    projectInfo,
    seedResult,
  });

  log.printReport(report);

  // Write report to disk for audit trail
  const reportPath = path.join(
    __dirname, 'reports',
    `${args.projectId}_${Date.now()}.json`
  );
  if (!args.dryRun) {
    fs.mkdirSync(path.dirname(reportPath), { recursive: true });
    fs.writeFileSync(reportPath, JSON.stringify(report, null, 2), 'utf8');
    log.info(`Report saved → ${reportPath}`);
  }

  log.banner(`✅ Provisioning complete for "${args.name}"`, false);
  process.exit(0);
}

function printHelp() {
  console.log(`
Zayka Client Provisioning Script
Usage: node provision_client.js [options]

REQUIRED:
  --name              Business name, e.g. "Al Rayyan Restaurant"
  --project-id        Firebase project ID, e.g. zayka-alrayyan-prod
                      Rules: lowercase, 6-30 chars, letters/digits/hyphens
  --admin-email       Owner/super-admin email address
  --admin-name        Owner's full name

BRANCH:
  --branch-name       First branch name (default: "Main Branch")
  --branch-phone      Branch phone number
  --branch-address    Branch street address
  --branch-city       Branch city
  --branch-country    ISO 2-letter country code (default: QA)

SUBSCRIPTION:
  --tier              Feature tier: basic | intermediate | elite (default: elite)
  --subscription-days Subscription length in days (default: 365)
  --currency          Currency code (default: QAR)

ADMIN ACCOUNT:
  --admin-phone       Admin phone number (optional)
  --admin-password    Initial password (auto-generated if omitted)

FLAGS:
  --dry-run           Simulate without writing anything
  --verbose           Extra debug output
  --help              Show this help

ENVIRONMENT VARIABLES:
  ZAYKA_DEV_ADMIN_UID          Your platform owner Firebase UID (REQUIRED)
  ZAYKA_REGISTRY_SA_KEY_PATH   Path to registry project service account JSON (REQUIRED)
  ZAYKA_REGISTRY_PROJECT_ID    Registry Firestore project ID (REQUIRED)
  ZAYKA_PROVISIONER_NAME       Your name for audit trail (default: zayka-ops)

EXAMPLES:
  # Full production onboard
  node provision_client.js \\
    --name "Burger Palace" \\
    --project-id zayka-burgerpalace-prod \\
    --admin-email owner@burgerpalace.com \\
    --admin-name "Ali Hassan" \\
    --branch-name "Doha Main Branch" \\
    --branch-city Doha \\
    --tier elite \\
    --subscription-days 365

  # Dry run (safe, no changes)
  node provision_client.js --name "Test" --project-id test-abc --admin-email x@x.com --admin-name "Test" --dry-run
`);
}

// ─── Run ─────────────────────────────────────────────────────────────────────
main().catch(err => {
  console.error('\n❌ Fatal provisioning error:', err.message || err);
  if (process.env.VERBOSE || process.argv.includes('--verbose')) {
    console.error(err.stack);
  }
  process.exit(2);
});
