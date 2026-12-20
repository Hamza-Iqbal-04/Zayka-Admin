'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  convertUnit,
  consumeFifoBatches,
  findBulkOrderStockKey,
  getSellablePosStock,
  resolveFallbackRecipesSafely,
  registerPosInventoryOutboxFunctions,
} = require('./posInventoryOutbox');

class FakeHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function setNested(obj, dotPath, value) {
  const parts = dotPath.split('.');
  let cur = obj;
  for (let i = 0; i < parts.length - 1; i++) {
    const k = parts[i];
    if (!cur[k] || typeof cur[k] !== 'object') cur[k] = {};
    cur = cur[k];
  }
  const leaf = parts[parts.length - 1];
  if (value && value.__type === 'delete') delete cur[leaf];
  else if (value && value.__type === 'increment') cur[leaf] = (Number(cur[leaf]) || 0) + value.by;
  else cur[leaf] = value;
}

function makeOutboxHarness(seed = {}, staffByUid = {}) {
  const store = new Map(Object.entries(seed).map(([k, v]) => [k, structuredClone(v)]));
  let seq = 0;
  function makeRef(path) {
    return {
      path,
      id: path.split('/').pop(),
      collection: (sub) => makeCol(`${path}/${sub}`),
      async get() { return makeSnap(path); },
      async set(data, opts) {
        const prev = opts?.merge && store.has(path) ? structuredClone(store.get(path)) : {};
        store.set(path, opts?.merge ? { ...prev, ...structuredClone(data) } : structuredClone(data));
      },
    };
  }
  function makeSnap(path) {
    const exists = store.has(path);
    const data = exists ? structuredClone(store.get(path)) : undefined;
    return { id: path.split('/').pop(), ref: makeRef(path), exists, data: () => data };
  }
  function makeQuery(colPath, filters = [], lim = null) {
    return {
      where: (field, op, value) => makeQuery(colPath, [...filters, { field, op, value }], lim),
      orderBy: () => makeQuery(colPath, filters, lim),
      limit: (n) => makeQuery(colPath, filters, n),
      async get() {
        const prefix = `${colPath}/`;
        const docs = [];
        for (const [docPath, data] of store.entries()) {
          if (!docPath.startsWith(prefix)) continue;
          if (docPath.slice(prefix.length).includes('/')) continue;
          const ok = filters.every(({ field, op, value }) => {
            if (op === '==') return data[field] === value;
            if (op === 'in') return Array.isArray(value) && value.includes(data[field]);
            return false;
          });
          if (ok) docs.push(makeSnap(docPath));
        }
        return { empty: docs.length === 0, docs: lim != null ? docs.slice(0, lim) : docs };
      },
    };
  }
  function makeCol(colPath) {
    return { ...makeQuery(colPath), doc: (id) => makeRef(`${colPath}/${id || `auto_${++seq}`}`) };
  }
  const db = {
    store,
    collection: (name) => makeCol(name),
    async runTransaction(fn) {
      const writes = [];
      const tx = {
        async get(target) {
          if (typeof target.where === 'function') return target.get();
          return makeSnap(target.path);
        },
        set(ref, data, opts) {
          writes.push({ op: 'set', path: ref.path, data: structuredClone(data), merge: !!opts?.merge });
        },
        update(ref, data) {
          writes.push({ op: 'update', path: ref.path, data: structuredClone(data) });
        },
      };
      const out = await fn(tx);
      for (const w of writes) {
        if (w.op === 'set') {
          const prev = w.merge && store.has(w.path) ? structuredClone(store.get(w.path)) : {};
          const merged = w.merge ? { ...prev, ...w.data } : w.data;
          for (const [k, v] of Object.entries(merged)) {
            if (v && v.__type === 'delete') delete merged[k];
          }
          store.set(w.path, merged);
        } else {
          const cur = store.has(w.path) ? structuredClone(store.get(w.path)) : {};
          for (const [k, v] of Object.entries(w.data)) setNested(cur, k, v);
          store.set(w.path, cur);
        }
      }
      return out;
    },
  };
  const exportsTarget = {};
  registerPosInventoryOutboxFunctions(exportsTarget, {
    onDocumentWritten: (_o, fn) => fn,
    onSchedule: (_o, fn) => fn,
    onCall: (_o, fn) => fn,
    HttpsError: FakeHttpsError,
    logger: { info: () => {}, warn: () => {}, error: () => {} },
    GCP_LOCATION: 'us-central1',
    FIRESTORE_TRIGGER_REGION: 'us-central1',
    db,
    FieldValue: {
      serverTimestamp: () => new Date(),
      increment: (by) => ({ __type: 'increment', by }),
      delete: () => ({ __type: 'delete' }),
    },
    loadRawAppFeaturesDoc: async () => ({
      features: {
        settings: { enabled: true, menu_management: true },
        inventory: { enabled: true, stock_management: true },
        supply_chain: { enabled: true, ingredients: true, recipes: true },
      },
    }),
    loadCallableStaffData: async (auth) => staffByUid[auth.uid] || null,
    normalizeStaffRole: (r) => String(r || '').toLowerCase(),
    normalizeIdList: (v) => (Array.isArray(v) ? v : v ? [v] : []),
  });
  return { db, exportsTarget };
}

