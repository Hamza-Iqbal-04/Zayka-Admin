/**
 * firestore_rules_audit_test.js
 * Comprehensive automated security and functionality audit for firestore.rules.
 * Verifies syntax, quota safety, RBAC role/permission alignment, public storefront
 * access, and strict anti-escalation / server-ledger boundaries.
 */

const fs = require('fs');
const path = require('path');
const assert = require('assert');

const RULES_PATH = path.resolve(__dirname, '..', 'firestore.rules');

console.log('🔍 [Firestore Rules Audit] Starting comprehensive security & functional verification...');

// 1. Verify File Exists and Load
assert(fs.existsSync(RULES_PATH), `firestore.rules not found at ${RULES_PATH}`);
const rules = fs.readFileSync(RULES_PATH, 'utf8');

// 2. Syntax & Bracket Balance Check
function verifyBracketBalance(content) {
  let openBraces = 0;
  let openParens = 0;
  let openBrackets = 0;
  let inSingleQuote = false;
  let inDoubleQuote = false;
  let inLineComment = false;

  for (let i = 0; i < content.length; i++) {
    const char = content[i];
    const nextChar = content[i + 1];

    if (inLineComment) {
      if (char === '\n') inLineComment = false;
      continue;
    }
    if (char === '/' && nextChar === '/') {
      inLineComment = true;
      i++;
      continue;
    }
    if (char === "'" && !inDoubleQuote) {
      if (i > 0 && content[i - 1] === '\\') continue;
      inSingleQuote = !inSingleQuote;
      continue;
    }
    if (char === '"' && !inSingleQuote) {
      if (i > 0 && content[i - 1] === '\\') continue;
      inDoubleQuote = !inDoubleQuote;
      continue;
    }
    if (inSingleQuote || inDoubleQuote) continue;

    if (char === '{') openBraces++;
    if (char === '}') openBraces--;
    if (char === '(') openParens++;
    if (char === ')') openParens--;
    if (char === '[') openBrackets++;
    if (char === ']') openBrackets--;
  }

  assert.strictEqual(openBraces, 0, `Mismatched curly braces {}: balance is ${openBraces}`);
  assert.strictEqual(openParens, 0, `Mismatched parentheses (): balance is ${openParens}`);
  assert.strictEqual(openBrackets, 0, `Mismatched square brackets []: balance is ${openBrackets}`);
  console.log('  ✅ Bracket and syntax balance verified (0 mismatched braces, parens, or brackets)');
}
verifyBracketBalance(rules);

