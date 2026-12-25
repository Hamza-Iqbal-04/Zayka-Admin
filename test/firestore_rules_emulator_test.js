/**
 * test/firestore_rules_emulator_test.js
 *
 * Live Firebase Firestore Emulator integration & security verification suite.
 * Tests real get, list (unfiltered + filtered), create, update, and delete
 * requests evaluated against firestore.rules for:
 *   1. Public / Unauthenticated website users (menu, categories, combos, branches, config)
 *   2. Website / QR customers (create & read own orders; blocked from forging payments or reading staff/admin data)
 *   3. Inactive staff (self-read allowed for clean UI error; operational access blocked)
 *   4. Active staff roles (super_admin, branch_admin, cashier / POS User, chef, accountant/payroll, inventory, branch-name alias, bootstrap query before claims)
 *   5. Security invariants (no staff privilege escalation, no Order delete by non-super-admin, server-only wallets/payroll/secrets)
 *
 * Run with:
 *   firebase emulators:exec --only firestore --project qa-chowking "node test/firestore_rules_emulator_test.js"
 */

'use strict';

const assert = require('assert');
const admin = require('firebase-admin');

const PROJECT_ID = process.env.GCLOUD_PROJECT || 'qa-chowking';
const EMULATOR_HOST = process.env.FIRESTORE_EMULATOR_HOST || '127.0.0.1:8080';
const BASE_URL = `http://${EMULATOR_HOST}/v1/projects/${PROJECT_ID}/databases/(default)/documents`;

admin.initializeApp({ projectId: PROJECT_ID });
const db = admin.firestore();

function b64url(obj) {
  return Buffer.from(JSON.stringify(obj))
    .toString('base64')
    .replace(/=/g, '')
    .replace(/\+/g, '-')
    .replace(/\//g, '_');
}

function makeAuthToken({ uid, email, phone_number, claims = {} }) {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url({ alg: 'none', typ: 'JWT' });
  const payload = b64url({
    iss: `https://securetoken.google.com/${PROJECT_ID}`,
    aud: PROJECT_ID,
    auth_time: now,
    user_id: uid,
    sub: uid,
    iat: now,
    exp: now + 3600,
    ...(email ? { email, email_verified: true } : {}),
    ...(phone_number ? { phone_number } : {}),
    ...claims,
  });
  return `${header}.${payload}.`;
}

function toFirestoreValue(val) {
  if (val === null || val === undefined) return { nullValue: null };
  if (typeof val === 'boolean') return { booleanValue: val };
  if (typeof val === 'number') {
    return Number.isInteger(val) ? { integerValue: String(val) } : { doubleValue: val };
  }
  if (typeof val === 'string') return { stringValue: val };
  if (val instanceof Date) return { timestampValue: val.toISOString() };
  if (Array.isArray(val)) return { arrayValue: { values: val.map(toFirestoreValue) } };
  if (typeof val === 'object') {
    const fields = {};
    for (const [k, v] of Object.entries(val)) {
      if (v !== undefined) fields[k] = toFirestoreValue(v);
    }
    return { mapValue: { fields } };
  }
  return { stringValue: String(val) };
}

function toFirestoreDoc(obj) {
  const fields = {};
  for (const [k, v] of Object.entries(obj)) {
    if (v !== undefined) fields[k] = toFirestoreValue(v);
  }
  return { fields };
}

async function fsRequest(method, urlPath, { token = null, body = null } = {}) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE_URL}${urlPath}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch (_) {
    json = text;
  }
  return { status: res.status, ok: res.ok, data: json };
}

async function docGet(docPath, token) {
  return fsRequest('GET', `/${docPath}`, { token });
}

async function listQuery(collectionPath, token, { whereField, whereOp = 'EQUAL', whereVal, limit = 20 } = {}) {
  const parts = collectionPath.split('/');
  const collectionId = parts.pop();
  const parentSuffix = parts.length ? `/${parts.join('/')}` : '';
  const structuredQuery = {
    from: [{ collectionId }],
    limit,
  };
  if (whereField) {
    structuredQuery.where = {
      fieldFilter: {
        field: { fieldPath: whereField },
        op: whereOp,
        value: toFirestoreValue(whereVal),
      },
    };
  }
  return fsRequest('POST', `${parentSuffix}:runQuery`, {
    token,
    body: { structuredQuery },
  });
}