test('resolveFallbackRecipesSafely captures lookup failures instead of returning empty success (INV-03)', async () => {
  const failingDb = {
    collection: () => ({
      where: () => ({
        where: () => ({
          limit: () => ({
            get: async () => {
              throw new Error('PERMISSION_DENIED: recipes query blocked');
            },
          }),
        }),
      }),
    }),
  };

  const res = await resolveFallbackRecipesSafely(failingDb, [
    { menuItemId: 'burger_1', quantity: 1 },
  ]);
  assert.equal(res.failedItemIds.length, 1);
  assert.equal(res.failedItemIds[0].menuItemId, 'burger_1');
  assert.match(res.failedItemIds[0].error, /PERMISSION_DENIED/);
});

test('resolveFallbackRecipesSafely returns recipeId cleanly when query succeeds', async () => {
  const okDb = {
    collection: () => ({
      where: () => ({
        where: () => ({
          limit: () => ({
            get: async () => ({
              empty: false,
              docs: [{ id: 'rec_burger_1' }],
            }),
          }),
        }),
      }),
    }),
  };

  const res = await resolveFallbackRecipesSafely(okDb, [
    { menuItemId: 'burger_1', quantity: 2 },
  ]);
  assert.equal(res.failedItemIds.length, 0);
  assert.equal(res.recipeIdsByKey.burger_1, 'rec_burger_1');
});

test('convertUnit converts weight and volume accurately and returns null on incompatible units', () => {
  assert.equal(convertUnit(500, 'g', 'kg'), 0.5);
  assert.equal(convertUnit(1, 'L', 'mL'), 1000);
  assert.equal(convertUnit(1, 'kg', 'L'), null);
});

test('consumeFifoBatches skips expired batches and deducts earliest expiry first', () => {
  const now = Date.UTC(2026, 11, 14);
  const res = consumeFifoBatches(
    [
      { batchId: 'b_expired', quantity: 5, expiryDate: new Date(now - 86400000).toISOString(), status: 'active' },
      { batchId: 'b_late', quantity: 5, expiryDate: new Date(now + 864000000).toISOString(), status: 'active' },
      { batchId: 'b_early', quantity: 2, expiryDate: new Date(now + 86400000).toISOString(), status: 'active' },
    ],
    4,
    now
  );
  assert.equal(res.appliedQuantity, 4);
  assert.equal(res.clamped, false);
  assert.deepEqual(res.allocations.map((a) => [a.batchId, a.quantity]), [
    ['b_early', 2],
    ['b_late', 2],
  ]);
});

test('portion helpers resolve bulk_order keys and expiry correctly', () => {
  const menu = {
    branchPortionStocks: {
      branch_a: {
        pos_sale: 6,
        bulk_order: { bulk_123: 4 },
      },
    },
  };
  assert.equal(findBulkOrderStockKey(menu, 'branch_a', '123'), 'bulk_123');
  assert.equal(getSellablePosStock(menu, 'branch_a', Date.now()), 6);
});

test('posProcessInventoryOutboxNow blocks cross-branch staff', async () => {
  const { exportsTarget } = makeOutboxHarness(
    {
      'Orders/o1': { branchIds: ['branch_b'], items: [] },
      'pos_inventory_outbox/o1': { action: 'deduct', status: 'pending', branchIds: ['branch_b'] },
    },
    { staff_a: { id: 'staff_a', data: { role: 'branch_manager', branchIds: ['branch_a'], isActive: true } } }
  );
  await assert.rejects(
    () => exportsTarget.posProcessInventoryOutboxNow({ auth: { uid: 'staff_a' }, data: { orderId: 'o1' } }),
    (err) => err.code === 'permission-denied'
  );
});