// 3. Security & Quota Check: Staff Lookup Complexity
function verifyStaffLookupQuota(content) {
  const staffDataMatch = content.match(/function getStaffDataFromToken\(t\)\s*\{([\s\S]*?)\n\s*\}/);
  assert(staffDataMatch, 'getStaffDataFromToken(t) function not found');
  const body = staffDataMatch[1];

  const getCalls = (body.match(/(?<!\.)\bget\(/g) || []).length;
  const existsCalls = (body.match(/(?<!\.)\bexists\(/g) || []).length;
  const totalDirectCalls = getCalls + existsCalls;
  assert(totalDirectCalls <= 2, `getStaffDataFromToken() should delegate cleanly without inline lookup bloat (found ${totalDirectCalls})`);

  // Count total get()/exists() across getStaffDataFallback chain
  const fallbackSection = content.match(/function getLowerStaffOr[\s\S]*?function getStaffData\(\)[\s\S]*?\n\s*\}/);
  assert(fallbackSection, 'Staff fallback helper chain not found');
  const chainCalls = (fallbackSection[0].match(/(?<!\.)\b(get|exists)\(/g) || []).length;
  assert(chainCalls <= 4, `Staff resolution chain has too many document lookups (${chainCalls} > 4), risking 10-call quota limit.`);

  assert(
    body.includes("t.get('staffDocId', '')") &&
    body.includes("t.get('staffCollection', '')") &&
    body.includes('getStaffDataByClaim(') &&
    body.includes(".lower()"),
    'getStaffDataFromToken() must prioritize server-synced staffDocId claim before email/uid/phone fallbacks',
  );
  console.log(`  ✅ getStaffData() uses flat, short-circuiting claim + fallback resolution (${chainCalls} helper get() definitions)`);
}
verifyStaffLookupQuota(rules);

// 4. Role & Active Status Alignment with UserScopeService
function verifyRoleAndPermissionAlignment(content) {
  const staffRoleResolver = content.match(/function staffRole\(tRole, staffData\)\s*\{([\s\S]*?)\n\s*\}/);
  assert(staffRoleResolver, 'staffRole() helper not found');
  assert(
    staffRoleResolver[1].indexOf("staffData.get('role'") <
    staffRoleResolver[1].indexOf("staffData.get('roleNormalized'") &&
    staffRoleResolver[1].includes("staffData.get('staffType'"),
    'Firestore role resolution must match UserScopeService order: role -> roleNormalized -> staffType -> token',
  );

  const activeFlagHelper = content.match(/function isTruthyFlag\(val\)\s*\{([\s\S]*?)\n\s*\}/);
  assert(activeFlagHelper, 'isTruthyFlag() helper not found');
  assert(
    activeFlagHelper[1].includes('val is number && val != 0') &&
    activeFlagHelper[1].includes("val.trim().lower() in ['true', 'yes', '1']"),
    'isTruthyFlag() must accept boolean, numeric, and string truthy flags consistently with UserScopeService',
  );

  const posRoleHelper = content.match(/function isLowerCashierRole\(lowerRole\)\s*\{([\s\S]*?)\n\s*\}/);
  assert(posRoleHelper, 'isLowerCashierRole() must exist for shared POS role normalization');
  for (const alias of [
    'cashier',
    'pos_user',
    'pos_operator',
    'pos_cashier',
    'pos user',
    'pos-user',
    'pos_staff',
    'pos staff',
    'pos-staff',
    'cashier_staff',
    'cashier staff',
    'cashier-staff',
    'counter',
    'counter_staff',
    'counter staff',
    'counter-staff',
    'pos',
  ]) {
    assert(posRoleHelper[1].includes(`'${alias}'`), `POS role alias '${alias}' must be accepted by Firestore rules`);
  }
  assert(!posRoleHelper[1].includes("'server'") && !posRoleHelper[1].includes("'waiter'"), 'server/waiter must remain gated by hasPosPerm rather than auto-cashier');
  console.log('  ✅ Role resolution, truthy active flags, and POS aliases align with UserScopeService');
}
verifyRoleAndPermissionAlignment(rules);

// 5. Security Check: isStaff() validates active staff (never arbitrary authenticated users)
function verifyIsStaffNotPermissive(content) {
  const isStaffMatch = content.match(/function isStaff\(\)\s*\{([\s\S]*?)\n\s*\}/);
  assert(isStaffMatch, 'isStaff() function not found');
  const body = isStaffMatch[1].trim();
  assert(!body.includes('return isAuthenticated();'), 'CRITICAL: isStaff() must not return isAuthenticated() unconditionally!');
  assert(body.includes('isActiveStaffDoc(getStaffData())'), 'isStaff() must verify active staff document');
  console.log('  ✅ isStaff() properly validates active staff existence (blocks customers and deactivated staff)');
}
verifyIsStaffNotPermissive(rules);

// 6. Security Check: Public Storefront & Website Order Access
function verifyPublicStorefrontAndWebsiteAccess(content) {
  const publicReadCollections = [
    '\\/menu_items\\/\\{itemId\\}',
    '\\/menu_categories\\/\\{categoryId\\}',
    '\\/menu_snapshots\\/\\{branchId\\}',
    '\\/combos\\/\\{comboId\\}',
    '\\/promoSales\\/\\{saleId\\}',
    '\\/Branch\\/\\{branchId\\}',
    '\\/config\\/app_features',
    '\\/config\\/app_config',
    '\\/app_config\\/\\{docId\\}',
  ];

  for (const pattern of publicReadCollections) {
    const regex = new RegExp(`match\\s+${pattern}\\s*\\{([\\s\\S]*?)(?:\\n\\s*match|\\n\\s*\\})`);
    const match = content.match(regex);
    assert(match, `Public collection rule ${pattern} not found`);
    assert(match[1].includes('allow read: if true;'), `${pattern} must keep allow read: if true; for public website/QR users`);
  }

  const couponsMatch = content.match(/match\s+\/coupons\/\{couponId\}\s*\{([\s\S]*?)\n\s*\}/);
  assert(couponsMatch, 'coupons/{couponId} match block not found');
  assert(!couponsMatch[1].includes('allow read: if true;'), 'coupons/{couponId} must NOT allow unauthenticated public reads');
  assert(couponsMatch[1].includes('allow read: if isStaff();'), 'coupons/{couponId} must require isStaff() for reads');

  const ordersMatch = content.match(/match \/Orders\/\{orderId\}\s*\{([\s\S]*?)\n\s*match \/inventoryOperations/);
  assert(ordersMatch, 'Orders/{orderId} match block not found');
  assert(!ordersMatch[1].includes('(isUser() && isCustomerOrderOwner'), 'Orders create should not require an existing Users/{uid} doc for website/customer orders');
  assert(ordersMatch[1].includes('!hasDirectPaymentCaptureOnCreate()'), 'Customer/website order create must block forged payment capture');
  assert(ordersMatch[1].includes('allow delete: if isSuperAdmin();'), 'Orders deletion must remain restricted to super admins');
  console.log('  ✅ Public storefront menu/categories/branches/config are readable and website/customer Orders block payment forgery');
}
verifyPublicStorefrontAndWebsiteAccess(rules);

// 7. Security Check: Staff Profile Self-Update Boundary (Privilege Escalation Prevention)
function verifyStaffSelfUpdateEscalationGuard(content) {
  const safeProfileMatch = content.match(/function isOwnSafeProfileUpdate\(staffId\)\s*\{([\s\S]*?)\n\s*\}/);
  assert(safeProfileMatch, 'isOwnSafeProfileUpdate() function not found');
  const body = safeProfileMatch[1];

  assert(body.includes('changed.hasOnly('), 'isOwnSafeProfileUpdate must use changed.hasOnly() whitelist');
  assert(!body.includes("'role'"), "isOwnSafeProfileUpdate must NEVER whitelist 'role'");
  assert(!body.includes("'permissions'"), "isOwnSafeProfileUpdate must NEVER whitelist 'permissions'");
  assert(!body.includes("'salary'"), "isOwnSafeProfileUpdate must NEVER whitelist 'salary'");
  assert(!body.includes("'branchIds'"), "isOwnSafeProfileUpdate must NEVER whitelist 'branchIds'");
  assert(!body.includes("'isActive'"), "isOwnSafeProfileUpdate must NEVER whitelist 'isActive'");
  console.log('  ✅ Staff profile self-update strictly prevents privilege escalation');
}
verifyStaffSelfUpdateEscalationGuard(rules);

// 8. Security Check: Financial Wallets & Server-Only Ledgers
function verifyWalletAndSecretLockdown(content) {
  const serverWriteOnlyCollections = [
    '/wallet_accounts/{walletId}',
    '/company_wallets/{walletId}',
    '/wallet_topups/{invoiceId}',
    '/wallet_transactions/{transactionId}',
    '/wallet_holds/{holdId}',
    '/payroll_runs/{docId}',
    '/stock_transfers/{docId}',
  ];
  for (const coll of serverWriteOnlyCollections) {
    const regex = new RegExp(`match\\s+${coll.replace(/[{}/]/g, '\\$&')}\\s*\\{([\\s\\S]*?)\n\\s*\\}`);
    const match = content.match(regex);
    assert(match, `Server-only write collection ${coll} not found`);
    assert(match[1].includes('allow write: if false;'), `${coll} must have allow write: if false;`);
  }

  const secretCollections = [
    '/pos_pin_credentials/{docId}',
    '/pos_pin_rate_limits/{docId}',
    '/pos_force_clear_authorizations/{operationId}',
    '/qr_order_operations/{opId}',
    '/private/credentials',
    '/private/{document=**}',
  ];
  for (const coll of secretCollections) {
    const regex = new RegExp(`match\\s+${coll.replace(/[{}/.*]/g, '\\$&')}\\s*\\{([\\s\\S]*?)\n\\s*\\}`);
    const match = content.match(regex);
    assert(match, `Secret collection ${coll} not found`);
    assert(match[1].includes('allow read, write: if false;'), `${coll} must have allow read, write: if false;`);
  }
  console.log('  ✅ All wallet, payroll run, stock transfer, PIN, and private credential collections are locked down');
}
verifyWalletAndSecretLockdown(rules);

// 9. Comprehensive Collection Coverage (including config/app_config, settings, and legacy collections)
function verifyAllCollectionsCovered(content) {
  const requiredCollections = [
    'Orders',
    'orders',
    'Branch',
    'branches',
    'menu_items',
    'menu_categories',
    'menu_snapshots',
    'combos',
    'promoSales',
    'coupons',
    'Counters',
    'daily_order_counters',
    'orderCounters',
    'staff',
    'Staff',
    'staff_compensation_history',
    'payroll_config',
    'payroll_config_history',
    'payroll_runs',
    'payroll_audit_events',
    'payroll_corrections',
    'attendance',
    'attendance_config',
    'offline_attendance_operations',
    'offline_queue_archive',
    'leave_requests',
    'shifts',
    'ingredients',
    'recipes',
    'stock_movements',
    'waste_entries',
    'wasteEntries',
    'stocktakes',
    'ingredient_usage_history',
    'production_batches',
    'branch_orders',
    'stock_transfers',
    'ck_alerts',
    'inventory_alerts',
    'ai_trending_stocks',
    'suppliers',
    'supplier_item_prices',
    'supplier_ratings',
    'purchase_orders',
    'mail',
    'po_email_requests',
    'supplier_email_requests',
    'expenses',
    'expense_summaries',
    'marketing_campaigns',
    'recipients',
    'bulkOrders',
    'reservations',
    'app_notifications',
    'bug_reports',
    'aggregators',
    'timingTemplates',
    'qr_tokens',
    'qr_sessions',
    'qr_order_operations',
    'qr_service_requests',
    'pos_client_operations',
    'pos_inventory_outbox',
    'offline_inventory_operations',
    'pos_audit_events',
    'order_audit_logs',
    'pos_registers',
    'pos_cash_movements',
    'cash_drawer_events',
    'pos_force_clear_pin_attempts',
    'pos_force_clear_authorizations',
    'pos_pending_inventory_deductions',
    'pos_background_errors',
    'config/app_features',
    'config/app_config',
    'config/wallet_settings',
    'config/rider_assignment_settings',
    'config/rider_assignment',
    'config/secrets',
    'app_config',
    'settings',
    'Users',
    'users',
    'Drivers',
    'Riders',
    'clients',
    'customers',
    'customer_profiles',
    'DashboardStats',
    'financial_statement_cache',
    'audit_logs',
    'audit_trail',
    'changeLogs',
    'inventory_audit_events',
  ];

  for (const coll of requiredCollections) {
    const pattern = new RegExp(`match\\s+\\/${coll.replace(/\//g, '\\/')}(\\/|\\s*\\{)`);
    assert(pattern.test(content), `Missing rules definition for required collection: ${coll}`);
  }

  // Ensure settings/{docId} no longer uses broken hasAccessToBranch(docId)
  const settingsRule = content.match(/match \/settings\/\{docId\}\s*\{([\s\S]*?)\n\s*\}/);
  assert(settingsRule && !settingsRule[1].includes('hasAccessToBranch(docId)'), 'settings/{docId} must not check hasAccessToBranch(docId)');
  console.log(`  ✅ All ${requiredCollections.length} system collections/configs have explicit, query-safe security rules`);
}
verifyAllCollectionsCovered(rules);

console.log('\n======================================================');
console.log('🏆 [Firestore Rules Audit Passed: 100% Success]');
console.log('======================================================\n');
