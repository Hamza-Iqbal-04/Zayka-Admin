'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  buildStaffAuthClaims,
  registerStaffClaimsFunctions,
  staffBranchIds,
} = require('./staffClaims');

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

test('staff claims normalize the role and union assigned branch fields', () => {
  const claims = buildStaffAuthClaims(
    { custom: 'keep', role: 'stale_role' },
    {
      role: 'POS User',
      branchIds: [' branch-a ', 'branch-a'],
      assignedBranchIds: ['branch-b'],
      branchId: 'branch-c',
    },
    'staff-profile-7',
  );

  assert.deepEqual(claims, {
    custom: 'keep',
    role: 'pos_user',
    roleNormalized: 'pos_user',
    staffDocId: 'staff-profile-7',
    staffCollection: 'staff',
    branchIds: ['branch-a', 'branch-b', 'branch-c'],
  });
  assert.deepEqual(staffBranchIds({ branchId: ' branch-a ' }), ['branch-a']);
  assert.deepEqual(staffBranchIds({ branchIds: [], assignedBranchIds: ['branch-b'] }), ['branch-b']);
  assert.deepEqual(
    staffBranchIds({ branchIds: ['a', 'a'], assignedBranchIds: ['b'], branchId: 'c' }),
    ['a', 'b', 'c'],
  );
});

test('syncMyStaffClaims resolves claims from the authenticated staff profile only', async () => {
  let handler;
  let writtenClaims;
  const staffProfile = {
    id: 'staff-profile-7',
    data: {
      isActive: true,
      role: 'POS User',
      branchIds: ['branch-a'],
    },
  };
  const exportsTarget = {};
  registerStaffClaimsFunctions(exportsTarget, {
    onCall: (options, callback) => {
      assert.equal(options.region, 'us-central1');
      handler = callback;
      return callback;
    },
    HttpsError: TestHttpsError,
    GCP_LOCATION: 'us-central1',
    loadCallableStaffData: async (auth) => {
      assert.equal(auth.uid, 'cashier-uid');
      assert.equal(auth.token.staffDocId, undefined);
      assert.equal(auth.token.email, 'cashier@example.com');
      return staffProfile;
    },
    admin: {
      auth: () => ({
        getUser: async (uid) => {
          assert.equal(uid, 'cashier-uid');
          return { customClaims: { tenant: 'chowking' } };
        },
        setCustomUserClaims: async (uid, claims) => {
          assert.equal(uid, 'cashier-uid');
          writtenClaims = claims;
        },
      }),
    },
  });

  assert.equal(exportsTarget.syncMyStaffClaims, handler);
  const result = await handler({
    auth: { uid: 'cashier-uid', token: { email: 'cashier@example.com' } },
    data: { role: 'super_admin', branchIds: ['*'] },
  });

  assert.deepEqual(result, {
    success: true,
    staffDocId: 'staff-profile-7',
    staffCollection: 'staff',
    role: 'pos_user',
    branchIds: ['branch-a'],
  });
  assert.deepEqual(writtenClaims, {
    tenant: 'chowking',
    staffDocId: 'staff-profile-7',
    staffCollection: 'staff',
    role: 'pos_user',
    roleNormalized: 'pos_user',
    branchIds: ['branch-a'],
  });
});

test('syncMyStaffClaims rejects unauthenticated and inactive profiles', async () => {
  let handler;
  let profile = null;
  registerStaffClaimsFunctions({}, {
    onCall: (_options, callback) => {
      handler = callback;
      return callback;
    },
    HttpsError: TestHttpsError,
    GCP_LOCATION: 'us-central1',
    loadCallableStaffData: async () => profile,
    admin: { auth: () => ({}) },
  });

  await assert.rejects(handler({}), (error) => error.code === 'unauthenticated');

  profile = { id: 'staff-profile-7', data: { isActive: false, role: 'cashier' } };
  await assert.rejects(
    handler({ auth: { uid: 'cashier-uid', token: {} } }),
    (error) => error.code === 'permission-denied',
  );
});
