'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createSaltedPinSecret } = require('./posPinAuth');
const {
  isValidForceClearPinFormat,
  staffRoleKey,
  computeLegacyForceClearPinHash,
  isManagerOrAdminStaff,
  isManagerOverrideRole,
  evaluatePersonalManagerPinMatch,
  lookupPersonalManagerPinCandidate,
  branchAssignments,
  branchNameAliases,
  canStaffAccessBranch,
  verifyForceClearCandidate,
  buildLegacySecretStripPatch,
  attemptDocId,
  isValidOperationId,
  paymentStatusFromOrderData,
  isPrepaidKitchenInFlight,
  classifyForceClearOrder,
  resolveBranchTableTarget,
} = require('./posForceClearPin');

test('isValidForceClearPinFormat accepts 4-8 digits only', () => {
  assert.equal(isValidForceClearPinFormat('1234'), true);
  assert.equal(isValidForceClearPinFormat('12345678'), true);
  assert.equal(isValidForceClearPinFormat('123'), false);
  assert.equal(isValidForceClearPinFormat('123456789'), false);
  assert.equal(isValidForceClearPinFormat('12ab'), false);
});

test('Force Clear authorization IDs are safe Firestore document keys', () => {
  assert.equal(isValidOperationId('force_clear_123'), true);
  assert.equal(isValidOperationId('a'.repeat(180)), true);
  assert.equal(isValidOperationId(''), false);
  assert.equal(isValidOperationId('bad/id'), false);
  assert.equal(isValidOperationId('x'.repeat(181)), false);
});

test('custom private scrypt PIN rejects 1234/0000 override even when default pins are passed', () => {
  const { salt, hash } = createSaltedPinSecret('7890');
  const resValid = verifyForceClearCandidate({
    pin: '7890',
    branchId: 'branch_a',
    tableId: 'T1',
    privateSecurityData: { pinSalt: salt, pinHash: hash },
    branchData: {},
  });
  assert.equal(resValid.valid, true);
  assert.equal(resValid.hasConfiguredCustomPin, true);

  for (const overridePin of ['1234', '0000']) {
    const resOverride = verifyForceClearCandidate({
      pin: overridePin,
      branchId: 'branch_a',
      tableId: 'T1',
      privateSecurityData: { pinSalt: salt, pinHash: hash },
      branchData: {},
    });
    assert.equal(resOverride.valid, false);
    assert.equal(resOverride.hasConfiguredCustomPin, true);
  }
});

test('table-level private scrypt PIN takes precedence over branch PIN', () => {
  const branchSecret = createSaltedPinSecret('4444');
  const tableSecret = createSaltedPinSecret('9999');

  const withBranchPin = verifyForceClearCandidate({
    pin: '4444',
    branchId: 'branch_a',
    tableId: 'T5',
    privateSecurityData: {
      pinSalt: branchSecret.salt,
      pinHash: branchSecret.hash,
      tablePins: {
        T5: { pinSalt: tableSecret.salt, pinHash: tableSecret.hash },
      },
    },
    branchData: {},
  });
  assert.equal(withBranchPin.valid, false);

  const withTablePin = verifyForceClearCandidate({
    pin: '9999',
    branchId: 'branch_a',
    tableId: 'T5',
    privateSecurityData: {
      pinSalt: branchSecret.salt,
      pinHash: branchSecret.hash,
      tablePins: {
        T5: { pinSalt: tableSecret.salt, pinHash: tableSecret.hash },
      },
    },
    branchData: {},
  });
  assert.equal(withTablePin.valid, true);
  assert.equal(withTablePin.matchedSource, 'private_table_scrypt');
});

