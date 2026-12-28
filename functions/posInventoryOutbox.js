'use strict';

const {
  SERVER_FEATURE_GATES,
  normalizeServerFeatureMap,
  serverFeatureAllowsAll,
} = require('./featureGate');

const CONVERSIONS = {
  kg: { g: 1000, lb: 2.20462, oz: 35.274 },
  g: { kg: 0.001, lb: 0.00220462, oz: 0.035274 },
  lb: { kg: 0.453592, g: 453.592, oz: 16 },
  oz: { kg: 0.0283495, g: 28.3495, lb: 0.0625 },
  L: { mL: 1000, gal: 0.264172, quart: 1.05669, pint: 2.11338, cup: 4.22675, tbsp: 67.628, tsp: 202.884 },
  mL: { L: 0.001, gal: 0.000264172, quart: 0.00105669, pint: 0.00211338, cup: 1 / 236.588, tbsp: 0.067628, tsp: 0.202884 },
  cup: { mL: 236.588, L: 0.236588, gal: 1 / 16, quart: 0.25, pint: 0.5, tbsp: 16, tsp: 48 },
  tbsp: { mL: 14.7868, L: 0.0147868, gal: 1 / 256, quart: 1 / 64, pint: 1 / 32, cup: 0.0625, tsp: 3 },
  tsp: { mL: 4.92892, L: 0.00492892, gal: 1 / 768, quart: 1 / 192, pint: 1 / 96, cup: 1 / 48, tbsp: 1 / 3 },
  gal: { L: 3.78541, mL: 3785.41, quart: 4, pint: 8, cup: 16, tbsp: 256, tsp: 768 },
  quart: { L: 0.946353, mL: 946.353, gal: 0.25, pint: 2, cup: 4, tbsp: 64, tsp: 192 },
  pint: { L: 0.473176, mL: 473.176, gal: 0.125, quart: 0.5, cup: 2, tbsp: 32, tsp: 96 },
  dozen: { pieces: 12 },
  pieces: { dozen: 1 / 12 },
};

const UNIT_NORMALIZE = {
  kilogram: 'kg',
  kilograms: 'kg',
  kgs: 'kg',
  gram: 'g',
  grams: 'g',
  gm: 'g',
  gms: 'g',
  pound: 'lb',
  pounds: 'lb',
  lbs: 'lb',
  ounce: 'oz',
  ounces: 'oz',
  ozs: 'oz',
  liter: 'L',
  litre: 'L',
  liters: 'L',
  litres: 'L',
  l: 'L',
  lt: 'L',
  ltr: 'L',
  ltrs: 'L',
  milliliter: 'mL',
  millilitre: 'mL',
  milliliters: 'mL',
  millilitres: 'mL',
  ml: 'mL',
  gallon: 'gal',
  gallons: 'gal',
  quarts: 'quart',
  pints: 'pint',
  cups: 'cup',
  tablespoon: 'tbsp',
  tablespoons: 'tbsp',
  tbs: 'tbsp',
  teaspoon: 'tsp',
  teaspoons: 'tsp',
  ts: 'tsp',
  dozens: 'dozen',
  doz: 'dozen',
  dz: 'dozen',
  piece: 'pieces',
  pieces: 'pieces',
  pc: 'pieces',
  pcs: 'pieces',
  unit: 'pieces',
  units: 'pieces',
  bunch: 'bunch',
  bunches: 'bunch',
};

function normalizeUnit(unit) {
  if (!unit) return '';
  const lower = String(unit).toLowerCase().trim();
  return UNIT_NORMALIZE[lower] || lower;
}

function convertUnit(qty, fromRaw, toRaw) {
  const from = normalizeUnit(fromRaw);
  const to = normalizeUnit(toRaw);
  if (!from || !to || from === to) return qty;
  const factor = CONVERSIONS[from]?.[to];
  if (factor === undefined) return null;
  return qty * factor;
}

function safeDouble(value, fallback = 0.0) {
  let parsed = fallback;
  if (typeof value === 'number') {
    parsed = value;
  } else if (typeof value === 'string') {
    const clean = parseFloat(value.replace(/,/g, '').trim());
    if (Number.isFinite(clean)) parsed = clean;
  }
  if (!Number.isFinite(parsed) || parsed < 0) return fallback < 0 ? 0.0 : fallback;
  return parsed;
}

function safeTimestampMs(value) {
  if (!value) return null;
  if (typeof value === 'number') return value;
  if (value instanceof Date) return value.getTime();
  if (typeof value?.toMillis === 'function') return value.toMillis();
  if (typeof value === 'string') {
    const parsed = Date.parse(value);
    return Number.isNaN(parsed) ? null : parsed;
  }
  return null;
}

function findBulkOrderStockKey(menuData, branchId, bulkOrderId) {
  if (!branchId || !bulkOrderId || !menuData) return null;
  const stocksMap = menuData.branchPortionStocks;
  if (!stocksMap || typeof stocksMap !== 'object') return null;
  const branchPools = stocksMap[branchId];
  if (!branchPools || typeof branchPools !== 'object') return null;
  const bulkMap = branchPools.bulk_order;
  if (!bulkMap || typeof bulkMap !== 'object') return null;

  const cleanId = String(bulkOrderId).trim();
  const cleanLower = cleanId.toLowerCase();
  const withoutPrefix = cleanLower.startsWith('bulk_') ? cleanLower.slice(5) : cleanLower;

  if (Object.prototype.hasOwnProperty.call(bulkMap, cleanId) && safeDouble(bulkMap[cleanId]) > 0) {
    return cleanId;
  }

  let fallback = null;
  for (const [k, rawQty] of Object.entries(bulkMap)) {
    const qty = safeDouble(rawQty);
    if (qty <= 0) continue;
    const kStr = String(k).trim();
    const kLower = kStr.toLowerCase();
    const kWithout = kLower.startsWith('bulk_') ? kLower.slice(5) : kLower;
    if (kLower === cleanLower || kWithout === withoutPrefix) return kStr;
    if (withoutPrefix && (kWithout.endsWith(withoutPrefix) || withoutPrefix.endsWith(kWithout))) {
      fallback = fallback || kStr;
    }
  }
  return fallback;
}

function getBulkOrderStock(menuData, branchId, bulkOrderId) {
  const stocksMap = menuData?.branchPortionStocks;
  if (!stocksMap || typeof stocksMap !== 'object') return 0.0;
  const branchPools = stocksMap[branchId];
  if (!branchPools || typeof branchPools !== 'object') return 0.0;
  const bulkMap = branchPools.bulk_order;
  if (typeof bulkMap === 'number') return Math.max(0.0, bulkMap);
  if (!bulkMap || typeof bulkMap !== 'object') return 0.0;
  const key = findBulkOrderStockKey(menuData, branchId, bulkOrderId);
  return key ? safeDouble(bulkMap[key]) : 0.0;
}

