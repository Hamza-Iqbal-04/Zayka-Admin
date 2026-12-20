'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createSaltedPinSecret } = require('./posPinAuth');
const {
  isValidForceClearPinFormat,
  staffRoleKey,
  computeLegacyForceClearPinHash,
  isManagerOrAdminStaff,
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