async function docCreate(collectionPath, docId, data, token) {
  const q = docId ? `?documentId=${encodeURIComponent(docId)}` : '';
  return fsRequest('POST', `/${collectionPath}${q}`, {
    token,
    body: toFirestoreDoc(data),
  });
}

async function docUpdate(docPath, data, token) {
  const fieldPaths = Object.keys(data).map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`).join('&');
  return fsRequest('PATCH', `/${docPath}?${fieldPaths}`, {
    token,
    body: toFirestoreDoc(data),
  });
}

async function docDelete(docPath, token) {
  return fsRequest('DELETE', `/${docPath}`, { token });
}

function assertAllowed(res, label) {
  assert(
    res.ok,
    `Expected ALLOWED for [${label}], got HTTP ${res.status}: ${JSON.stringify(res.data)}`,
  );
}

function assertDenied(res, label) {
  assert(
    res.status === 403,
    `Expected DENIED (403) for [${label}], got HTTP ${res.status}: ${JSON.stringify(res.data)}`,
  );
}

async function seedData() {
  await db.collection('Branch').doc('branch_1').set({ name: 'Main Branch', isActive: true });
  await db.collection('Branch').doc('branch_1').collection('tables').doc('t1').set({ name: 'Table 1' });
  await db.collection('Branch').doc('branch_1').collection('private').doc('pos_security').set({ hash: 'secret_hash' });

  await db.collection('menu_items').doc('dish_1').set({ name: 'Chicken Biryani', price: 25, branchIds: ['branch_1'], isActive: true });
  await db.collection('menu_categories').doc('cat_1').set({ name: 'Mains', branchIds: ['branch_1'], isActive: true });
  await db.collection('combos').doc('combo_1').set({ name: 'Family Combo', price: 60, branchIds: ['branch_1'] });
  await db.collection('promoSales').doc('promo_1').set({ title: 'Lunch Deal', branchIds: ['branch_1'] });
  await db.collection('coupons').doc('WELCOME10').set({ code: 'WELCOME10', discount: 10 });

  await db.collection('config').doc('app_features').set({ qrOrdering: true });
  await db.collection('config').doc('app_config').set({ industry: 'food', currencyCode: 'QAR' });
  await db.collection('config').doc('secrets').set({ geminiApiKey: 'demo-key' });
  await db.collection('app_config').doc('force_update').set({ buildVersion: 1 });
  await db.collection('settings').doc('expense_budgets_branch_1').set({ utilities: 1000 });
  await db.collection('settings').doc('tax_settings').set({ rate: 5 });

  await db.collection('aggregators').doc('talabat').set({ name: 'Talabat', isActive: true });
  await db.collection('aggregators').doc('talabat').collection('private').doc('credentials').set({ apiKey: 'top-secret' });

  // Staff profiles
  await db.collection('staff').doc('super@test.com').set({
    email: 'super@test.com',
    role: 'super_admin',
    branchIds: ['*'],
    isActive: true,
    permissions: {},
  });
  await db.collection('staff').doc('branch_admin@test.com').set({
    email: 'branch_admin@test.com',
    role: 'branch_admin',
    branchIds: ['branch_1'],
    isActive: true,
    permissions: {},
  });
  await db.collection('staff').doc('cashier@test.com').set({
    email: 'cashier@test.com',
    role: 'POS User',
    branchIds: ['Main Branch'], // legacy branch name alias!
    isActive: true,
    permissions: {},
  });
  await db.collection('staff').doc('chef@test.com').set({
    email: 'chef@test.com',
    role: 'chef',
    branchIds: ['branch_1'],
    isActive: true,
    permissions: { canViewKitchenDisplay: true },
  });
  await db.collection('staff').doc('accountant@test.com').set({
    email: 'accountant@test.com',
    role: 'accountant',
    branchIds: ['branch_1'],
    isActive: true,
    permissions: { canManageExpenses: true, canManagePayroll: true, canViewAnalytics: true },
  });
  await db.collection('staff').doc('inactive@test.com').set({
    email: 'inactive@test.com',
    role: 'cashier',
    branchIds: ['branch_1'],
    isActive: false,
    permissions: { canManagePOS: true },
  });
  await db.collection('staff').doc('legacy_doc_id_xyz').set({
    email: 'bootstrap@test.com',
    emailLowercase: 'bootstrap@test.com',
    role: 'cashier',
    branchIds: ['branch_1'],
    isActive: true,
    permissions: { canManagePOS: true },
  });

  // Operational docs
  await db.collection('Orders').doc('ord_1').set({
    branchId: 'branch_1',
    branchIds: ['branch_1'],
    status: 'pending',
    totalAmount: 50,
    customerUid: 'cust_1',
    userId: 'cust_1',
  });
  await db.collection('Orders').doc('ord_other').set({
    branchId: 'branch_1',
    branchIds: ['branch_1'],
    status: 'pending',
    totalAmount: 40,
    customerUid: 'cust_2',
    userId: 'cust_2',
  });
  await db.collection('expenses').doc('exp_1').set({ branchIds: ['branch_1'], amount: 100 });
  await db.collection('ingredients').doc('ing_1').set({ name: 'Rice', branchIds: ['branch_1'], isActive: true });
  await db.collection('attendance').doc('att_1').set({ staffId: 'cashier@test.com', branchIds: ['branch_1'], date: '2026-12-18' });
  await db.collection('pos_registers').doc('reg_1').set({ branchId: 'branch_1', branchIds: ['branch_1'], openedBy: 'cashier@test.com' });
  await db.collection('pos_cash_movements').doc('mov_1').set({ branchId: 'branch_1', registerSessionId: 'reg_1', type: 'paid_in', amount: 50 });
  await db.collection('qr_service_requests').doc('req_1').set({ branchIds: ['branch_1'], status: 'pending', sessionId: 'sess_1' });
  await db.collection('stock_transfers').doc('tr_1').set({ sourceBranchId: 'branch_1', destinationBranchId: 'branch_2', status: 'pending' });
  await db.collection('payroll_runs').doc('pr_1').set({ branchIds: ['branch_1'], total: 5000 });
  await db.collection('wallet_accounts').doc('w_1').set({ linkedUid: 'cust_1', balance: 100 });
  await db.collection('Riders').doc('rider_1').set({ name: 'Rider One', assignedBranch: 'branch_1' });
  await db.collection('orders').doc('legacy_ord_1').set({ totalAmount: 20 });
}

async function runTests() {
  console.log('🚀 [Firestore Emulator Tests] Seeding test database...');
  await seedData();

  const superToken = makeAuthToken({
    uid: 'uid_super',
    email: 'super@test.com',
    claims: { staffDocId: 'super@test.com', staffCollection: 'staff', role: 'super_admin' },
  });
  const branchAdminToken = makeAuthToken({
    uid: 'uid_ba',
    email: 'branch_admin@test.com',
    claims: { staffDocId: 'branch_admin@test.com', staffCollection: 'staff', role: 'branch_admin' },
  });
  const cashierToken = makeAuthToken({
    uid: 'uid_cashier',
    email: 'cashier@test.com',
    claims: { staffDocId: 'cashier@test.com', staffCollection: 'staff', role: 'cashier' },
  });
  const chefToken = makeAuthToken({
    uid: 'uid_chef',
    email: 'chef@test.com',
    claims: { staffDocId: 'chef@test.com', staffCollection: 'staff', role: 'chef' },
  });
  const accountantToken = makeAuthToken({
    uid: 'uid_acc',
    email: 'accountant@test.com',
    claims: { staffDocId: 'accountant@test.com', staffCollection: 'staff', role: 'accountant' },
  });
  const inactiveToken = makeAuthToken({
    uid: 'uid_inactive',
    email: 'inactive@test.com',
    claims: { staffDocId: 'inactive@test.com', staffCollection: 'staff', role: 'cashier' },
  });
  const bootstrapStaffToken = makeAuthToken({
    uid: 'uid_boot',
    email: 'bootstrap@test.com',
  });
  const websiteCustomerToken = makeAuthToken({
    uid: 'cust_1',
    // No Users/cust_1 doc, simulating anonymous or newly signed-in website customer!
  });

  // ── 1. PUBLIC / UNAUTHENTICATED STOREFRONT & WEBSITE MENU ─────────────────
  console.log('1️⃣ Testing public / unauthenticated storefront reads...');
  for (const coll of ['menu_items', 'menu_categories', 'combos', 'promoSales', 'Branch']) {
    assertAllowed(await listQuery(coll, null), `public list ${coll}`);
  }
  assertDenied(await listQuery('coupons', null), 'public denied list coupons');
  assertAllowed(await docGet('Branch/branch_1/tables/t1', null), 'public get Branch table');
  assertAllowed(await docGet('config/app_features', null), 'public get config/app_features');
  assertAllowed(await docGet('config/app_config', null), 'public get config/app_config');
  assertAllowed(await docGet('app_config/force_update', null), 'public get app_config/force_update');

  // Public must NOT read internal/private docs
  assertDenied(await docGet('staff/cashier@test.com', null), 'public denied staff');
  assertDenied(await docGet('Orders/ord_1', null), 'public denied Orders');
  assertDenied(await docGet('expenses/exp_1', null), 'public denied expenses');
  assertDenied(await docGet('wallet_accounts/w_1', null), 'public denied wallet_accounts');
  assertDenied(await docGet('Branch/branch_1/private/pos_security', null), 'public denied Branch private');
  assertDenied(await docGet('aggregators/talabat/private/credentials', null), 'public denied aggregator credentials');

  // ── 2. WEBSITE / QR CUSTOMER ORDERING ─────────────────────────────────────
  console.log('2️⃣ Testing website & QR customer order flows...');
  assertAllowed(
    await docCreate('Orders', 'web_ord_1', {
      userId: 'cust_1',
      customerUid: 'cust_1',
      source: 'website',
      branchId: 'branch_1',
      branchIds: ['branch_1'],
      status: 'pending',
      totalAmount: 35,
    }, websiteCustomerToken),
    'website customer creates unpaid order without Users/{uid} doc',
  );
  assertAllowed(
    await listQuery('Orders', websiteCustomerToken, { whereField: 'customerUid', whereVal: 'cust_1' }),
    'website customer lists own orders',
  );
  assertDenied(
    await docCreate('Orders', 'web_forged_paid', {
      userId: 'cust_1',
      customerUid: 'cust_1',
      source: 'website',
      branchId: 'branch_1',
      branchIds: ['branch_1'],
      status: 'paid',
      isPaid: true,
      paymentStatus: 'paid',
      totalAmount: 35,
    }, websiteCustomerToken),
    'website customer blocked from forging paid order',
  );
  assertDenied(await docGet('Orders/ord_other', websiteCustomerToken), 'customer blocked from reading another customer order');
  assertDenied(await docGet('staff/cashier@test.com', websiteCustomerToken), 'customer blocked from reading staff');

  // ── 3. INACTIVE STAFF LOCKDOWN ────────────────────────────────────────────
  console.log('3️⃣ Testing deactivated staff isolation...');
  assertAllowed(await docGet('staff/inactive@test.com', inactiveToken), 'inactive staff can read own profile for clean UI message');
  assertDenied(await listQuery('Orders', inactiveToken), 'inactive staff denied Orders list');
  assertDenied(await listQuery('ingredients', inactiveToken), 'inactive staff denied ingredients list');
  assertDenied(await docCreate('Orders', 'inactive_ord', { branchIds: ['branch_1'], totalAmount: 10 }, inactiveToken), 'inactive staff denied Orders create');

  // ── 4. LOGIN BOOTSTRAP & ALL ACTIVE STAFF ROLES (ZERO PERMISSION DENIED) ──
  console.log('4️⃣ Testing login bootstrap & active staff roles across system queries...');
  assertAllowed(
    await listQuery('staff', bootstrapStaffToken, { whereField: 'email', whereVal: 'bootstrap@test.com' }),
    'staff bootstrap query by email before claims sync',
  );

  // Startup & operational queries for Cashier (with legacy branch name alias!), Chef, Branch Admin, Accountant, Super Admin
  for (const [roleName, token] of [
    ['super_admin', superToken],
    ['branch_admin', branchAdminToken],
    ['cashier (POS User)', cashierToken],
    ['chef', chefToken],
    ['accountant', accountantToken],
  ]) {
    assertAllowed(await docGet('config/app_config', token), `${roleName} get config/app_config`);
    assertAllowed(await docGet('config/app_features', token), `${roleName} get config/app_features`);
    assertAllowed(await docGet('config/secrets', token), `${roleName} get config/secrets`);
    assertAllowed(await docGet('settings/expense_budgets_branch_1', token), `${roleName} get settings`);
    assertAllowed(await listQuery('staff', token), `${roleName} unfiltered list staff`);
    assertAllowed(await listQuery('Orders', token), `${roleName} unfiltered list Orders`);
    assertAllowed(await listQuery('Orders', token, { whereField: 'branchIds', whereOp: 'ARRAY_CONTAINS', whereVal: 'branch_1' }), `${roleName} branch-filtered list Orders`);
    assertAllowed(await listQuery('ingredients', token), `${roleName} unfiltered list ingredients`);
    assertAllowed(await listQuery('expenses', token), `${roleName} unfiltered list expenses`);
    assertAllowed(await listQuery('attendance', token), `${roleName} unfiltered list attendance`);
    assertAllowed(await listQuery('pos_registers', token), `${roleName} list pos_registers`);
    assertAllowed(await listQuery('pos_cash_movements', token), `${roleName} list pos_cash_movements`);
    assertAllowed(await listQuery('qr_service_requests', token), `${roleName} list qr_service_requests`);
    assertAllowed(await listQuery('stock_transfers', token), `${roleName} list stock_transfers`);
    assertAllowed(await listQuery('Riders', token), `${roleName} list Riders`);
    assertAllowed(await listQuery('orders', token), `${roleName} list legacy orders`);
  }

  // Operational writes per role
  assertAllowed(
    await docCreate('Orders', 'pos_ord_1', {
      branchId: 'branch_1',
      branchIds: ['branch_1'],
      posOrder: true,
      source: 'pos',
      status: 'paid',
      isPaid: true,
      paymentStatus: 'paid',
      paymentMethod: 'cash',
      paidAmount: 25,
      totalAmount: 25,
    }, cashierToken),
    'cashier creates POS paid order directly without brittle op-token lock',
  );
  assertAllowed(
    await docUpdate('Orders/pos_ord_1', { status: 'preparing' }, chefToken),
    'chef updates order status to preparing',
  );
  assertAllowed(
    await docCreate('pos_registers', 'reg_2', { branchId: 'branch_1', branchIds: ['branch_1'], openingBalance: 100 }, cashierToken),
    'cashier opens POS register',
  );
  assertAllowed(
    await docCreate('pos_cash_movements', 'mov_2', { branchId: 'branch_1', registerSessionId: 'reg_2', type: 'cash_drop', amount: 20 }, cashierToken),
    'cashier records cash drop',
  );
  assertAllowed(
    await docUpdate('Branch/branch_1', { Tables: { t1: { status: 'occupied' } } }, cashierToken),
    'cashier updates Branch table state',
  );
  assertAllowed(
    await docUpdate('settings/expense_budgets_branch_1', { utilities: 1500 }, accountantToken),
    'accountant updates settings/expense_budgets_branch_1',
  );
  assertAllowed(
    await docCreate('settings', 'expense_budgets_branch_2', { utilities: 2000 }, accountantToken),
    'accountant creates new settings/expense_budgets_branch_2',
  );
  assertAllowed(
    await docCreate('settings', 'rider_assignment_branch_1', { autoAssign: true }, branchAdminToken),
    'branch_admin writes settings/rider_assignment_branch_1',
  );
  assertAllowed(
    await docCreate('config', 'rider_assignment_settings', { radiusKm: 10 }, branchAdminToken),
    'branch_admin writes config/rider_assignment_settings',
  );
  assertAllowed(
    await docUpdate('config/app_config', { currencyCode: 'QAR' }, branchAdminToken),
    'branch_admin updates config/app_config',
  );
  assertAllowed(
    await docCreate('expenses', 'exp_2', { branchIds: ['branch_1'], amount: 45 }, accountantToken),
    'accountant creates expense',
  );
  assertAllowed(
    await docUpdate('expenses/exp_1', { amount: 120 }, accountantToken),
    'accountant updates expense',
  );
  assertAllowed(
    await docCreate('menu_items', 'dish_2', { name: 'Shawarma', price: 15, branchIds: ['branch_1'] }, branchAdminToken),
    'branch_admin creates menu_item',
  );
  assertAllowed(
    await docCreate('menu_categories', 'cat_2', { name: 'Wraps', branchIds: ['branch_1'] }, branchAdminToken),
    'branch_admin creates menu_category',
  );
  assertAllowed(
    await docCreate('coupons', 'SAVE20', { code: 'SAVE20', type: 'percentage', value: 20, branchIds: ['branch_1'] }, branchAdminToken),
    'branch_admin creates branch-scoped coupon',
  );
  assertDenied(
    await docCreate('coupons', 'GLOBAL20', { code: 'GLOBAL20', type: 'percentage', value: 20, branchIds: [] }, branchAdminToken),
    'branch_admin denied creating global coupon without branchIds',
  );
  assertAllowed(
    await docCreate('ingredients', 'ing_2', { name: 'Chicken', branchIds: ['branch_1'] }, branchAdminToken),
    'branch_admin creates ingredient',
  );
  assertAllowed(
    await docCreate('waste_entries', 'w_entry_1', { branchIds: ['branch_1'], quantity: 2 }, branchAdminToken),
    'branch_admin creates waste entry',
  );
  assertAllowed(
    await docCreate('stocktakes', 'st_1', { branchIds: ['branch_1'], status: 'draft' }, branchAdminToken),
    'branch_admin creates stocktake',
  );
  assertAllowed(
    await docCreate('attendance', 'att_2', { staffId: 'cashier@test.com', branchIds: ['branch_1'], date: '2026-12-18' }, cashierToken),
    'cashier creates own attendance record',
  );
  assertAllowed(
    await docCreate('leave_requests', 'lr_1', { staffId: 'cashier@test.com', status: 'pending' }, cashierToken),
    'cashier submits own pending leave request',
  );
  assertAllowed(
    await docCreate('shifts', 'sh_1', { staffId: 'cashier@test.com', branchIds: ['branch_1'] }, branchAdminToken),
    'branch_admin creates shift',
  );
  assertAllowed(
    await docCreate('Riders', 'rider_2', { name: 'Rider Two', assignedBranch: 'branch_1' }, branchAdminToken),
    'branch_admin creates Rider',
  );
  assertAllowed(
    await docCreate('qr_tokens', 'tok_1', { branchId: 'branch_1', branchIds: ['branch_1'], tableId: 't1' }, cashierToken),
    'cashier creates qr_token',
  );
  assertAllowed(
    await docCreate('Branch/branch_1/reservations', 'res_1', { branchIds: ['branch_1'], tableId: 't1', status: 'upcoming', partySize: 4 }, cashierToken),
    'cashier creates Branch reservation',
  );
  assertAllowed(
    await docCreate('staff', 'new_cashier@test.com', { email: 'new_cashier@test.com', role: 'cashier', branchIds: ['branch_1'], isActive: true }, branchAdminToken),
    'branch_admin creates cashier staff record',
  );
  assertAllowed(
    await listQuery('payroll_runs', accountantToken),
    'accountant lists payroll_runs',
  );
  assertAllowed(
    await docUpdate('staff/cashier@test.com', { hasAcceptedTerms: true }, cashierToken),
    'cashier self-accepts Terms & Conditions',
  );

  // ── 5. SECURITY INVARIANTS (ANTI-ESCALATION & SERVER LEDGERS) ─────────────
  console.log('5️⃣ Verifying security boundaries & anti-escalation guards...');
  assertDenied(
    await docUpdate('staff/cashier@test.com', { role: 'super_admin' }, cashierToken),
    'cashier blocked from escalating own staff role',
  );
  assertDenied(
    await docUpdate('staff/cashier@test.com', { permissions: { canManagePayroll: true } }, cashierToken),
    'cashier blocked from escalating own permissions',
  );
  assertDenied(
    await docDelete('Orders/pos_ord_1', cashierToken),
    'cashier blocked from deleting Orders',
  );
  assertDenied(
    await docDelete('Orders/pos_ord_1', branchAdminToken),
    'branch_admin blocked from deleting Orders',
  );
  assertDenied(
    await docUpdate('wallet_accounts/w_1', { balance: 999999 }, superToken),
    'even super_admin blocked from client wallet mutation',
  );
  assertDenied(
    await docUpdate('payroll_runs/pr_1', { total: 999999 }, superToken),
    'even super_admin blocked from client payroll_runs mutation',
  );
  assertDenied(
    await docGet('Branch/branch_1/private/pos_security', superToken),
    'even super_admin blocked from Branch private secrets',
  );
  assertDenied(
    await docGet('aggregators/talabat/private/credentials', superToken),
    'even super_admin blocked from aggregator private credentials',
  );
  assertDenied(
    await docUpdate('config/app_features', { qrOrdering: false }, branchAdminToken),
    'branch_admin blocked from mutating config/app_features',
  );
  assertDenied(
    await docUpdate('Branch/branch_1', { managerPin: '1234' }, branchAdminToken),
    'branch_admin blocked from writing legacy managerPin secret to Branch',
  );

  console.log('\n======================================================');
  console.log('🎉 [Firestore Emulator Rules Suite Passed: All Scenarios Verified!]');
  console.log('======================================================\n');
}

runTests().catch((err) => {
  console.error('❌ Emulator test failed:', err);
  process.exit(1);
});