test('outbox deducts Round 2 adjustments, syncs finished_dish_lots, skips qty=0, and restores duplicate lines without double-restore', async () => {
  const future = new Date(Date.now() + 86400000 * 5).toISOString();
  const { db, exportsTarget } = makeOutboxHarness(
    {
      'Orders/o2': {
        branchIds: ['b1'],
        inventoryDeducted: false,
        items: [
          { lineId: 'l1', menuItemId: 'm_dish', quantity: 2, recipeId: 'r1' },
          { lineId: 'l2', menuItemId: 'm_dish', quantity: 1, recipeId: 'r1' },
          { lineId: 'l_zero', menuItemId: 'm_dish', quantity: 0, recipeId: 'r1' },
        ],
      },
      'menu_items/m_dish': {
        name: 'Chicken Bowl',
        recipeId: 'r1',
        branchPortionStocks: { b1: { pos_sale: 2 } },
      },
      'finished_dish_lots/lot1': {
        branchId: 'b1',
        menuItemId: 'm_dish',
        state: 'available',
        quantity: 2,
        expiresAt: future,
      },
      'recipes/r1': {
        ingredients: [{ ingredientId: 'ing_rice', quantity: 0.5, unit: 'kg' }],
      },
      'ingredients/ing_rice': {
        name: 'Rice',
        unit: 'kg',
        isPerishable: true,
        branchStocks: { b1: 10 },
        branchExpiryBatches: {
          b1: [{ batchId: 'b_r1', quantity: 10, expiryDate: future, status: 'active' }],
        },
      },
      'pos_inventory_outbox/o2': {
        action: 'deduct',
        status: 'pending',
        branchIds: ['b1'],
      },
    },
    { mgr: { id: 'mgr', data: { role: 'branch_manager', branchIds: ['b1'], isActive: true } } }
  );

  await exportsTarget.posProcessInventoryOutboxNow({ auth: { uid: 'mgr' }, data: { orderId: 'o2' } });
  // 2 portions from pos_sale (+ finished_dish_lots synced to consumed), 1 portion from raw rice (0.5 kg); qty=0 skipped!
  assert.equal(db.store.get('menu_items/m_dish').branchPortionStocks.b1.pos_sale, 0);
  assert.equal(db.store.get('finished_dish_lots/lot1').quantity, 0);
  assert.equal(db.store.get('finished_dish_lots/lot1').state, 'consumed');
  assert.equal(db.store.get('ingredients/ing_rice').branchStocks.b1, 9.5);

  // Append Round 2 item and trigger adjustment outbox
  const order = db.store.get('Orders/o2');
  order.items.push({ lineId: 'l3', menuItemId: 'm_dish', quantity: 2, recipeId: 'r1' });
  db.store.set('Orders/o2', order);
  db.store.set('pos_inventory_outbox/o2', {
    action: 'deduct',
    status: 'pending',
    isAdjustment: true,
    batchKey: 'addon_r2',
    lineIds: ['l3'],
    branchIds: ['b1'],
  });
  await exportsTarget.posProcessInventoryOutboxNow({ auth: { uid: 'mgr' }, data: { orderId: 'o2' } });
  assert.equal(db.store.get('ingredients/ing_rice').branchStocks.b1, 8.5);

  // Cancel & restore: should restore 2 portions + 1.5 kg rice exactly once (no double restore!)
  db.store.set('pos_inventory_outbox/o2', {
    action: 'restore',
    status: 'pending',
    batchKey: 'main',
    branchIds: ['b1'],
  });
  await exportsTarget.posProcessInventoryOutboxNow({ auth: { uid: 'mgr' }, data: { orderId: 'o2' } });
  assert.equal(db.store.get('menu_items/m_dish').branchPortionStocks.b1.pos_sale, 2);
  assert.equal(db.store.get('ingredients/ing_rice').branchStocks.b1, 10);
  const restoreUsage = [...db.store.entries()]
    .filter(([k, v]) => k.startsWith('ingredient_usage_history/') && v.movementType === 'order_restoration')
    .map(([, v]) => v);
  assert.equal(restoreUsage.every((u) => u.quantity > 0 ? false : true), true);
});