test('legacy Branch hash verifies once for migration and strips public PIN fields', () => {
  const legacyHash = computeLegacyForceClearPinHash({
    branchId: 'branch_a',
    salt: 'legacy_salt',
    pin: '6543',
  });
  const branchData = {
    posForceClearPinHash: legacyHash,
    posForceClearPinSalt: 'legacy_salt',
    posForceClearPinClientManaged: true,
    managerPin: '6543',
  };

  const ok = verifyForceClearCandidate({
    pin: '6543',
    branchId: 'branch_a',
    tableId: 'T1',
    privateSecurityData: {},
    branchData,
  });
  assert.equal(ok.valid, true);
  assert.equal(ok.hasConfiguredCustomPin, true);
  assert.ok(ok.migratedFromLegacy);

  // Even for legacy custom PIN, 1234 must NOT bypass
  const bypass = verifyForceClearCandidate({
    pin: '1234',
    branchId: 'branch_a',
    tableId: 'T1',
    privateSecurityData: {},
    branchData,
  });
  assert.equal(bypass.valid, false);

  const SENTINEL_DELETE = Symbol('DELETE');
  const patch = buildLegacySecretStripPatch(
    branchData,
    { delete: () => SENTINEL_DELETE },
    ok.migratedFromLegacy
  );
  assert.equal(patch.posForceClearPinHash, SENTINEL_DELETE);
  assert.equal(patch.posForceClearPinSalt, SENTINEL_DELETE);
  assert.equal(patch.managerPin, SENTINEL_DELETE);
  assert.equal(patch.posForceClearPinClientManaged, SENTINEL_DELETE);
});

test('default 1234/0000 is allowed only when no custom PIN exists', () => {
  const unconfigured = verifyForceClearCandidate({
    pin: '1234',
    branchId: 'branch_a',
    tableId: 'T1',
    privateSecurityData: {},
    branchData: {},
  });
  assert.equal(unconfigured.valid, true);
  assert.equal(unconfigured.hasConfiguredCustomPin, false);
});

test('branch and manager authorization helpers respect scope and role', () => {
  assert.equal(
    staffRoleKey({ role: 'cashier', roleNormalized: 'branch_manager' }, {}),
    'cashier'
  );
  assert.equal(isManagerOrAdminStaff({ role: 'cashier' }, {}), false);
  assert.equal(isManagerOrAdminStaff({ role: 'branch_admin' }, {}), true);
  assert.equal(isManagerOrAdminStaff({ role: 'admin' }, {}), true);
  assert.equal(isManagerOrAdminStaff({ role: 'cashier', permissions: { pos_settings: true } }, {}), true);

  assert.equal(canStaffAccessBranch({ branchIds: ['branch_a'] }, {}, 'branch_a'), true);
  assert.equal(canStaffAccessBranch({ branchIds: ['branch_a'] }, {}, 'branch_b'), false);
  assert.deepEqual(
    branchAssignments(
      { branchIds: [], assignedBranchIds: ['branch_a'] },
      { branchIds: ['stale_branch'] }
    ),
    ['branch_a']
  );
  assert.equal(
    canStaffAccessBranch(
      { assignedBranchIds: ['west_bay'] },
      {},
      'branch_a',
      { name: 'West Bay' }
    ),
    true
  );
  assert.equal(
    canStaffAccessBranch(
      { branchIds: ['unrelated'], assignedBranchIds: ['branch_a'] },
      { branchIds: ['branch_a'] },
      'branch_a',
      { name: 'West Bay' }
    ),
    false
  );
  assert.deepEqual(branchNameAliases({ name: 'West Bay' }), [
    'West Bay',
    'west bay',
    'west_bay',
  ]);
  assert.equal(canStaffAccessBranch({ role: 'super_admin', branchIds: [] }, {}, 'branch_b'), true);
  assert.equal(canStaffAccessBranch({ role: 'admin', branchIds: [] }, {}, 'branch_b'), true);

  assert.notEqual(
    attemptDocId('branch_a', 'T1', 'uid_1'),
    attemptDocId('branch_a', 'T1', 'uid_2')
  );
});

test('classifyForceClearOrder blocks partial payments to protect register totals', () => {
  const partialOrder = {
    Order_type: 'dine_in',
    status: 'preparing',
    totalAmount: 100,
    paidAmount: 40,
    payments: [{ method: 'cash', appliedAmount: 40 }],
  };
  assert.equal(paymentStatusFromOrderData(partialOrder), 'partial');
  assert.deepEqual(classifyForceClearOrder(partialOrder, 'prompt'), {
    action: 'partial_payment_blocked',
    paidAmount: 40,
    totalAmount: 100,
  });
  assert.deepEqual(classifyForceClearOrder(partialOrder, 'complete_orders'), {
    action: 'partial_payment_blocked',
    paidAmount: 40,
    totalAmount: 100,
  });
});

