'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  isPosRole,
  hasPosPermission,
  staffBranchIds,
  isActiveStaff,
  canManagePosOrderDelivery,
  hasAssignedBranchAccess,
} = require('./posRoleAccess');

test('POS role aliases normalize spaces, hyphens, case, and legacy role names', () => {
  for (const role of [
    'cashier',
    'pos_user',
    'POS User',
    'pos-user',
    'pos_operator',
    'POS Operator',
    'pos_cashier',
    'POS Cashier',
  ]) {
    assert.equal(isPosRole(role), true, `role=${role}`);
  }
  for (const role of ['', 'chef', 'server', 'pos manager']) {
    assert.equal(isPosRole(role), false, `role=${role}`);
  }
});

test('POS capability accepts canonical and legacy permission maps only when true', () => {
  assert.equal(hasPosPermission({ canManagePOS: true }), true);
  assert.equal(hasPosPermission({ permissions: { canManagePOS: true } }), true);
  assert.equal(hasPosPermission({ pos: true }), true);
  assert.equal(hasPosPermission({ canManagePOS: false, cashier: 1 }), false);
  assert.equal(hasPosPermission(null), false);
});

test('staff branch assignments merge current and legacy fields without duplicates', () => {
  assert.deepEqual(staffBranchIds({
    branchIds: [' b1 ', 'b2'],
    assignedBranchIds: ['b2', 'b3'],
    branchId: 'b4',
  }), ['b1', 'b2', 'b3', 'b4']);
  assert.deepEqual(staffBranchIds({ branchId: 'b1' }), ['b1']);
  assert.deepEqual(staffBranchIds({}), []);
});

test('POS order delivery access uses active status and standard POS permissions', () => {
  assert.equal(canManagePosOrderDelivery({ role: 'POS User' }), true);
  assert.equal(canManagePosOrderDelivery({ role: 'staff', permissions: { canManagePOS: true } }), true);
  assert.equal(canManagePosOrderDelivery({ role: 'staff', permissions: { canManageOrders: true } }), true);
  assert.equal(canManagePosOrderDelivery({ role: 'staff', permissions: { canViewKitchenDisplay: true } }), true);
  assert.equal(canManagePosOrderDelivery({ role: 'POS User', isActive: false }), false);
  assert.equal(canManagePosOrderDelivery({ role: 'POS User', status: 'inactive' }), false);
  assert.equal(canManagePosOrderDelivery({ role: 'POS User', status: ' INACTIVE ' }), false);
  assert.equal(canManagePosOrderDelivery({ role: 'POS User', isActive: 'false' }), false);
  assert.equal(canManagePosOrderDelivery({ role: 'chef', permissions: {} }), true);
  assert.equal(canManagePosOrderDelivery({ role: 'kitchen_staff', permissions: {} }), true);
  assert.equal(canManagePosOrderDelivery({ role: 'cleaner', permissions: {} }), false);
});

test('staff activity check accepts legacy missing flags and rejects malformed explicit flags', () => {
  assert.equal(isActiveStaff({}), true);
  assert.equal(isActiveStaff({ isActive: true }), true);
  assert.equal(isActiveStaff({ isActive: false }), false);
  assert.equal(isActiveStaff({ isActive: 'true' }), false);
  assert.equal(isActiveStaff({ status: 'inactive' }), false);
});

test('branch access rejects unknown scopes and supports legacy assignments and wildcards', () => {
  assert.equal(hasAssignedBranchAccess({ assignedBranchIds: ['b1'] }, ['b1']), true);
  assert.equal(hasAssignedBranchAccess({ branchId: 'b1' }, ['b1']), true);
  assert.equal(hasAssignedBranchAccess({ branchIds: ['b2'] }, ['b1']), false);
  assert.equal(hasAssignedBranchAccess({ branchIds: ['b1'] }, []), false);
  assert.equal(hasAssignedBranchAccess({ branchIds: ['all'] }, ['b1']), true);
  assert.equal(hasAssignedBranchAccess({ role: 'super_admin' }, ['b1']), true);
  assert.equal(hasAssignedBranchAccess({ role: 'cashier' }, ['b1']), false);
});
