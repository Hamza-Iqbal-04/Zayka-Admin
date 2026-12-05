'use strict';

/**
 * Provisioning Logger
 * Structured, coloured console output with step tracking.
 */

const RESET  = '\x1b[0m';
const BOLD   = '\x1b[1m';
const DIM    = '\x1b[2m';
const GREEN  = '\x1b[32m';
const YELLOW = '\x1b[33m';
const RED    = '\x1b[31m';
const CYAN   = '\x1b[36m';
const BLUE   = '\x1b[34m';
const MAGENTA= '\x1b[35m';

class ProvisioningLogger {
  constructor({ verbose = false, dryRun = false } = {}) {
    this._verbose = verbose;
    this._dryRun  = dryRun;
    this._logs    = []; // in-memory log for report
  }

  _ts() {
    return new Date().toISOString().replace('T', ' ').substring(0, 19);
  }

  _record(level, msg) {
    this._logs.push({ ts: new Date().toISOString(), level, msg });
  }

  banner(title, isDryRun) {
    const line = '═'.repeat(60);
    const dryTag = isDryRun ? `${YELLOW} [DRY RUN — NO CHANGES WILL BE MADE]${RESET}` : '';
    console.log(`\n${BOLD}${CYAN}${line}${RESET}`);
    console.log(`${BOLD}${CYAN}  ${title}${RESET}${dryTag}`);
    console.log(`${BOLD}${CYAN}${line}${RESET}\n`);
  }

  section(title) {
    console.log(`\n${BOLD}${BLUE}▶ ${title}${RESET}`);
    console.log(`${DIM}${'─'.repeat(50)}${RESET}`);
    this._record('section', title);
  }

  info(msg) {
    console.log(`${DIM}${this._ts()}${RESET}  ${msg}`);
    this._record('info', msg);
  }

  verbose(msg) {
    if (!this._verbose) return;
    console.log(`${DIM}${this._ts()}  [verbose] ${msg}${RESET}`);
    this._record('verbose', msg);
  }

  success(msg) {
    console.log(`${GREEN}  ✓ ${msg}${RESET}`);
    this._record('success', msg);
  }

  warn(msg) {
    console.log(`${YELLOW}  ⚠ ${msg}${RESET}`);
    this._record('warn', msg);
  }

  error(msg) {
    console.error(`${RED}  ✗ ${msg}${RESET}`);
    this._record('error', msg);
  }

  step(msg) {
    console.log(`${MAGENTA}  → ${msg}${RESET}`);
    this._record('step', msg);
  }

  dryRun(msg) {
    if (this._dryRun) {
      console.log(`${YELLOW}  [dry-run] ${msg}${RESET}`);
      this._record('dry_run', msg);
    }
  }

  printReport(report) {
    console.log(`\n${BOLD}${GREEN}╔══════════════════════════════════════════════╗${RESET}`);
    console.log(`${BOLD}${GREEN}║           PROVISIONING SUMMARY               ║${RESET}`);
    console.log(`${BOLD}${GREEN}╚══════════════════════════════════════════════╝${RESET}`);

    const kv = (label, value) => {
      const pad = '·'.repeat(Math.max(1, 32 - label.length));
      console.log(`  ${BOLD}${label}${RESET} ${DIM}${pad}${RESET} ${value}`);
    };

    kv('Business',         report.businessName);
    kv('Client ID',        report.clientId || '(dry-run)');
    kv('Firebase Project', report.projectId);
    kv('Tier',             report.tier.toUpperCase());
    kv('Subscription',     `${report.subscriptionDays} days`);
    kv('Expires',          report.subscriptionExpires);
    kv('Admin Email',      report.adminEmail);
    kv('Admin Name',       report.adminName);
    kv('Admin UID',        report.adminUid || '(dry-run)');
    kv('Branch ID',        report.branchId);
    kv('Branch Name',      report.branchName);
    kv('Collections Seeded', String(report.collectionsSeeded));
    kv('Documents Written',  String(report.documentsWritten));
    if (report.dryRun) {
      console.log(`\n  ${YELLOW}[DRY RUN] No actual changes were made.${RESET}`);
    }
    console.log('');
  }

  getLogs() {
    return this._logs;
  }
}

module.exports = { ProvisioningLogger };
