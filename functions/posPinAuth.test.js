'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  isValidPosPin,
  isValidEmail,
  classifyPinAuthError,
  computePinLookup,
  createSaltedPinSecret,
  verifySaltedPinSecret,
  canManageTargetStaff,
} = require('./posPinAuth');

test('isValidPosPin accepts 4-6 digits only', () => {
  assert.equal(isValidPosPin('1234'), true);
  assert.equal(isValidPosPin('019283'), true);
  assert.equal(isValidPosPin('123'), false);
  assert.equal(isValidPosPin('1234567'), false);
  assert.equal(isValidPosPin('12a4'), false);
  assert.equal(isValidPosPin(''), false);
  assert.equal(isValidPosPin(null), false);
});

test('PIN lookup & scrypt salted secret verify roundtrip', () => {
  const { salt, hash } = createSaltedPinSecret('4829');
  assert.equal(verifySaltedPinSecret('4829', salt, hash), true);
  assert.equal(verifySaltedPinSecret('4820', salt, hash), false);
  assert.equal(computePinLookup('4829'), computePinLookup('4829'));
  assert.notEqual(computePinLookup('4829'), computePinLookup('4820'));
});

test('canManageTargetStaff enforces self, branch scope, and super_admin boundary', () => {
  assert.equal(
    canManageTargetStaff({
      callerEmail: 'cashier1@chowking.qa',
      callerData: { role: 'cashier', isActive: true, branchIds: ['b1'] },
      targetId: 'cashier1@chowking.qa',
      targetData: { role: 'cashier', branchIds: ['b1'] },
    }),
    true
  );

  assert.equal(
    canManageTargetStaff({
      callerEmail: 'cashier1@chowking.qa',
      callerData: { role: 'cashier', isActive: true, branchIds: ['b1'] },
      targetId: 'UidMixedCase123',
      targetData: { email: 'cashier1@chowking.qa', role: 'cashier', branchIds: ['b1'] },
    }),
    true
  );

  assert.equal(
    canManageTargetStaff({
      callerEmail: 'cashier1@chowking.qa',
      callerData: { role: 'cashier', isActive: true, branchIds: ['b1'] },
      targetId: 'cashier2@chowking.qa',
      targetData: { role: 'cashier', branchIds: ['b1'] },
    }),
    false
  );

  assert.equal(
    canManageTargetStaff({
      callerEmail: 'manager@chowking.qa',
      callerData: { role: 'branch_admin', isActive: true, branchIds: ['b1'] },
      targetId: 'cashier2@chowking.qa',
      targetData: { role: 'cashier', branchIds: ['b1'] },
    }),
    true
  );

  // Branch admin cannot modify another branch or super_admin
  assert.equal(
    canManageTargetStaff({
      callerEmail: 'manager@chowking.qa',
      callerData: { role: 'branch_admin', isActive: true, branchIds: ['b1'] },
      targetId: 'owner@chowking.qa',
      targetData: { role: 'super_admin', branchIds: ['b1'] },
    }),
    false
  );
  assert.equal(
    canManageTargetStaff({
      callerEmail: 'manager@chowking.qa',
      callerData: { role: 'branch_admin', isActive: true, branchIds: ['b1'] },
      targetId: 'other@chowking.qa',
      targetData: { role: 'cashier', branchIds: ['b2'] },
    }),
    false
  );
});

test('isValidEmail and classifyPinAuthError map IAM signBlob and transient errors cleanly', () => {
  assert.equal(isValidEmail('cashier@chowking.qa'), true);
  assert.equal(isValidEmail('not-an-email'), false);
  assert.equal(isValidEmail(''), false);

  const signBlobErr = classifyPinAuthError(
    new Error("Permission 'iam.serviceAccounts.signBlob' denied on resource")
  );
  assert.equal(signBlobErr.code, 'failed-precondition');
  assert.equal(signBlobErr.reason, 'custom_token_signing_failed');
  assert.doesNotMatch(signBlobErr.message, /^internal$/i);

  const transientErr = classifyPinAuthError({ code: 'unavailable', message: 'Backend timeout' });
  assert.equal(transientErr.code, 'unavailable');
  assert.equal(transientErr.reason, 'transient_backend_error');

  const unknownErr = classifyPinAuthError(new Error('boom'));
  assert.equal(unknownErr.code, 'internal');
  assert.equal(unknownErr.reason, 'unexpected_pin_error');
  assert.doesNotMatch(unknownErr.message, /^internal$/i);
});
