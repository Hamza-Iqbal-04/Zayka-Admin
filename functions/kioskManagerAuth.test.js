'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  isValidKioskPin,
  createSaltedPinSecret,
  verifySaltedPinSecret,
  normalizeScopeDocId,
  hasBranchManagerAccess,
} = require('./kioskManagerAuth');

test('kioskManagerAuth validates 4-6 digit PINs only', () => {
  assert.equal(isValidKioskPin('1234'), true);
  assert.equal(isValidKioskPin('482910'), true);
  assert.equal(isValidKioskPin('123'), false);
  assert.equal(isValidKioskPin('1234567'), false);
  assert.equal(isValidKioskPin('12ab'), false);
});

test('kioskManagerAuth salted scrypt hash round-trip succeeds and rejects wrong PIN', () => {
  const { salt, hash } = createSaltedPinSecret('5821');
  assert.equal(verifySaltedPinSecret('5821', salt, hash), true);
  assert.equal(verifySaltedPinSecret('5822', salt, hash), false);
  assert.equal(verifySaltedPinSecret('1234', salt, hash), false);
});

test('kioskManagerAuth normalizes scope doc ids safely', () => {
  assert.equal(normalizeScopeDocId(''), 'global');
  assert.equal(normalizeScopeDocId('al_sadd-1'), 'al_sadd-1');
  assert.equal(normalizeScopeDocId('branch/with spaces'), 'branch_with_spaces');
});

test('hasBranchManagerAccess enforces branch scope and super admin access', () => {
  assert.equal(hasBranchManagerAccess({ role: 'super_admin' }, 'global'), true);
  assert.equal(hasBranchManagerAccess({ role: 'owner' }, 'global'), true);
  assert.equal(hasBranchManagerAccess({ role: 'owner', isActive: false }, 'global'), false);
  assert.equal(hasBranchManagerAccess({ role: 'branch_admin', branchIds: ['b1'], isActive: true }, 'b1'), true);
  assert.equal(hasBranchManagerAccess({ role: 'branch_admin', branchIds: ['b1'], isActive: false }, 'b1'), false);
  assert.equal(hasBranchManagerAccess({ role: 'branch_admin', branchIds: ['b1'], status: 'inactive' }, 'b1'), false);
  assert.equal(hasBranchManagerAccess({ role: 'branch_admin', branchIds: ['b1'] }, 'b2'), false);
  assert.equal(hasBranchManagerAccess({ role: 'branch_admin', branchIds: ['b1'] }, 'global'), false);
  assert.equal(hasBranchManagerAccess({ role: 'cashier', branchIds: ['b1'] }, 'b1'), false);
});