function getSellablePosStock(menuData, branchId, nowMs = Date.now()) {
  if (!menuData || !branchId) return 0.0;
  const expiryMap = menuData.branchPortionExpiry;
  if (expiryMap && expiryMap[branchId] != null) {
    const expMs = safeTimestampMs(expiryMap[branchId]);
    if (expMs !== null && nowMs > expMs) return 0.0;
  }
  const stocksMap = menuData.branchPortionStocks;
  if (!stocksMap || typeof stocksMap !== 'object') return 0.0;
  const pool = stocksMap[branchId];
  if (typeof pool === 'number') return Math.max(0.0, pool);
  if (pool && typeof pool === 'object') {
    return safeDouble(pool.pos_sale);
  }
  return 0.0;
}

function consumeFifoBatches(existingBatches, quantity, nowMs = Date.now()) {
  const list = Array.isArray(existingBatches)
    ? existingBatches.map((b) => ({ ...(b || {}) })).filter((b) => safeDouble(b.quantity) > 0)
    : [];
  let remaining = Math.max(0.0, quantity);
  const allocations = [];
  const nextBatches = [];

  // Sort earliest expiry first; batches without usable active expiry stay after usable ones
  list.sort((a, b) => {
    const ea = safeTimestampMs(a.expiryDate) ?? Number.MAX_SAFE_INTEGER;
    const eb = safeTimestampMs(b.expiryDate) ?? Number.MAX_SAFE_INTEGER;
    return ea - eb;
  });

  for (const batch of list) {
    const qty = safeDouble(batch.quantity);
    const expMs = safeTimestampMs(batch.expiryDate);
    const status = String(batch.status || '');
    const usable = status !== 'expired' && status !== 'unknown_expiry' && expMs !== null && expMs >= nowMs;
    if (!usable || remaining <= 0) {
      nextBatches.push(batch);
      continue;
    }
    const take = Math.min(qty, remaining);
    remaining -= take;
    const left = qty - take;
    allocations.push({
      batchId: batch.batchId || '',
      quantity: take,
      expiryDate: batch.expiryDate || null,
    });
    if (left > 0.00001) {
      nextBatches.push({ ...batch, quantity: left });
    }
  }

  return {
    batches: nextBatches,
    allocations,
    appliedQuantity: Math.max(0.0, quantity - remaining),
    clamped: remaining > 0.0001,
  };
}

function restoreBatchAllocations(existingBatches, allocations, fallbackQuantity, branchId, unit, costPerUnit, orderId, nowDate) {
  const list = Array.isArray(existingBatches)
    ? existingBatches.map((b) => ({ ...(b || {}) })).filter((b) => safeDouble(b.quantity) > 0)
    : [];
  let totalAdded = 0.0;
  const restored = [];

  if (Array.isArray(allocations) && allocations.length > 0) {
    for (const alloc of allocations) {
      const q = safeDouble(alloc.quantity);
      if (q <= 0) continue;
      const existingIdx = list.findIndex((b) => alloc.batchId && b.batchId === alloc.batchId);
      if (existingIdx >= 0) {
        list[existingIdx].quantity = safeDouble(list[existingIdx].quantity) + q;
      } else {
        list.push({
          batchId: alloc.batchId || `rest_${orderId}_${list.length}`,
          branchId,
          quantity: q,
          unit,
          costPerUnit,
          expiryDate: alloc.expiryDate || null,
          receivedAt: nowDate,
          sourceType: 'order_restoration',
          sourceId: orderId,
          status: alloc.expiryDate ? 'active' : 'unknown_expiry',
        });
      }
      totalAdded += q;
      restored.push({ ...alloc, quantity: q });
    }
  } else if (fallbackQuantity > 0) {
    list.push({
      batchId: `rest_${orderId}_${list.length}`,
      branchId,
      quantity: fallbackQuantity,
      unit,
      costPerUnit,
      receivedAt: nowDate,
      sourceType: 'order_restoration',
      sourceId: orderId,
      status: 'unknown_expiry',
    });
    totalAdded = fallbackQuantity;
  }

  return {
    batches: list,
    allocations: restored,
    appliedQuantity: totalAdded,
    clamped: false,
  };
}

function safeDocIdPart(raw) {
  return String(raw || '')
    .trim()
    .replace(/[^a-zA-Z0-9_-]/g, '_')
    .slice(0, 60);
}

/**
 * Resolve fallback recipe IDs outside transaction without swallowing lookup failures.
 * Distinguishes "no active recipe exists" from "Firestore query failed" (INV-03).
 */
async function resolveFallbackRecipesSafely(db, items) {
  const recipeIdsByKey = {};
  const failedItemIds = [];

  for (const item of items) {
    if (!item || typeof item !== 'object') continue;
    const menuItemId = String(item.menuItemId || item.itemId || item.productId || '').trim();
    const embeddedRecipeId = String(item.recipeId || '').trim();
    if (menuItemId && !embeddedRecipeId && !Object.prototype.hasOwnProperty.call(recipeIdsByKey, menuItemId)) {
      try {
        const snap = await db
          .collection('recipes')
          .where('linkedMenuItemId', '==', menuItemId)
          .where('isActive', '==', true)
          .limit(1)
          .get();
        if (!snap.empty) {
          recipeIdsByKey[menuItemId] = snap.docs[0].id;
        }
      } catch (err) {
        failedItemIds.push({ menuItemId, error: err?.message || String(err) });
      }
    }

    const rawAddons = item.addons || item.addOns || item.modifiers || item.extras;
    if (Array.isArray(rawAddons)) {
      for (const rawAddon of rawAddons) {
        if (!rawAddon || typeof rawAddon !== 'object') continue;
        const addonId = String(rawAddon.id || '').trim();
        const addonRecipeId = String(rawAddon.recipeId || '').trim();
        const addonKey = `addon_${addonId}`;
        if (addonId && !addonRecipeId && !Object.prototype.hasOwnProperty.call(recipeIdsByKey, addonKey)) {
          try {
            const snap = await db
              .collection('recipes')
              .where('linkedMenuItemId', '==', addonId)
              .where('isActive', '==', true)
              .limit(1)
              .get();
            if (!snap.empty) {
              recipeIdsByKey[addonKey] = snap.docs[0].id;
            }
          } catch (err) {
            failedItemIds.push({ menuItemId: addonKey, error: err?.message || String(err) });
          }
        }
      }
    }
  }

  return { recipeIdsByKey, failedItemIds };
}

