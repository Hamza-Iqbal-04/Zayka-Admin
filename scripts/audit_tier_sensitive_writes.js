#!/usr/bin/env node

const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const libDir = path.join(root, 'lib');
const strict = process.argv.includes('--strict');
const allowlistPath = path.join(__dirname, 'tier_sensitive_write_allowlist.json');

const sensitiveCollections = [
  'Orders',
  'Branch',
  'ingredients',
  'stock_movements',
  'waste_entries',
  'stock_transfers',
  'payroll_runs',
  'attendance',
  'mail',
  'po_email_requests',
  'supplier_email_requests',
  'purchase_orders',
  'purchase_requests',
  'suppliers',
  'pos_registers',
];

const allowedLowRisk = [
  /lib\/services\/core\/app_feature_service\.dart$/,
  /lib\/services\/core\/app_notification_service\.dart$/,
  /lib\/services\/bug_report/,
  /lib\/services\/upload\/image_upload_service\.dart$/,
  /lib\/services\/app\/app_update_web_impl\.dart$/,
];

const highRiskCollections = new Set([
  'Orders',
  'Branch',
  'stock_movements',
  'waste_entries',
  'payroll_runs',
  'attendance',
  'mail',
  'po_email_requests',
  'supplier_email_requests',
  'pos_registers',
]);

function walk(dir, output = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walk(full, output);
    } else if (entry.isFile() && full.endsWith('.dart')) {
      output.push(full);
    }
  }
  return output;
}

function isAllowed(rel) {
  return allowedLowRisk.some((pattern) => pattern.test(rel));
}

function lineLooksSensitive(line) {
  if (!/[.]set\(|[.]update\(|[.]delete\(|transaction[.]set\(|transaction[.]update\(|transaction[.]delete\(|batch[.]set\(|batch[.]update\(|batch[.]delete\(/.test(line)) {
    return false;
  }
  return true;
}

function classifyFinding(collection, rel, line) {
  if (collection === 'Branch' && /[.]delete\(/.test(line)) {
    return {
      severity: 'P1',
      hint: 'Branch destructive admin CRUD. Keep restricted and documented, or move to an admin callable.',
    };
  }
  if (collection === 'Orders') {
    return {
      severity: 'P0',
      hint: 'Order lifecycle writes should use POS/KDS/server callables.',
    };
  }
  if (collection === 'Branch') {
    return {
      severity: 'P0',
      hint: 'Table/status/timing writes should use server callables.',
    };
  }
  if (collection === 'attendance' || collection === 'payroll_runs') {
    return {
      severity: 'P1',
      hint: 'Attendance/payroll writes must be tier-gated and idempotent.',
    };
  }
  if (collection === 'mail' || rel.includes('email')) {
    return {
      severity: 'P1',
      hint: 'Email writes should go through approval/send callables.',
    };
  }
  if (highRiskCollections.has(collection)) {
    return {
      severity: 'P1',
      hint: 'Sensitive mutation needs a feature/role guard or callable owner.',
    };
  }
  return {
    severity: 'P2',
    hint: 'Review for tier guard and staff-safe error handling.',
  };
}

function severityRank(severity) {
  return { P0: 0, P1: 1, P2: 2 }[severity] ?? 3;
}

function nearbyCollection(lines, index) {
  const line = lines[index] || '';
  const sameLine = detectCollection(line);
  if (sameLine) return sameLine;
  if (/collection\(/.test(line)) return null;

  const start = Math.max(0, index - 8);
  const end = Math.min(lines.length, index + 3);
  const window = lines.slice(start, end).join('\n');
  return detectCollection(window);
}

function detectCollection(text) {
  for (const collection of sensitiveCollections) {
    const escaped = collection.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const patterns = [
      new RegExp(`collection\\(['"\`]${escaped}['"\`]\\)`),
      new RegExp(`collection\\(AppConstants\\.collection${collection}\\)`),
      new RegExp(`AppConstants\\.collection${collection}`),
      new RegExp(`['"\`]${escaped}['"\`]`),
    ];
    if (patterns.some((pattern) => pattern.test(text))) return collection;
  }
  return null;
}

const findings = [];
const allowlist = fs.existsSync(allowlistPath)
  ? JSON.parse(fs.readFileSync(allowlistPath, 'utf8'))
  : [];

function allowlistMatch(finding) {
  const now = new Date();
  return allowlist.find((entry) => {
    if (!entry || typeof entry !== 'object') return false;
    if (entry.file !== finding.file) return false;
    if (entry.collection !== finding.collection) return false;
    if (!entry.reason || !entry.owner || !entry.featureGate || !entry.guard || !entry.expires) {
      return false;
    }
    const expiry = new Date(`${entry.expires}T23:59:59.999Z`);
    if (Number.isNaN(expiry.getTime()) || expiry < now) return false;
    return true;
  }) || null;
}

for (const file of walk(libDir)) {
  const rel = path.relative(root, file).replace(/\\/g, '/');
  if (isAllowed(rel)) continue;
  const lines = fs.readFileSync(file, 'utf8').split(/\r?\n/);
  lines.forEach((line, index) => {
    if (!lineLooksSensitive(line)) return;
    const collection = nearbyCollection(lines, index);
    if (!collection) return;
    const classification = classifyFinding(collection, rel, line);
    const finding = {
      file: rel,
      line: index + 1,
      collection,
      ...classification,
      text: line.trim().slice(0, 160),
    };
    const allowed = allowlistMatch(finding);
    findings.push({
      ...finding,
      allowed: Boolean(allowed),
      allowlistReason: allowed?.reason || '',
      allowlistOwner: allowed?.owner || '',
      allowlistGuard: allowed?.guard || '',
      allowlistExpires: allowed?.expires || '',
    });
  });
}

if (findings.length === 0) {
  console.log('No tier-sensitive direct write candidates found.');
  process.exit(0);
}

findings.sort((a, b) => {
  const severityDiff = severityRank(a.severity) - severityRank(b.severity);
  if (severityDiff !== 0) return severityDiff;
  return `${a.file}:${a.line}`.localeCompare(`${b.file}:${b.line}`);
});

console.log(`Found ${findings.length} tier-sensitive direct write candidate(s):`);
for (const item of findings) {
  const prefix = item.allowed ? 'ALLOWLISTED' : item.severity;
  console.log(`- ${prefix} ${item.file}:${item.line} [${item.collection}] ${item.text}`);
  console.log(`  hint: ${item.hint}`);
  if (item.allowed) {
    console.log(`  allowlist: owner=${item.allowlistOwner}; guard=${item.allowlistGuard}; expires=${item.allowlistExpires}; reason=${item.allowlistReason}`);
  }
}

const unreviewed = findings.filter((item) => !item.allowed);
if (strict && unreviewed.length > 0) {
  console.error(`\nStrict mode failed. ${unreviewed.length} unreviewed sensitive write(s) need callable migration or a documented allowlist entry.`);
  process.exit(1);
}

if (strict) {
  console.log('\nStrict mode passed: all sensitive writes are server-owned or explicitly allowlisted.');
}
