'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { lookupCallableStaffData } = require('./staffLookup');

function createMockDb(documents = {}, queryResults = {}) {
  const lookups = [];
  const db = {
    collection(collectionName) {
      return {
        doc(id) {
          const path = `${collectionName}/${id}`;
          return {
            async get() {
              lookups.push(path);
              const data = documents[path];
              return {
                id,
                exists: data != null,
                ref: { path, parent: { id: collectionName } },
                data: () => data,
              };
            },
          };
        },
        where(field, _operator, value) {
          return {
            limit() {
              return {
                async get() {
                  const key = `${collectionName}.${field}:${value}`;
                  lookups.push(key);
                  const docs = queryResults[key] || [];
                  return {
                    docs: docs.map((entry, index) => ({
                      id: entry.id || `query-${index}`,
                      ref: { path: `${collectionName}/${entry.id || `query-${index}`}` },
                      data: () => entry.data || entry,
                    })),
                  };
                },
              };
            },
          };
        },
      };
    },
  };
  return { db, lookups };
}

test('claim sync lookup follows the app exact-key priority before field queries', async () => {
  const { db, lookups } = createMockDb({
    'staff/cashier@example.com': { role: 'cashier', isActive: true },
    'staff/cashier-uid': { role: 'manager', isActive: true },
  });

  const profile = await lookupCallableStaffData(db, {
    uid: 'cashier-uid',
    token: { email: 'cashier@example.com' },
  });

  assert.equal(profile.id, 'cashier@example.com');
  assert.equal(profile.data.role, 'cashier');
  assert.ok(lookups.indexOf('staff/cashier@example.com') < lookups.indexOf('staff/cashier-uid'));
});

test('claim sync query lookup selects the active matching profile', async () => {
  const key = 'staff.emailLowercase:cashier@example.com';
  const { db } = createMockDb({}, {
    [key]: [
      { id: 'inactive-match', data: { emailLowercase: 'cashier@example.com', isActive: false } },
      { id: 'active-match', data: { emailLowercase: 'cashier@example.com', isActive: true } },
    ],
  });

  const profile = await lookupCallableStaffData(db, {
    uid: 'cashier-uid',
    token: { email: 'cashier@example.com' },
  });

  assert.equal(profile.id, 'active-match');
  assert.equal(profile.data.isActive, true);
});

test('regular callable lookups honor the server-issued staffDocId claim first', async () => {
  const { db } = createMockDb({
    'staff/profile-7': { role: 'cashier', isActive: true },
    'staff/cashier@example.com': { role: 'manager', isActive: true },
  });

  const profile = await lookupCallableStaffData(db, {
    uid: 'cashier-uid',
    token: { email: 'cashier@example.com', staffDocId: 'profile-7' },
  });

  assert.equal(profile.id, 'profile-7');
  assert.equal(profile.data.role, 'cashier');
});