test('classifyForceClearOrder prompts for prepaid in-flight kitchen orders and honors resolution', () => {
  const prepaidPreparing = {
    Order_type: 'dine_in',
    status: 'preparing',
    orderStatus: 'preparing',
    paymentStatus: 'paid',
    isPaid: true,
    totalAmount: 75,
    paidAmount: 75,
  };
  assert.equal(isPrepaidKitchenInFlight(prepaidPreparing), true);
  assert.equal(
    classifyForceClearOrder(prepaidPreparing, 'prompt').action,
    'prepaid_in_flight_prompt'
  );
  assert.equal(
    classifyForceClearOrder(prepaidPreparing, 'release_table_only').action,
    'release_table_only'
  );
  assert.equal(
    classifyForceClearOrder(prepaidPreparing, 'complete_orders').action,
    'complete_paid'
  );

  const prepaidServed = {
    ...prepaidPreparing,
    status: 'served',
    orderStatus: 'served',
  };
  assert.equal(isPrepaidKitchenInFlight(prepaidServed), false);
  assert.equal(
    classifyForceClearOrder(prepaidServed, 'prompt').action,
    'complete_paid'
  );
});

test('classifyForceClearOrder cancels unpaid orders and skips kiosk/already-cleared orders', () => {
  assert.equal(
    classifyForceClearOrder({
      Order_type: 'dine_in',
      status: 'preparing',
      paymentStatus: 'unpaid',
      totalAmount: 55,
    }).action,
    'cancel_unpaid'
  );
  assert.equal(
    classifyForceClearOrder({
      Order_type: 'dine_in',
      source: 'kiosk',
      status: 'preparing',
      paymentStatus: 'paid',
    }).action,
    'skip'
  );
  assert.equal(
    classifyForceClearOrder({
      Order_type: 'dine_in',
      status: 'preparing',
      tableForceCleared: true,
    }).action,
    'skip'
  );
});

test('resolveBranchTableTarget resolves exact key or falls back to table name/number', () => {
  const branchData = {
    Tables: {
      T_abc_123: { name: 'Table 5', tableNumber: '5', status: 'occupied' },
    },
    DineInTables: {
      T_abc_123: { name: 'Table 5', status: 'occupied' },
    },
  };
  assert.deepEqual(resolveBranchTableTarget(branchData, 'T_abc_123', ''), {
    resolvedTableId: 'T_abc_123',
    roots: ['Tables', 'DineInTables'],
  });
  assert.deepEqual(resolveBranchTableTarget(branchData, 'Table 5', ''), {
    resolvedTableId: 'T_abc_123',
    roots: ['Tables', 'DineInTables'],
  });
  assert.deepEqual(resolveBranchTableTarget(branchData, '5', ''), {
    resolvedTableId: 'T_abc_123',
    roots: ['Tables', 'DineInTables'],
  });
  assert.deepEqual(resolveBranchTableTarget(branchData, 'missing', ''), {
    resolvedTableId: 'missing',
    roots: [],
  });
});

test('isManagerOverrideRole follows industry standard (managers/supervisors yes, cashier/team_leader no unless permitted)', () => {
  assert.equal(isManagerOverrideRole({ role: 'super_admin' }), true);
  assert.equal(isManagerOverrideRole({ role: 'owner' }), true);
  assert.equal(isManagerOverrideRole({ role: 'branch_admin' }), true);
  assert.equal(isManagerOverrideRole({ role: 'manager' }), true);
  assert.equal(isManagerOverrideRole({ role: 'supervisor' }), true);
  assert.equal(isManagerOverrideRole({ role: 'store_supervisor' }), true);
  assert.equal(isManagerOverrideRole({ role: 'cashier' }), false);
  assert.equal(isManagerOverrideRole({ role: 'waiter' }), false);
  assert.equal(isManagerOverrideRole({ role: 'chef' }), false);
  assert.equal(isManagerOverrideRole({ role: 'team_leader' }), false);
  assert.equal(
    isManagerOverrideRole({ role: 'team_leader', permissions: { canApproveOverrides: true } }),
    true
  );
  assert.equal(
    isManagerOverrideRole({ role: 'team_leader', permissions: { canManageStaff: true } }),
    true
  );
});