function registerPosInventoryOutboxFunctions(exportsTarget, deps) {
  const {
    onDocumentWritten,
    onSchedule,
    onCall,
    HttpsError,
    logger,
    GCP_LOCATION,
    FIRESTORE_TRIGGER_REGION,
    db,
    FieldValue,
    loadRawAppFeaturesDoc,
    loadCallableStaffData,
    normalizeStaffRole,
    normalizeIdList,
  } = deps;

  const _normalizeRole = typeof normalizeStaffRole === 'function'
    ? normalizeStaffRole
    : (r) => String(r || '').trim().toLowerCase();
  const _normalizeIds = typeof normalizeIdList === 'function'
    ? normalizeIdList
    : (v) => {
        if (!v) return [];
        const list = Array.isArray(v) ? v : [v];
        return [...new Set(list.map((x) => String(x || '').trim()).filter(Boolean))];
      };

  function hasOrderBranchAccess(staffData, orderBranchIds) {
    const role = _normalizeRole(staffData?.role || staffData?.roleNormalized || staffData?.staffType || '');
    if (['dev_admin', 'devadmin', 'super_admin', 'superadmin', 'admin'].includes(role)) return true;
    const assigned = new Set(_normalizeIds([
      ..._normalizeIds(staffData?.branchIds),
      ..._normalizeIds(staffData?.assignedBranchIds),
      ..._normalizeIds(staffData?.branchId),
      ..._normalizeIds(staffData?.branch),
    ]));
    if (assigned.has('*') || assigned.has('all')) return true;
    if (!orderBranchIds.length) return false;
    return orderBranchIds.some((bid) => assigned.has(bid));
  }

  async function checkRecipeStockControlStatus() {
    let rawFeatures = null;
    try {
      rawFeatures = await loadRawAppFeaturesDoc();
    } catch (err) {
      return { status: 'unavailable', error: err?.message || 'feature_config_error' };
    }
    if (!rawFeatures || typeof rawFeatures !== 'object') {
      return { status: 'unavailable', error: 'feature_config_missing' };
    }
    const normalized = normalizeServerFeatureMap(rawFeatures);
    const enabled = serverFeatureAllowsAll(normalized, SERVER_FEATURE_GATES.recipeStockControlAll);
    return { status: enabled ? 'enabled' : 'disabled' };
  }

  async function processSingleOutboxJob(orderId, reasonTag = 'trigger') {
    const cleanOrderId = String(orderId || '').trim();
    if (!cleanOrderId) return { status: 'ignored_empty_id' };

    const outboxRef = db.collection('pos_inventory_outbox').doc(cleanOrderId);
    const outboxSnap = await outboxRef.get();
    if (!outboxSnap.exists) return { status: 'missing_outbox' };

    const outboxData = outboxSnap.data() || {};
    const status = String(outboxData.status || 'pending');
    if (status === 'completed' || status === 'skipped_feature_disabled') {
      return { status: `already_${status}` };
    }

    const action = String(outboxData.action || 'deduct').trim().toLowerCase() === 'restore'
      ? 'restore'
      : 'deduct';
    const recordedBy = String(outboxData.recordedBy || 'pos_outbox').trim() || 'pos_outbox';
    const orderRef = db.collection('Orders').doc(cleanOrderId);

    const featureState = await checkRecipeStockControlStatus();
    if (featureState.status === 'unavailable') {
      await outboxRef.set(
        {
          status: 'retry_scheduled',
          lastError: `Feature configuration unavailable (${featureState.error})`,
          attempts: FieldValue.increment(1),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
      return { status: 'retry_scheduled', reason: 'feature_config_unavailable' };
    }
    if (featureState.status === 'disabled') {
      await outboxRef.set(
        {
          status: 'skipped_feature_disabled',
          skipReason: 'feature_disabled',
          completedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
      return { status: 'skipped_feature_disabled' };
    }

    // Pre-fetch Order & resolve fallback recipe IDs safely OUTSIDE transaction (INV-03)
    const preOrderSnap = await orderRef.get();
    if (!preOrderSnap.exists) {
      await outboxRef.set(
        {
          status: 'retry_scheduled',
          lastError: 'Order document not found yet',
          attempts: FieldValue.increment(1),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
      return { status: 'retry_scheduled', reason: 'order_missing' };
    }

    const preOrderData = preOrderSnap.data() || {};
    const rawItemsRaw = preOrderData.items || preOrderData.orderItems || [];
    const items = Array.isArray(rawItemsRaw)
      ? rawItemsRaw.filter((x) => x && typeof x === 'object')
      : [];

    const { recipeIdsByKey, failedItemIds } = await resolveFallbackRecipesSafely(db, items);
    if (failedItemIds.length > 0) {
      await orderRef.set(
        {
          inventoryDeducted: false,
          inventoryDeductionStatus: 'pending_review',
          requiresInventoryReview: true,
          unresolvedInventoryItemIds: failedItemIds.map((f) => f.menuItemId),
        },
        { merge: true }
      );
      await outboxRef.set(
        {
          status: 'retry_scheduled',
          lastError: `Recipe lookup failed for ${failedItemIds.map((f) => f.menuItemId).join(', ')}`,
          failedItemIds: failedItemIds.map((f) => f.menuItemId),
          attempts: FieldValue.increment(1),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
      return { status: 'pending_review', failedItemIds };
    }

    const movementType = action === 'restore' ? 'order_restoration' : 'order_deduction';
    const isAdjustment = action === 'deduct' && outboxData.isAdjustment === true;
    const batchKeyRaw = String(outboxData.batchKey || (isAdjustment ? `adj_${Date.now()}` : 'main')).trim();
    const batchKey = safeDocIdPart(batchKeyRaw) || 'main';
    const lineIdFilter = Array.isArray(outboxData.lineIds) && outboxData.lineIds.length > 0
      ? new Set(outboxData.lineIds.map((id) => String(id || '').trim()).filter(Boolean))
      : null;
    const opDocId = `${movementType}_${batchKey}`;

    const txOutcome = await db.runTransaction(async (tx) => {
      // ── PHASE 1: ALL READS FIRST (INV-04) ──────────────────────────────────
      const orderSnap = await tx.get(orderRef);
      if (!orderSnap.exists) return { status: 'order_missing' };
      const orderData = orderSnap.data() || {};

      if (action === 'deduct' && !isAdjustment && orderData.inventoryDeducted === true) {
        tx.set(
          outboxRef,
          {
            status: 'completed',
            completedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
            note: 'Order already marked inventoryDeducted=true',
          },
          { merge: true }
        );
        return { status: 'already_deducted' };
      }

      if (action === 'restore' && (orderData.inventoryDeducted !== true || orderData.inventoryRestored === true)) {
        tx.set(
          outboxRef,
          {
            status: 'completed',
            completedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
            note: 'Order either never deducted or already restored',
          },
          { merge: true }
        );
        return { status: 'nothing_to_restore' };
      }

      const opRef = orderRef.collection('inventoryOperations').doc(opDocId);
      const opSnap = await tx.get(opRef);
      if (opSnap.exists && opSnap.data()?.applied === true) {
        tx.set(
          orderRef,
          action === 'deduct'
            ? {
                inventoryDeducted: true,
                inventoryDeductionStatus: 'completed',
                inventoryDeductedAt: FieldValue.serverTimestamp(),
              }
            : { inventoryRestored: true },
          { merge: true }
        );
        tx.set(
          outboxRef,
          {
            status: 'completed',
            completedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        return { status: 'already_applied' };
      }

      let priorDeductionData = null;
      const mergedRestoreAllocsByIng = {};
      const mergedRestorePortions = {};
      if (action === 'restore') {
        const deductOpsSnap = await tx.get(
          orderRef.collection('inventoryOperations').where('movementType', '==', 'order_deduction')
        );
        if (deductOpsSnap && Array.isArray(deductOpsSnap.docs) && deductOpsSnap.docs.length > 0) {
          for (const d of deductOpsSnap.docs) {
            const dData = d.data() || {};
            if (dData.applied !== true) continue;
            const allocsMap = dData.batchAllocationsByIngredient || {};
            for (const [ingId, list] of Object.entries(allocsMap)) {
              if (Array.isArray(list)) {
                mergedRestoreAllocsByIng[ingId] = [...(mergedRestoreAllocsByIng[ingId] || []), ...list];
              }
            }
            const portMap = dData.portionDeductionsByMenuItem || {};
            for (const [k, v] of Object.entries(portMap)) {
              if (!v || typeof v !== 'object') continue;
              if (!mergedRestorePortions[k]) {
                mergedRestorePortions[k] = { ...v, quantity: safeDouble(v.quantity) };
              } else {
                mergedRestorePortions[k].quantity = safeDouble(mergedRestorePortions[k].quantity) + safeDouble(v.quantity);
              }
            }
          }
          priorDeductionData = {
            batchAllocationsByIngredient: mergedRestoreAllocsByIng,
            portionDeductionsByMenuItem: mergedRestorePortions,
          };
        } else {
          const deductSnap = await tx.get(
            orderRef.collection('inventoryOperations').doc('order_deduction_main')
          );
          if (deductSnap.exists) priorDeductionData = deductSnap.data() || {};
        }
      }

      const branchListRaw = Array.isArray(outboxData.branchIds) && outboxData.branchIds.length > 0
        ? outboxData.branchIds
        : (Array.isArray(orderData.branchIds) && orderData.branchIds.length > 0
            ? orderData.branchIds
            : (orderData.branchId ? [orderData.branchId] : []));
      const branchIds = [...new Set(branchListRaw.map((b) => String(b || '').trim()).filter(Boolean))];
      if (branchIds.length !== 1) {
        throw new Error(`Expected exactly 1 branchId for order ${cleanOrderId}, got ${JSON.stringify(branchIds)}`);
      }
      const targetBranch = branchIds[0];

      const allOrderItems = Array.isArray(orderData.items || orderData.orderItems)
        ? (orderData.items || orderData.orderItems).filter((x) => x && typeof x === 'object')
        : [];
      const liveItems = lineIdFilter
        ? allOrderItems.filter((x) => lineIdFilter.has(String(x.lineId || '').trim()))
        : allOrderItems;
      const bulkOrderId = orderData.bulkOrderId ? String(orderData.bulkOrderId).trim() : null;

      // Gather all menu_item IDs & recipe IDs we need to read
      const menuIdSet = new Set();
      const recipeIdSet = new Set(Object.values(recipeIdsByKey));
      for (const item of liveItems) {
        const mid = String(item.menuItemId || item.itemId || item.productId || '').trim();
        if (mid) menuIdSet.add(mid);
        const rid = String(item.recipeId || '').trim();
        if (rid) recipeIdSet.add(rid);
        const rawAddons = item.addons || item.addOns || item.modifiers || item.extras;
        if (Array.isArray(rawAddons)) {
          for (const addon of rawAddons) {
            if (!addon || typeof addon !== 'object') continue;
            const arid = String(addon.recipeId || '').trim();
            if (arid) recipeIdSet.add(arid);
          }
        }
      }

      const menuSnaps = {};
      for (const mid of menuIdSet) {
        menuSnaps[mid] = await tx.get(db.collection('menu_items').doc(mid));
        const mData = menuSnaps[mid].exists ? menuSnaps[mid].data() : null;
        if (mData?.recipeId) recipeIdSet.add(String(mData.recipeId).trim());
        // Collect any variant recipeIds
        const variants = mData?.variants || mData?.addons;
        if (Array.isArray(variants)) {
          for (const v of variants) {
            if (v?.recipeId) recipeIdSet.add(String(v.recipeId).trim());
          }
        } else if (variants && typeof variants === 'object') {
          for (const v of Object.values(variants)) {
            if (v?.recipeId) recipeIdSet.add(String(v.recipeId).trim());
          }
        }
      }

      const recipeSnaps = {};
      const ingredientIdSet = new Set();
      for (const rid of recipeIdSet) {
        if (!rid) continue;
        const rSnap = await tx.get(db.collection('recipes').doc(rid));
        recipeSnaps[rid] = rSnap;
        if (rSnap.exists) {
          const rIngs = Array.isArray(rSnap.data()?.ingredients) ? rSnap.data().ingredients : [];
          for (const ri of rIngs) {
            const ingId = String(ri?.ingredientId || '').trim();
            if (ingId) ingredientIdSet.add(ingId);
          }
        }
      }

      // Collect direct ingredient IDs from item addons or menu variants
      for (const item of liveItems) {
        const mid = String(item.menuItemId || item.itemId || item.productId || '').trim();
        const mData = menuSnaps[mid]?.exists ? menuSnaps[mid].data() : null;
        const rawAddons = item.addons || item.addOns || item.modifiers || item.extras;
        if (Array.isArray(rawAddons)) {
          for (const a of rawAddons) {
            if (!a || typeof a !== 'object') continue;
            if (a.ingredientId) ingredientIdSet.add(String(a.ingredientId).trim());
            if (Array.isArray(a.ingredients)) {
              for (const ai of a.ingredients) {
                if (ai?.ingredientId) ingredientIdSet.add(String(ai.ingredientId).trim());
              }
            }
          }
        }
        const variants = mData?.variants || mData?.addons;
        const variantList = Array.isArray(variants)
          ? variants
          : (variants && typeof variants === 'object' ? Object.values(variants) : []);
        for (const v of variantList) {
          if (!v || typeof v !== 'object') continue;
          if (v.ingredientId) ingredientIdSet.add(String(v.ingredientId).trim());
          if (Array.isArray(v.ingredients)) {
            for (const vi of v.ingredients) {
              if (vi?.ingredientId) ingredientIdSet.add(String(vi.ingredientId).trim());
            }
          }
        }
      }

      const ingredientSnaps = {};
      for (const ingId of ingredientIdSet) {
        if (!ingId) continue;
        ingredientSnaps[ingId] = await tx.get(db.collection('ingredients').doc(ingId));
      }

      // Pre-fetch available finished_dish_lots so POS portion sales stay synced with CK V2 lots
      const dishLotsByMenu = {};
      if (action === 'deduct') {
        for (const mid of menuIdSet) {
          const lotsSnap = await tx.get(
            db.collection('finished_dish_lots')
              .where('branchId', '==', targetBranch)
              .where('menuItemId', '==', mid)
              .where('state', '==', 'available')
          );
          if (lotsSnap && Array.isArray(lotsSnap.docs) && lotsSnap.docs.length > 0) {
            dishLotsByMenu[mid] = [...lotsSnap.docs].sort((a, b) => {
              const ea = safeTimestampMs(a.data()?.expiresAt) ?? Number.MAX_SAFE_INTEGER;
              const eb = safeTimestampMs(b.data()?.expiresAt) ?? Number.MAX_SAFE_INTEGER;
              return ea - eb;
            });
          }
        }
      }

      // ── PHASE 2: PURE COMPUTATION ──────────────────────────────────────────
      const direction = action === 'restore' ? 1 : -1;
      const nowMs = Date.now();
      const nowDate = new Date(nowMs);
      const runningIngredientBalances = {};
      const runningBatches = {};
      const touchedIngredientRefs = {};
      const runningPortionPools = {}; // keyed by menuItemId -> { pos_sale, bulk_order: {...} }
      const touchedMenuUpdates = {}; // keyed by menuItemId -> { ref, patch }
      const remainingDishLotQty = {}; // keyed by lotId -> { ref, qty }
      const touchedDishLotIds = new Set();
      const pendingWrites = [];
      const operationBatchAllocations = {};
      const operationPortionDeductions = {};
      // Clone restore pools so duplicate lines consume allocations/portions once instead of double-restoring.
      const remainingRestorePortions = {};
      for (const [k, v] of Object.entries(priorDeductionData?.portionDeductionsByMenuItem || {})) {
        if (v && typeof v === 'object') {
          remainingRestorePortions[k] = { ...v, quantity: safeDouble(v.quantity) };
        }
      }
      const remainingRestoreAllocsByIng = {};
      for (const [ingId, list] of Object.entries(priorDeductionData?.batchAllocationsByIngredient || {})) {
        if (Array.isArray(list)) {
          remainingRestoreAllocsByIng[ingId] = list.map((a) => ({ ...(a || {}), quantity: safeDouble(a?.quantity) }));
        }
      }

      function consumeMatchingRestoreAllocs(ingredientId, targetQty) {
        const pool = remainingRestoreAllocsByIng[ingredientId];
        if (!Array.isArray(pool) || pool.length === 0 || targetQty <= 0) return [];
        const taken = [];
        let rem = targetQty;
        for (const entry of pool) {
          if (rem <= 0.00001) break;
          const avail = safeDouble(entry.quantity);
          if (avail <= 0.00001) continue;
          const use = Math.min(avail, rem);
          entry.quantity = Math.max(0, avail - use);
          rem -= use;
          taken.push({ ...entry, quantity: use });
        }
        return taken;
      }

      function consumeDishLotsForPosSale(menuItemId, quantity) {
        const lots = dishLotsByMenu[menuItemId];
        if (!Array.isArray(lots) || lots.length === 0 || quantity <= 0) return;
        let rem = quantity;
        for (const lotSnap of lots) {
          if (rem <= 0.00001) break;
          const lData = lotSnap.data() || {};
          const expMs = safeTimestampMs(lData.expiresAt);
          if (expMs !== null && expMs <= nowMs) continue;
          if (!Object.prototype.hasOwnProperty.call(remainingDishLotQty, lotSnap.id)) {
            remainingDishLotQty[lotSnap.id] = { ref: lotSnap.ref, qty: safeDouble(lData.quantity) };
          }
          const avail = remainingDishLotQty[lotSnap.id].qty;
          if (avail <= 0.00001) continue;
          const take = Math.min(avail, rem);
          remainingDishLotQty[lotSnap.id].qty = Math.max(0, avail - take);
          touchedDishLotIds.add(lotSnap.id);
          rem -= take;
        }
      }

      function scheduleIngredientLines({
        lines,
        multiplier,
        sourceName,
        deductionReason,
        linkedRecipeId,
        itemIndex,
        menuItemId,
        addonId = null,
      }) {
        for (const ri of lines) {
          const ingredientId = String(ri?.ingredientId || '').trim();
          if (!ingredientId) continue;
          const ingSnap = ingredientSnaps[ingredientId];
          if (!ingSnap || !ingSnap.exists) continue;

          const ingData = ingSnap.data() || {};
          const recipeQty = safeDouble(ri.quantity ?? ri.ingredientQuantity ?? ri.qty);
          const recipeUnit = String(ri.unit ?? ri.ingredientUnit ?? '').trim();
          const ingUnit = String(ingData.unit || '').trim();
          let adjustedQty = recipeQty * multiplier;
          if (recipeUnit && ingUnit && recipeUnit !== ingUnit) {
            const converted = convertUnit(adjustedQty, recipeUnit, ingUnit);
            if (converted === null) continue;
            adjustedQty = converted;
          }
          const rawYield = Number(ri.yieldPercent ?? ingData.yieldPercent ?? 100);
          const effectiveYield = rawYield > 0 && rawYield <= 100 ? rawYield / 100.0 : 1.0;
          adjustedQty = adjustedQty / effectiveYield;
          if (adjustedQty <= 0) continue;

          const branchStocks = ingData.branchStocks || {};
          const before = Object.prototype.hasOwnProperty.call(runningIngredientBalances, ingredientId)
            ? runningIngredientBalances[ingredientId]
            : safeDouble(branchStocks[targetBranch]);

          let effectiveQty = adjustedQty;
          let batchAllocations = [];
          let batchWarning = '';

          if (ingData.isPerishable === true) {
            const curBatches = runningBatches[ingredientId] ||
              (Array.isArray(ingData.branchExpiryBatches?.[targetBranch])
                ? ingData.branchExpiryBatches[targetBranch]
                : []);
            const mutation = direction < 0
              ? consumeFifoBatches(curBatches, adjustedQty, nowMs)
              : restoreBatchAllocations(
                  curBatches,
                  consumeMatchingRestoreAllocs(ingredientId, adjustedQty),
                  adjustedQty,
                  targetBranch,
                  ingUnit,
                  safeDouble(ingData.costPerUnit),
                  cleanOrderId,
                  nowDate
                );
            effectiveQty = mutation.appliedQuantity;
            batchAllocations = mutation.allocations;
            runningBatches[ingredientId] = mutation.batches;
            if (mutation.clamped || effectiveQty + 0.0001 < adjustedQty) {
              batchWarning = 'Perishable deduction limited to usable unexpired batches.';
            }
            if (batchAllocations.length > 0) {
              operationBatchAllocations[ingredientId] = [
                ...(operationBatchAllocations[ingredientId] || []),
                ...batchAllocations,
              ];
            }
          }

          const signedQty = effectiveQty * direction;
          const rawAfter = before + signedQty;
          const after = direction < 0 ? Math.max(0.0, rawAfter) : rawAfter;
          const clamped = direction < 0 && (rawAfter < 0 || Boolean(batchWarning));
          runningIngredientBalances[ingredientId] = after;
          touchedIngredientRefs[ingredientId] = ingSnap.ref;

          const addonPart = safeDocIdPart(addonId || 'base');
          const opKey = `${batchKey}_${itemIndex}_${addonPart}_${safeDocIdPart(ingredientId)}`;
          const movDocId = `pos_${movementType}_${safeDocIdPart(cleanOrderId)}_${batchKey}_${itemIndex}_${addonPart}_${safeDocIdPart(ingredientId)}`;
          const usageDocId = `pos_usage_${movementType}_${safeDocIdPart(cleanOrderId)}_${batchKey}_${itemIndex}_${addonPart}_${safeDocIdPart(ingredientId)}`;

          pendingWrites.push(() => {
            tx.set(db.collection('stock_movements').doc(movDocId), {
              branchId: targetBranch,
              branchIds,
              ingredientId,
              ingredientName: String(ingData.name || ''),
              movementType,
              operationId: opKey,
              sourceType: 'order_inventory_outbox',
              sourceScreen: 'pos_outbox',
              quantity: signedQty,
              unit: ingUnit,
              balanceBefore: before,
              balanceAfter: after,
              referenceId: cleanOrderId,
              batchKey,
              itemIndex,
              menuItemId,
              ...(addonId ? { addonId } : {}),
              recipeId: linkedRecipeId || null,
              reason: deductionReason,
              ...(adjustedQty !== effectiveQty ? { requestedQuantity: adjustedQty } : {}),
              ...(batchAllocations.length > 0 ? { batchAllocations } : {}),
              ...(clamped ? { warning: batchWarning || 'Stock clamped to 0 (insufficient stock)' } : {}),
              recordedBy,
              createdAt: FieldValue.serverTimestamp(),
            });

            tx.set(db.collection('ingredient_usage_history').doc(usageDocId), {
              ingredientId,
              ingredientName: String(ingData.name || ''),
              menuItemId,
              menuItemName: sourceName,
              quantity: -signedQty,
              unit: ingUnit,
              orderId: cleanOrderId,
              branchIds,
              movementType,
              recipeId: linkedRecipeId || '',
              recordedBy,
              usedAt: FieldValue.serverTimestamp(),
            });
          });
        }
      }

      for (let itemIndex = 0; itemIndex < liveItems.length; itemIndex += 1) {
        const item = liveItems[itemIndex];
        const menuItemId = String(item.menuItemId || item.itemId || item.productId || '').trim();
        const rawQty = item.quantity === undefined || item.quantity === null || item.quantity === ''
          ? 1
          : safeDouble(item.quantity, 0);
        if (!menuItemId || rawQty <= 0) continue;
        const initialQty = rawQty;
        let remainingQty = initialQty;

        const mSnap = menuSnaps[menuItemId];
        const mData = mSnap?.exists ? mSnap.data() : null;
        const itemName = String(mData?.name || mData?.itemName || item.name || item.itemName || menuItemId);

        if (mData && direction < 0) {
          const workingMenu = runningPortionPools[menuItemId]
            ? { ...mData, branchPortionStocks: { [targetBranch]: runningPortionPools[menuItemId] } }
            : mData;
          if (!runningPortionPools[menuItemId]) {
            const origPool = mData.branchPortionStocks?.[targetBranch];
            runningPortionPools[menuItemId] =
              origPool && typeof origPool === 'object'
                ? JSON.parse(JSON.stringify(origPool))
                : (typeof origPool === 'number' ? { pos_sale: origPool } : {});
          }

          if (bulkOrderId) {
            const resolvedKey = findBulkOrderStockKey(workingMenu, targetBranch, bulkOrderId);
            const bulkStock = getBulkOrderStock(workingMenu, targetBranch, bulkOrderId);
            if (bulkStock > 0 && resolvedKey) {
              const deductPortions = Math.min(remainingQty, bulkStock);
              const nextBulk = Math.max(0.0, bulkStock - deductPortions);
              runningPortionPools[menuItemId].bulk_order = runningPortionPools[menuItemId].bulk_order || {};
              runningPortionPools[menuItemId].bulk_order[resolvedKey] = nextBulk;
              touchedMenuUpdates[menuItemId] = touchedMenuUpdates[menuItemId] || { ref: mSnap.ref, patch: {} };
              touchedMenuUpdates[menuItemId].patch[`branchPortionStocks.${targetBranch}.bulk_order.${resolvedKey}`] = nextBulk;
              operationPortionDeductions[menuItemId] = {
                quantity: (operationPortionDeductions[menuItemId]?.quantity || 0) + deductPortions,
                purpose: 'bulk_order',
                linkedBulkOrderId: resolvedKey,
              };
              const movId = `pos_${movementType}_dish_bulk_${safeDocIdPart(cleanOrderId)}_${batchKey}_${itemIndex}_${safeDocIdPart(menuItemId)}`;
              pendingWrites.push(() => {
                tx.set(db.collection('stock_movements').doc(movId), {
                  branchIds,
                  menuItemId,
                  ingredientName: itemName,
                  movementType,
                  itemType: 'dish',
                  quantity: -deductPortions,
                  unit: 'portions',
                  balanceBefore: bulkStock,
                  balanceAfter: nextBulk,
                  referenceId: cleanOrderId,
                  reason: `POS portion deduction (bulk order ${bulkOrderId})`,
                  recordedBy,
                  createdAt: FieldValue.serverTimestamp(),
                });
              });
              remainingQty -= deductPortions;
            }
          }

          if (remainingQty > 0) {
            const sellable = getSellablePosStock(workingMenu, targetBranch, nowMs);
            if (sellable > 0) {
              const deductPortions = Math.min(remainingQty, sellable);
              const nextPos = Math.max(0.0, sellable - deductPortions);
              runningPortionPools[menuItemId].pos_sale = nextPos;
              touchedMenuUpdates[menuItemId] = touchedMenuUpdates[menuItemId] || { ref: mSnap.ref, patch: {} };
              touchedMenuUpdates[menuItemId].patch[`branchPortionStocks.${targetBranch}.pos_sale`] = nextPos;
              consumeDishLotsForPosSale(menuItemId, deductPortions);
              const opKey = bulkOrderId ? `${menuItemId}_pos` : menuItemId;
              operationPortionDeductions[opKey] = {
                quantity: (operationPortionDeductions[opKey]?.quantity || 0) + deductPortions,
                purpose: 'pos_sale',
              };
              const movId = `pos_${movementType}_dish_pos_${safeDocIdPart(cleanOrderId)}_${batchKey}_${itemIndex}_${safeDocIdPart(menuItemId)}`;
              pendingWrites.push(() => {
                tx.set(db.collection('stock_movements').doc(movId), {
                  branchIds,
                  menuItemId,
                  ingredientName: itemName,
                  movementType,
                  itemType: 'dish',
                  quantity: -deductPortions,
                  unit: 'portions',
                  balanceBefore: sellable,
                  balanceAfter: nextPos,
                  referenceId: cleanOrderId,
                  reason: 'POS portion deduction',
                  recordedBy,
                  createdAt: FieldValue.serverTimestamp(),
                });
              });
              remainingQty -= deductPortions;
            }
          }
        } else if (mData && direction > 0) {
          // Restore from both primary key (menuItemId) and bulk fallback key (${menuItemId}_pos),
          // consuming from remainingRestorePortions so duplicate lines never double-restore.
          const restoreKeys = [menuItemId, `${menuItemId}_pos`];
          for (const rk of restoreKeys) {
            if (remainingQty <= 0.00001) break;
            const portionDed = remainingRestorePortions[rk];
            if (!portionDed || safeDouble(portionDed.quantity) <= 0.00001) continue;
            const restoreQty = Math.min(remainingQty, safeDouble(portionDed.quantity));
            portionDed.quantity = Math.max(0, safeDouble(portionDed.quantity) - restoreQty);
            const purpose = portionDed.purpose || 'pos_sale';
            const linkedBulk = portionDed.linkedBulkOrderId || null;
            if (!runningPortionPools[menuItemId]) {
              const origPool = mData.branchPortionStocks?.[targetBranch];
              runningPortionPools[menuItemId] =
                origPool && typeof origPool === 'object'
                  ? JSON.parse(JSON.stringify(origPool))
                  : (typeof origPool === 'number' ? { pos_sale: origPool } : {});
            }
            const fieldPath = purpose === 'bulk_order' && linkedBulk
              ? `branchPortionStocks.${targetBranch}.bulk_order.${linkedBulk}`
              : `branchPortionStocks.${targetBranch}.pos_sale`;
            let beforePortions = 0;
            if (purpose === 'bulk_order' && linkedBulk) {
              runningPortionPools[menuItemId].bulk_order = runningPortionPools[menuItemId].bulk_order || {};
              beforePortions = safeDouble(runningPortionPools[menuItemId].bulk_order[linkedBulk]);
              runningPortionPools[menuItemId].bulk_order[linkedBulk] = beforePortions + restoreQty;
            } else {
              beforePortions = safeDouble(runningPortionPools[menuItemId].pos_sale);
              runningPortionPools[menuItemId].pos_sale = beforePortions + restoreQty;
            }
            touchedMenuUpdates[menuItemId] = touchedMenuUpdates[menuItemId] || { ref: mSnap.ref, patch: {} };
            touchedMenuUpdates[menuItemId].patch[fieldPath] = beforePortions + restoreQty;
            const movId = `pos_${movementType}_dish_${safeDocIdPart(cleanOrderId)}_${itemIndex}_${safeDocIdPart(rk)}`;
            pendingWrites.push(() => {
              tx.set(db.collection('stock_movements').doc(movId), {
                branchIds,
                menuItemId,
                ingredientName: itemName,
                movementType,
                itemType: 'dish',
                quantity: restoreQty,
                unit: 'portions',
                balanceBefore: beforePortions,
                balanceAfter: beforePortions + restoreQty,
                referenceId: cleanOrderId,
                reason: 'Order cancellation dish portion restoration',
                recordedBy,
                createdAt: FieldValue.serverTimestamp(),
              });
            });
            remainingQty = Math.max(0, remainingQty - restoreQty);
          }
        }

        const recipeId = String(item.recipeId || mData?.recipeId || recipeIdsByKey[menuItemId] || '').trim();
        const rSnap = recipeId ? recipeSnaps[recipeId] : null;
        if (remainingQty > 0 && rSnap && rSnap.exists) {
          const rIngs = Array.isArray(rSnap.data()?.ingredients) ? rSnap.data().ingredients : [];
          if (rIngs.length > 0) {
            scheduleIngredientLines({
              lines: rIngs,
              multiplier: remainingQty,
              sourceName: itemName,
              deductionReason: action === 'restore' ? 'Order cancellation restoration' : 'POS order deduction',
              linkedRecipeId: rSnap.id,
              itemIndex,
              menuItemId,
            });
          }
        }

        const rawAddons = item.addons || item.addOns || item.modifiers || item.extras;
        if (Array.isArray(rawAddons)) {
          for (const rawAddon of rawAddons) {
            if (!rawAddon || typeof rawAddon !== 'object') continue;
            const addonName = String(rawAddon.name || rawAddon.title || 'Addon');
            const addonId = String(rawAddon.id || '').trim();
            const addonQtyRaw = rawAddon.count ?? rawAddon.addonCount ?? rawAddon.quantity ?? rawAddon.qty ?? rawAddon.multiplier;
            const addonQty = safeDouble(addonQtyRaw, 1.0) > 0 ? safeDouble(addonQtyRaw, 1.0) : 1.0;
            const addonMultiplier = initialQty * addonQty;

            let addonLines = [];
            let addonRecipeId = String(rawAddon.recipeId || '').trim();
            if (Array.isArray(rawAddon.ingredients)) {
              addonLines = rawAddon.ingredients;
            } else if (rawAddon.ingredientId && String(rawAddon.ingredientId).trim()) {
              addonLines = [
                {
                  ingredientId: String(rawAddon.ingredientId).trim(),
                  quantity: safeDouble(rawAddon.ingredientQuantity ?? rawAddon.quantityPerUnit ?? rawAddon.qtyPerUnit ?? rawAddon.quantity ?? rawAddon.qty, 1.0),
                  unit: String(rawAddon.ingredientUnit ?? rawAddon.unit ?? ''),
                },
              ];
            }

            if (addonLines.length === 0 && mData) {
              const variants = mData.variants || mData.addons;
              let vData = null;
              if (variants && !Array.isArray(variants) && addonId && variants[addonId]) {
                vData = variants[addonId];
              } else if (Array.isArray(variants)) {
                vData = variants.find((v) => v && ((addonId && v.id === addonId) || v.name === addonName || v.title === addonName)) || null;
              }
              if (vData && typeof vData === 'object') {
                if (Array.isArray(vData.ingredients)) {
                  addonLines = vData.ingredients;
                } else if (vData.ingredientId) {
                  addonLines = [
                    {
                      ingredientId: String(vData.ingredientId).trim(),
                      quantity: safeDouble(vData.ingredientQuantity ?? vData.quantityPerUnit ?? vData.qtyPerUnit ?? vData.quantity ?? vData.qty, 1.0),
                      unit: String(vData.ingredientUnit ?? vData.unit ?? ''),
                    },
                  ];
                }
                if (!addonRecipeId && vData.recipeId) {
                  addonRecipeId = String(vData.recipeId).trim();
                }
              }
            }

            if (!addonRecipeId && addonId && recipeIdsByKey[`addon_${addonId}`]) {
              addonRecipeId = recipeIdsByKey[`addon_${addonId}`];
            }
            if (addonRecipeId && addonLines.length === 0 && recipeSnaps[addonRecipeId]?.exists) {
              addonLines = Array.isArray(recipeSnaps[addonRecipeId].data()?.ingredients)
                ? recipeSnaps[addonRecipeId].data().ingredients
                : [];
            }

            if (addonLines.length > 0) {
              scheduleIngredientLines({
                lines: addonLines,
                multiplier: addonMultiplier,
                sourceName: `${itemName} + ${addonName}`,
                deductionReason: `${direction < 0 ? 'POS addon deduction' : 'POS addon restoration'}: ${addonName}`,
                linkedRecipeId: addonRecipeId || null,
                itemIndex,
                menuItemId,
                addonId: addonId || addonName,
              });
            }
          }
        }
      }

      // ── PHASE 3: EXECUTE ALL WRITES TOGETHER ───────────────────────────────
      // Single update per ingredient doc
      for (const [ingId, ingRef] of Object.entries(touchedIngredientRefs)) {
        const updatePatch = {
          [`branchStocks.${targetBranch}`]: runningIngredientBalances[ingId],
          updatedAt: FieldValue.serverTimestamp(),
        };
        if (Object.prototype.hasOwnProperty.call(runningBatches, ingId)) {
          updatePatch[`branchExpiryBatches.${targetBranch}`] = runningBatches[ingId];
        }
        tx.update(ingRef, updatePatch);
      }
      // Single update per menu_items doc
      for (const { ref, patch } of Object.values(touchedMenuUpdates)) {
        tx.update(ref, {
          ...patch,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      // Sync finished_dish_lots consumed by POS portion sales
      for (const lotId of touchedDishLotIds) {
        const entry = remainingDishLotQty[lotId];
        tx.update(entry.ref, {
          quantity: entry.qty,
          state: entry.qty <= 0.0001 ? 'consumed' : 'available',
          ...(entry.qty <= 0.0001 ? { consumedAt: FieldValue.serverTimestamp() } : {}),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      for (const writeFn of pendingWrites) {
        writeFn();
      }

      tx.set(opRef, {
        applied: true,
        movementType,
        batchKey,
        isAdjustment,
        itemCount: liveItems.length,
        recordedBy,
        source: reasonTag,
        createdAt: FieldValue.serverTimestamp(),
        ...(Object.keys(operationBatchAllocations).length > 0 ? { batchAllocationsByIngredient: operationBatchAllocations } : {}),
        ...(Object.keys(operationPortionDeductions).length > 0 ? { portionDeductionsByMenuItem: operationPortionDeductions } : {}),
      });

      tx.set(
        orderRef,
        action === 'deduct'
          ? {
              inventoryDeducted: true,
              inventoryDeductedAt: FieldValue.serverTimestamp(),
              inventoryDeductionStatus: 'completed',
              inventoryOutboxQueued: false,
              requiresInventoryReview: false,
              unresolvedInventoryItemIds: FieldValue.delete(),
            }
          : {
              inventoryRestored: true,
              inventoryRestoredAt: FieldValue.serverTimestamp(),
              inventoryDeductionStatus: 'restored',
            },
        { merge: true }
      );

      tx.set(
        outboxRef,
        {
          status: 'completed',
          completedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          lastError: null,
          processedBy: reasonTag,
        },
        { merge: true }
      );

      return { status: 'completed', writeCount: pendingWrites.length };
    });

    return txOutcome;
  }

  exportsTarget.onPosInventoryOutboxWritten = onDocumentWritten(
    {
      document: 'pos_inventory_outbox/{orderId}',
      region: FIRESTORE_TRIGGER_REGION,
      timeoutSeconds: 120,
      memory: '256MiB',
    },
    async (event) => {
      const after = event.data?.after;
      if (!after || !after.exists) return null;
      const data = after.data() || {};
      const status = String(data.status || 'pending');
      if (!['pending', 'retry_scheduled'].includes(status)) return null;

      try {
        return await processSingleOutboxJob(event.params.orderId, 'outbox_trigger');
      } catch (err) {
        logger.error('[PosInventoryOutbox] Trigger processing failed', {
          orderId: event.params.orderId,
          error: err?.message || err,
        });
        await after.ref.set(
          {
            status: 'retry_scheduled',
            lastError: err?.message || String(err),
            attempts: FieldValue.increment(1),
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        return null;
      }
    }
  );

  exportsTarget.sweepPosInventoryOutbox = onSchedule(
    {
      schedule: 'every 10 minutes',
      region: GCP_LOCATION,
      timeZone: 'Asia/Qatar',
      timeoutSeconds: 300,
      memory: '256MiB',
    },
    async () => {
      let processed = 0;
      let lastDoc = null;
      const pageSize = 100;
      while (processed < 1000) {
        let q = db
          .collection('pos_inventory_outbox')
          .where('status', 'in', ['pending', 'retry_scheduled'])
          .orderBy('updatedAt', 'asc')
          .limit(pageSize);
        if (lastDoc) q = q.startAfter(lastDoc);
        const snap = await q.get();
        if (snap.empty) break;

        for (const doc of snap.docs) {
          const attempts = Number(doc.data()?.attempts || 0);
          if (attempts >= 20) {
            await doc.ref.set(
              { status: 'failed', updatedAt: FieldValue.serverTimestamp() },
              { merge: true }
            );
            continue;
          }
          try {
            await processSingleOutboxJob(doc.id, 'scheduled_sweep');
            processed += 1;
          } catch (err) {
            logger.warn('[PosInventoryOutbox] Sweep item retry:', {
              orderId: doc.id,
              error: err?.message || err,
            });
            await doc.ref.set(
              {
                status: 'retry_scheduled',
                lastError: err?.message || String(err),
                attempts: FieldValue.increment(1),
                updatedAt: FieldValue.serverTimestamp(),
              },
              { merge: true }
            );
          }
        }
        lastDoc = snap.docs[snap.docs.length - 1];
        if (snap.docs.length < pageSize) break;
      }
      logger.info(`[PosInventoryOutbox] Sweep completed (${processed} job(s) checked).`);
      return null;
    }
  );

  exportsTarget.posProcessInventoryOutboxNow = onCall(
    { region: GCP_LOCATION, invoker: 'public' },
    async (request) => {
      if (!request.auth?.uid) {
        throw new HttpsError('unauthenticated', 'Authentication required.');
      }
      const orderId = String(request.data?.orderId || '').trim();
      if (!orderId) {
        throw new HttpsError('invalid-argument', 'orderId is required.');
      }
      const staff = await loadCallableStaffData(request.auth);
      if (!staff || staff.data?.isActive === false) {
        throw new HttpsError('permission-denied', 'Active staff profile required.');
      }
      const orderSnap = await db.collection('Orders').doc(orderId).get();
      if (!orderSnap.exists) {
        throw new HttpsError('not-found', 'Order not found.');
      }
      const orderData = orderSnap.data() || {};
      const orderBranchIds = _normalizeIds([
        ..._normalizeIds(orderData.branchIds),
        orderData.branchId,
      ]);
      if (!hasOrderBranchAccess(staff.data, orderBranchIds)) {
        throw new HttpsError('permission-denied', 'You can only process inventory for assigned branches.');
      }
      return processSingleOutboxJob(orderId, `callable_${staff.id || request.auth.uid}`);
    }
  );
}

module.exports = {
  convertUnit,
  normalizeUnit,
  consumeFifoBatches,
  restoreBatchAllocations,
  findBulkOrderStockKey,
  getBulkOrderStock,
  getSellablePosStock,
  resolveFallbackRecipesSafely,
  registerPosInventoryOutboxFunctions,
};