test('evaluatePersonalManagerPinMatch approves two distinct managers and returns exact approver identity', () => {
  const mgrASecret = createSaltedPinSecret('2468');
  const mgrBSecret = createSaltedPinSecret('1357');
  const cashierSecret = createSaltedPinSecret('9876');

  const resA = evaluatePersonalManagerPinMatch({
    pin: '2468',
    branchId: 'branch_1',
    matchedCred: { id: 'mgrA@ck.com', email: 'mgrA@ck.com', uid: 'uid-a', pinSalt: mgrASecret.salt, pinHash: mgrASecret.hash },
    staffDoc: { id: 'mgrA@ck.com', data: { name: 'Alice Manager', email: 'mgrA@ck.com', uid: 'uid-a', role: 'manager', branchIds: ['branch_1'], isActive: true } },
  });
  assert.equal(resA.valid, true);
  assert.equal(resA.matchedSource, 'manager_login_pin');
  assert.equal(resA.approver.name, 'Alice Manager');
  assert.equal(resA.approver.uid, 'uid-a');
  assert.equal(resA.approver.email, 'mgra@ck.com');

  const resB = evaluatePersonalManagerPinMatch({
    pin: '1357',
    branchId: 'branch_1',
    matchedCred: { id: 'mgrB@ck.com', email: 'mgrB@ck.com', uid: 'uid-b', pinSalt: mgrBSecret.salt, pinHash: mgrBSecret.hash },
    staffDoc: { id: 'mgrB@ck.com', data: { name: 'Bob Supervisor', email: 'mgrB@ck.com', uid: 'uid-b', role: 'supervisor', branchIds: ['branch_1'], isActive: true } },
  });
  assert.equal(resB.valid, true);
  assert.equal(resB.approver.name, 'Bob Supervisor');
  assert.equal(resB.approver.uid, 'uid-b');

  // Wrong branch rejected
  const wrongBranch = evaluatePersonalManagerPinMatch({
    pin: '2468',
    branchId: 'branch_2',
    matchedCred: { id: 'mgrA@ck.com', email: 'mgrA@ck.com', uid: 'uid-a', pinSalt: mgrASecret.salt, pinHash: mgrASecret.hash },
    staffDoc: { id: 'mgrA@ck.com', data: { name: 'Alice Manager', email: 'mgrA@ck.com', uid: 'uid-a', role: 'manager', branchIds: ['branch_1'], isActive: true } },
  });
  assert.equal(wrongBranch.matched, true);
  assert.equal(wrongBranch.valid, false);
  assert.equal(wrongBranch.reason, 'wrong_branch');

  // Cashier rejected
  const cashierDenied = evaluatePersonalManagerPinMatch({
    pin: '9876',
    branchId: 'branch_1',
    matchedCred: { id: 'cash@ck.com', email: 'cash@ck.com', uid: 'uid-c', pinSalt: cashierSecret.salt, pinHash: cashierSecret.hash },
    staffDoc: { id: 'cash@ck.com', data: { name: 'Charlie Cashier', email: 'cash@ck.com', uid: 'uid-c', role: 'cashier', branchIds: ['branch_1'], isActive: true } },
  });
  assert.equal(cashierDenied.matched, true);
  assert.equal(cashierDenied.valid, false);
  assert.equal(cashierDenied.reason, 'not_branch_manager');
});

test('lookupPersonalManagerPinCandidate skips out-of-range 7-8 digit PINs cleanly', async () => {
  const res = await lookupPersonalManagerPinCandidate({
    db: { collection: () => { throw new Error('should not query'); } },
    pin: '12345678',
    branchId: 'branch_1',
    branchData: {},
  });
  assert.equal(res.matched, false);
  assert.equal(res.valid, false);
  assert.equal(res.reason, 'pin_length_out_of_range');
});
