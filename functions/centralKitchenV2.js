"use strict";

/**
 * Central kitchen / bulk-order V2.
 *
 * This module deliberately owns the state-changing parts of a linked finished
 * dish transfer.  Client code may display or queue a command, but it must not
 * retry inventory writes locally.  All commands are idempotent through the
 * `inventory_operations` collection.
 */

const COLLECTIONS = Object.freeze({
    branches: "Branch",
    bulkOrders: "bulkOrders",
    menuItems: "menu_items",
    ingredients: "ingredients",
    transfers: "stock_transfers",
    lots: "finished_dish_lots",
    allocations: "bulk_order_allocations",
    movements: "stock_movements",
    operations: "inventory_operations",
    orders: "Orders",
    waste: "waste_entries",
});

const EPSILON = 0.0001;
const MAX_TRANSACTION_WRITES = 360;
const ACTIVE_BULK_STATUS = new Set(["confirmed"]);
const TERMINAL_LOT_STATES = new Set(["consumed", "wasted", "depleted"]);

function clean(value, max = 240) {
    return String(value ?? "")
        .replace(/[\u0000-\u001F\u007F]/g, " ")
        .replace(/\s+/g, " ")
        .trim()
        .slice(0, max);
}

function cleanId(value, fallback = "item") {
    const id = clean(value, 180)
        .replace(/[^A-Za-z0-9_.-]/g, "_")
        .replace(/_+/g, "_")
        .replace(/^_+|_+$/g, "");
    return id || fallback;
}

function asMap(value) {
    return value && typeof value === "object" && !Array.isArray(value) ? value : {};
}

function asList(value) {
    return Array.isArray(value) ? value : [];
}

function qty(value) {
    const parsed = typeof value === "number" ? value : Number.parseFloat(String(value ?? "").replace(/,/g, ""));
    return Number.isFinite(parsed) ? Math.max(0, parsed) : 0;
}

function fixed(value, places = 4) {
    const multiplier = 10 ** places;
    return Math.round(qty(value) * multiplier) / multiplier;
}

function dateOf(value) {
    if (!value) return null;
    if (value instanceof Date) return value;
    if (typeof value.toDate === "function") return value.toDate();
    const parsed = new Date(value);
    return Number.isNaN(parsed.getTime()) ? null : parsed;
}

function isExpired(value, now = new Date()) {
    const date = dateOf(value);
    return !!date && date.getTime() <= now.getTime();
}

function path(branchId, purpose, orderId = "") {
    const base = `branchPortionStocks.${branchId}.${purpose}`;
    return orderId ? `${base}.${orderId}` : base;
}

function portionPool(menu, branchId, purpose, orderId = "") {
    const root = asMap(asMap(asMap(menu.branchPortionStocks)[branchId])[purpose]);
    if (purpose === "bulk_order") return qty(root[orderId]);
    const branch = asMap(asMap(menu.branchPortionStocks)[branchId]);
    return qty(branch[purpose]);
}

function actorFrom(request, staff, normalizeRole) {
    const data = staff?.data || {};
    return {
        uid: clean(request.auth?.uid, 180),
        id: clean(staff?.id || request.auth?.uid, 180),
        name: clean(data.name || data.displayName || data.fullName || data.email || request.auth?.token?.email || "Staff", 160),
        email: clean(data.email || request.auth?.token?.email, 180),
        role: normalizeRole(data.role || data.staffType || ""),
    };
}

function managerRole(role) {
    return ["dev_admin", "devadmin", "super_admin", "superadmin", "admin", "branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager"].includes(clean(role).toLowerCase());
}

async function requireStaff(ctx, request, action) {
    if (!request.auth) {
        throw new ctx.HttpsError("unauthenticated", "Authentication required.", { reason: "auth_required", action });
    }
    const staff = await ctx.loadCallableStaffData(request.auth);
    const data = staff?.data || {};
    if (!staff || data.isActive === false || clean(data.status || "active").toLowerCase() === "inactive") {
        throw new ctx.HttpsError("permission-denied", "Active staff profile required.", { reason: "staff_inactive", action });
    }
    return { staff, staffData: data, actor: actorFrom(request, staff, ctx.normalizeStaffRole) };
}

function assertBranchAccess(ctx, staffData, branchIds, action) {
    const requested = ctx.normalizeIdList(branchIds);
    if (!requested.length) {
        throw new ctx.HttpsError("invalid-argument", "A branch is required.", { reason: "missing_branch", action });
    }
    const role = ctx.normalizeStaffRole(staffData.role || staffData.staffType || "");
    if (managerRole(role)) return requested;
    const assigned = new Set(ctx.normalizeIdList([
        ...ctx.normalizeIdList(staffData.branchIds),
        ...ctx.normalizeIdList(staffData.assignedBranchIds),
        ...ctx.normalizeIdList(staffData.branchId),
    ]));
    if (!requested.some((branchId) => assigned.has(branchId))) {
        throw new ctx.HttpsError("permission-denied", "You can only work with assigned branches.", { reason: "branch_denied", action });
    }
    return requested;
}

function assertManager(actor, action, HttpsError) {
    if (!managerRole(actor.role)) {
        throw new HttpsError("permission-denied", "A manager approval is required.", { reason: "manager_required", action });
    }
}

function operationRef(ctx, operationId) {
    return ctx.db.collection(COLLECTIONS.operations).doc(cleanId(operationId, "operation"));
}

function requireOperationId(value, HttpsError, action) {
    const id = clean(value, 180);
    if (!id) throw new HttpsError("invalid-argument", "Operation ID is required for a safe retry.", { reason: "missing_operation_id", action });
    return id;
}

function completedOperation(snapshot) {
    const data = snapshot.data() || {};
    return snapshot.exists && data.status === "completed" ? asMap(data.result) : null;
}

function writeOperation(tx, ref, { type, operationId, actor, branchIds, result }) {
    tx.set(ref, {
        operationId,
        type,
        status: "completed",
        actor,
        branchIds,
        result,
        completedAt: new Date(),
        updatedAt: new Date(),
    }, { merge: true });
}

function movementBase({ branchId, sourceBranchId, destinationBranchId, transfer, actor, operationId, itemType, quantity, movementType, reason, extra = {} }) {
    return {
        branchIds: [branchId],
        relatedBranchIds: [sourceBranchId, destinationBranchId].filter(Boolean),
        sourceBranchId: sourceBranchId || null,
        sourceBranchName: transfer?.sourceBranchName || null,
        destinationBranchId: destinationBranchId || null,
        destinationBranchName: transfer?.destinationBranchName || null,
        transferId: transfer?.id || null,
        transferNumber: transfer?.transferNumber || null,
        referenceId: transfer?.id || operationId,
        operationId,
        itemType,
        movementType,
        quantity: fixed(quantity),
        reason: clean(reason, 500),
        recordedBy: actor.name,
        recordedByUid: actor.uid,
        createdAt: new Date(),
        ...extra,
    };
}

function writeMovement(ctx, tx, data) {
    tx.set(ctx.db.collection(COLLECTIONS.movements).doc(), data);
}

function bulkOrderRef(ctx, branchId, orderId) {
    return ctx.db.collection(COLLECTIONS.branches).doc(branchId).collection(COLLECTIONS.bulkOrders).doc(orderId);
}

function normalizedItems(items) {
    return asList(items).map((raw, index) => {
        const item = asMap(raw);
        const itemType = clean(item.itemType || "ingredient", 40);
        const quantity = fixed(item.quantity);
        if (quantity <= 0) throw new Error(`Item ${index + 1}: quantity must be greater than zero.`);
        const transferItemId = clean(item.transferItemId || `${itemType}_${index + 1}`, 100);
        if (itemType === "dish") {
            const menuItemId = clean(item.menuItemId, 180);
            if (!menuItemId) throw new Error(`Item ${index + 1}: menu item is required.`);
            const bulkOrderId = clean(item.bulkOrderId || item.linkedBulkOrderId, 180);
            const bulkOrderLineId = clean(item.bulkOrderLineId || item.linkedBulkOrderLineId, 180);
            const purpose = bulkOrderId ? "bulk_order" : "pos_sale";
            return {
                transferItemId,
                itemType,
                menuItemId,
                itemName: clean(item.itemName || item.menuItemName || item.name, 180),
                quantity,
                unit: clean(item.unit || "portions", 80),
                unitCost: fixed(item.unitCost ?? item.pricePerUnit ?? item.costPerUnit, 6),
                expiryAt: item.expiryAt || item.expiresAt || null,
                purpose,
                bulkOrderId: bulkOrderId || null,
                bulkOrderLineId: bulkOrderLineId || null,
            };
        }
        const ingredientId = clean(item.ingredientId, 180);
        if (!ingredientId) throw new Error(`Item ${index + 1}: ingredient is required.`);
        return {
            transferItemId,
            itemType: "ingredient",
            ingredientId,
            ingredientName: clean(item.ingredientName || item.name, 180),
            quantity,
            unit: clean(item.unit || "pieces", 80),
            unitCost: fixed(item.unitCost ?? item.costPerUnit, 6),
        };
    });
}

function planLines(order) {
    const plan = asMap(order.fulfillmentV2);
    const existing = asList(plan.lines).map((line) => ({ ...asMap(line) }));
    if (existing.length) return existing;
    const legacyItems = asList(order.lineItems && order.lineItems.length ? order.lineItems : order.items);
    return legacyItems.map((raw, idx) => {
        const item = asMap(raw);
        const menuItemId = clean(item.menuItemId, 180);
        const lineId = clean(item.lineId, 180) || (menuItemId ? `line_${menuItemId}` : `line_${idx + 1}`);
        const orderedQty = qty(item.quantity ?? item.orderedQty);
        return {
            lineId,
            menuItemId,
            menuItemName: clean(item.menuItemName || item.itemName || item.name, 180),
            orderedQty,
            quantity: orderedQty,
            unitPrice: qty(item.unitPrice ?? item.price),
            plannedTransferQty: 0,
            dispatchedQty: 0,
            receivedQty: qty(item.receivedPortions ?? item.transferredPortions),
            localProducedQty: 0,
            rawConsumedQty: 0,
            ingredientClaims: [],
        };
    });
}

function writePlan(order, lines) {
    return {
        ...asMap(order.fulfillmentV2),
        version: 2,
        lines,
        updatedAt: new Date(),
    };
}

function orderLine(order, lineId, menuItemId) {
    const lines = planLines(order);
    let match = null;
    if (lineId) {
        match = lines.find((line) => clean(line.lineId, 180) === lineId && (!menuItemId || clean(line.menuItemId, 180) === menuItemId));
    }
    if (!match && menuItemId) {
        match = lines.find((line) => clean(line.menuItemId, 180) === menuItemId);
    }
    if (!match && lineId) {
        match = lines.find((line) => clean(line.lineId, 180) === lineId);
    }
    if (!match) return null;
    return { lines, match, index: lines.indexOf(match) };
}

function availableLineCapacity(line) {
    const ordered = qty(line.orderedQty ?? line.quantity);
    return Math.max(0, ordered - qty(line.plannedTransferQty) - qty(line.receivedQty) - qty(line.localProducedQty));
}

function openRawPortions(line) {
    const ordered = qty(line.orderedQty ?? line.quantity);
    return Math.max(0, ordered - qty(line.receivedQty) - qty(line.localProducedQty) - qty(line.rawConsumedQty));
}

function lineClaims(line) {
    return asList(line.ingredientClaims).map((claim) => ({ ...asMap(claim) }));
}

function sortLots(lots) {
    return [...lots].sort((a, b) => {
        const aExpiry = dateOf(a.data().expiresAt)?.getTime() ?? Number.MAX_SAFE_INTEGER;
        const bExpiry = dateOf(b.data().expiresAt)?.getTime() ?? Number.MAX_SAFE_INTEGER;
        if (aExpiry !== bExpiry) return aExpiry - bExpiry;
        return a.id.localeCompare(b.id);
    });
}

function lotQuery(ctx, branchId, menuItemId, state) {
    return ctx.db.collection(COLLECTIONS.lots)
        .where("branchId", "==", branchId)
        .where("menuItemId", "==", menuItemId)
        .where("state", "==", state);
}

function virtualLotRef(ctx, branchId, menuItemId) {
    return ctx.db.collection(COLLECTIONS.lots).doc(cleanId(`legacy_${branchId}_${menuItemId}`, "legacy_lot"));
}

function allocateLots(snapshots, needed, now) {
    let remaining = fixed(needed);
    const allocations = [];
    for (const snap of sortLots(snapshots)) {
        const data = snap.data() || {};
        if (isExpired(data.expiresAt, now)) continue;
        const available = qty(data.quantity);
        const taken = Math.min(available, remaining);
        if (taken <= EPSILON) continue;
        allocations.push({ ref: snap.ref, id: snap.id, data, quantity: fixed(taken) });
        remaining = fixed(remaining - taken);
        if (remaining <= EPSILON) break;
    }
    return { allocations, remaining };
}

function currentPortionStock(menu, branchId) {
    return portionPool(menu, branchId, "pos_sale");
}

function ingredientBatches(data, branchId) {
    return asList(asMap(data.branchExpiryBatches)[branchId]).map((row) => ({ ...asMap(row) }));
}

function consumeIngredientBatches(existing, requested, now) {
    let remaining = fixed(requested);
    const rows = existing.map((row) => ({ ...row }));
    const indexed = rows.map((row, index) => ({ row, index })).sort((a, b) => {
        const aExpiry = dateOf(a.row.expiryDate)?.getTime() ?? Number.MAX_SAFE_INTEGER;
        const bExpiry = dateOf(b.row.expiryDate)?.getTime() ?? Number.MAX_SAFE_INTEGER;
        return aExpiry - bExpiry;
    });
    const allocations = [];
    for (const entry of indexed) {
        if (isExpired(entry.row.expiryDate, now)) continue;
        const available = qty(entry.row.quantity);
        const taken = Math.min(available, remaining);
        if (taken <= EPSILON) continue;
        entry.row.quantity = fixed(available - taken);
        allocations.push({ ...entry.row, quantity: fixed(taken) });
        remaining = fixed(remaining - taken);
        if (remaining <= EPSILON) break;
    }
    return { batches: rows, allocations, remaining };
}

function restoreIngredientBatches(existing, allocations) {
    const rows = existing.map((row) => ({ ...row }));
    for (const allocation of allocations) {
        const candidate = { ...asMap(allocation) };
        const key = clean(candidate.batchId || candidate.id || candidate.lotNumber, 180);
        const index = rows.findIndex((row) => clean(row.batchId || row.id || row.lotNumber, 180) === key && key);
        if (index >= 0) rows[index].quantity = fixed(qty(rows[index].quantity) + qty(candidate.quantity));
        else rows.push(candidate);
    }
    return rows;
}

function receivedQuantityFor(item, received) {
    const exact = received.find((row) => clean(row.transferItemId, 100) === item.transferItemId);
    const legacy = exact || received.find((row) => {
        const identifier = item.itemType === "dish" ? item.menuItemId : item.ingredientId;
        return clean(row.menuItemId || row.ingredientId, 180) === identifier;
    });
    return Math.min(item.quantity, qty(legacy?.receivedQuantity ?? legacy?.quantity ?? item.quantity));
}

function callable(ctx, exports, name, handler) {
    const opts = { region: ctx.GCP_LOCATION, maxInstances: 2 };
    if (process.env.COMPUTE_SERVICE_ACCOUNT) {
        opts.serviceAccount = process.env.COMPUTE_SERVICE_ACCOUNT;
    }
    exports[name] = ctx.onCall(opts, async (request) => {
        await ctx.requireServerFunctionFeature(name);
        try {
            return await handler(request);
        } catch (error) {
            if (error instanceof ctx.HttpsError) throw error;
            ctx.logger.error(`[${name}] failed`, { message: error?.message || String(error) });
            throw new ctx.HttpsError("internal", clean(error?.message || "The operation could not be completed.", 500), { reason: `${name}_failed` });
        }
    });
}

async function searchTargets(ctx, request) {
    const { staffData } = await requireStaff(ctx, request, "bulkSearchFulfillmentTargets");
    const branchId = clean(request.data?.branchId, 180);
    assertBranchAccess(ctx, staffData, [branchId], "bulkSearchFulfillmentTargets");
    const search = clean(request.data?.search, 120).toLowerCase();
    const snap = await ctx.db.collection(COLLECTIONS.branches).doc(branchId).collection(COLLECTIONS.bulkOrders)
        .where("status", "in", ["confirmed", "draft"]).limit(100).get();
    const orders = snap.docs.map((doc) => {
        const data = doc.data() || {};
        const lines = planLines(data).map((line) => ({
            lineId: clean(line.lineId, 180),
            menuItemId: clean(line.menuItemId, 180),
            menuItemName: clean(line.menuItemName, 180),
            orderedQty: qty(line.orderedQty ?? line.quantity),
            remainingAllocatableQty: fixed(availableLineCapacity(line)),
            receivedQty: qty(line.receivedQty),
            plannedTransferQty: qty(line.plannedTransferQty),
        })).filter((line) => line.lineId && line.remainingAllocatableQty > EPSILON);
        const haystack = [data.eventName, data.customerName, data.customerPhone, ...lines.map((line) => line.menuItemName)].join(" ").toLowerCase();
        if (search && !haystack.includes(search)) return null;
        return {
            id: doc.id,
            branchId,
            eventName: clean(data.eventName, 180),
            customerName: clean(data.customerName, 180),
            eventDate: data.eventDate || null,
            lines,
        };
    }).filter((order) => order && order.lines.length > 0);
    return { orders };
}

async function createTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckCreateTransferV2");
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "ckCreateTransferV2");
    const sourceBranchId = clean(data.sourceBranchId, 180);
    const destinationBranchId = clean(data.destinationBranchId, 180);
    assertBranchAccess(ctx, staffData, [sourceBranchId, destinationBranchId], "ckCreateTransferV2");
    if (!sourceBranchId || !destinationBranchId || sourceBranchId === destinationBranchId) {
        throw new ctx.HttpsError("invalid-argument", "Choose different source and destination branches.", { reason: "invalid_transfer_branches" });
    }
    const items = normalizedItems(data.items);
    if (!items.length) throw new ctx.HttpsError("invalid-argument", "At least one transfer item is required.", { reason: "missing_transfer_items" });

    const opRef = operationRef(ctx, operationId);
    const transferRef = ctx.db.collection(COLLECTIONS.transfers).doc();
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }

        const branchRefs = [
            ctx.db.collection(COLLECTIONS.branches).doc(sourceBranchId),
            ctx.db.collection(COLLECTIONS.branches).doc(destinationBranchId),
        ];
        const [sourceBranchSnap, destBranchSnap] = await Promise.all(branchRefs.map((ref) => tx.get(ref)));
        if (!sourceBranchSnap.exists || !destBranchSnap.exists) throw new ctx.HttpsError("not-found", "Source or destination branch no longer exists.", { reason: "branch_not_found" });

        const linked = items.filter((item) => item.itemType === "dish" && item.bulkOrderId);
        const orderRefs = new Map();
        for (const item of linked) {
            const ref = bulkOrderRef(ctx, destinationBranchId, item.bulkOrderId);
            orderRefs.set(ref.path, ref);
        }
        const orderSnaps = new Map();
        for (const [key, ref] of orderRefs) orderSnaps.set(key, await tx.get(ref));
        const orderPlans = new Map();
        for (const item of linked) {
            const ref = bulkOrderRef(ctx, destinationBranchId, item.bulkOrderId);
            const snap = orderSnaps.get(ref.path);
            if (!snap?.exists) throw new ctx.HttpsError("not-found", "The selected bulk order no longer exists.", { reason: "bulk_order_not_found", bulkOrderId: item.bulkOrderId });
            const order = snap.data() || {};
            const orderStatus = clean(order.status).toLowerCase();
            if (orderStatus === "cancelled" || orderStatus === "fulfilled") {
                throw new ctx.HttpsError("failed-precondition", `Cannot transfer to a ${orderStatus} bulk order.`, { reason: "bulk_order_inactive", bulkOrderId: item.bulkOrderId });
            }
            if (orderStatus === "draft") {
                order.status = "confirmed";
                tx.update(ref, { status: "confirmed", confirmedAt: new Date(), lastUpdated: new Date() });
            }
            const resolved = orderLine(order, item.bulkOrderLineId, item.menuItemId);
            if (!resolved) throw new ctx.HttpsError("failed-precondition", "The selected bulk-order line is no longer valid. Refresh and choose it again.", { reason: "bulk_line_not_found", bulkOrderId: item.bulkOrderId, lineId: item.bulkOrderLineId });
            item.bulkOrderLineId = resolved.match.lineId;
            const capacity = availableLineCapacity(resolved.match);
            const alreadyPlanned = orderPlans.get(ref.path) || new Map();
            const plannedInRequest = qty(alreadyPlanned.get(item.bulkOrderLineId));
            if (item.quantity > capacity - plannedInRequest + EPSILON) {
                throw new ctx.HttpsError("failed-precondition", `Only ${Math.max(0, capacity - plannedInRequest).toFixed(2)} portions remain allocatable for this bulk-order line.`, { reason: "bulk_line_capacity_exceeded", bulkOrderId: item.bulkOrderId, lineId: item.bulkOrderLineId });
            }
            alreadyPlanned.set(item.bulkOrderLineId, fixed(plannedInRequest + item.quantity));
            orderPlans.set(ref.path, alreadyPlanned);
        }

        const source = sourceBranchSnap.data() || {};
        const destination = destBranchSnap.data() || {};
        const transferNumber = `TR2-${new Date().toISOString().slice(0, 10).replace(/-/g, "")}-${transferRef.id.slice(0, 6).toUpperCase()}`;
        const transfer = {
            id: transferRef.id,
            schemaVersion: 2,
            transferNumber,
            sourceBranchId,
            sourceBranchName: clean(data.sourceBranchName || source.name || sourceBranchId, 180),
            sourceIsCentralKitchen: source.isCentralKitchen === true,
            destinationBranchId,
            destinationBranchName: clean(data.destinationBranchName || destination.name || destinationBranchId, 180),
            destinationIsCentralKitchen: destination.isCentralKitchen === true,
            transferType: clean(data.transferType || "production_distribution", 80),
            status: "pending",
            items,
            totalCost: fixed(items.reduce((total, item) => total + item.quantity * item.unitCost, 0), 2),
            notes: clean(data.notes, 1000),
            branchIds: [sourceBranchId, destinationBranchId],
            createdBy: actor.name,
            createdByUid: actor.uid,
            operationId,
            createdAt: new Date(),
            updatedAt: new Date(),
            lastStatusChangedAt: new Date(),
        };
        tx.set(transferRef, transfer);
        for (const [refPath, lineQuantities] of orderPlans) {
            const ref = orderRefs.get(refPath);
            const order = orderSnaps.get(refPath).data() || {};
            const lines = planLines(order);
            for (const line of lines) {
                const increment = qty(lineQuantities.get(clean(line.lineId, 180)));
                if (increment > EPSILON) line.plannedTransferQty = fixed(qty(line.plannedTransferQty) + increment);
            }
            tx.update(ref, { fulfillmentV2: writePlan(order, lines), lastUpdated: new Date() });
        }
        result = { transferId: transferRef.id, transferNumber, status: "pending" };
        writeOperation(tx, opRef, { type: "ck.create.v2", operationId, actor, branchIds: [sourceBranchId, destinationBranchId], result });
    });
    return result;
}

async function dispatchTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckDispatchTransferV2");
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "ckDispatchTransferV2");
    const transferId = clean(data.transferId, 180);
    if (!transferId) throw new ctx.HttpsError("invalid-argument", "Transfer ID is required.", { reason: "missing_transfer_id" });
    const opRef = operationRef(ctx, operationId);
    const transferRef = ctx.db.collection(COLLECTIONS.transfers).doc(transferId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const transferSnap = await tx.get(transferRef);
        if (!transferSnap.exists) throw new ctx.HttpsError("not-found", "Transfer not found.", { reason: "transfer_not_found" });
        const transfer = { id: transferSnap.id, ...(transferSnap.data() || {}) };
        assertBranchAccess(ctx, staffData, [transfer.sourceBranchId, transfer.destinationBranchId], "ckDispatchTransferV2");
        if (transfer.status === "in_transit" || transfer.status === "received" || transfer.status === "received_with_variance") {
            result = { transferId, status: transfer.status, alreadyHandled: true };
            writeOperation(tx, opRef, { type: "ck.dispatch.v2", operationId, actor, branchIds: transfer.branchIds || [], result });
            return;
        }
        if (transfer.status !== "pending") throw new ctx.HttpsError("failed-precondition", "Only pending transfers can be dispatched.", { reason: "invalid_transfer_status" });
        const items = normalizedItems(transfer.items);
        const now = new Date();

        const menuSnaps = new Map();
        const lotSnaps = new Map();
        const virtualSnaps = new Map();
        const ingredientSnaps = new Map();
        const uniqueDishIds = [];
        const uniqueIngredientIds = [];
        for (const item of items) {
            if (item.itemType === "dish" && !menuSnaps.has(item.menuItemId)) {
                menuSnaps.set(item.menuItemId, null);
                uniqueDishIds.push(item.menuItemId);
            }
            if (item.itemType === "ingredient" && !ingredientSnaps.has(item.ingredientId)) {
                ingredientSnaps.set(item.ingredientId, null);
                uniqueIngredientIds.push(item.ingredientId);
            }
        }

        const dishFetchGroups = await Promise.all(
            uniqueDishIds.map(async (menuItemId) => {
                const menuRef = ctx.db.collection(COLLECTIONS.menuItems).doc(menuItemId);
                const virtualRef = virtualLotRef(ctx, transfer.sourceBranchId, menuItemId);
                const [menuSnap, lotsSnap, virtualSnap] = await Promise.all([
                    tx.get(menuRef),
                    tx.get(lotQuery(ctx, transfer.sourceBranchId, menuItemId, "available")),
                    tx.get(virtualRef),
                ]);
                return { menuItemId, menuSnap, lotsSnap, virtualSnap };
            })
        );
        for (const g of dishFetchGroups) {
            menuSnaps.set(g.menuItemId, g.menuSnap);
            lotSnaps.set(g.menuItemId, g.lotsSnap.docs);
            virtualSnaps.set(g.menuItemId, g.virtualSnap);
        }

        const ingSnapsList = await Promise.all(
            uniqueIngredientIds.map((ingredientId) =>
                tx.get(ctx.db.collection(COLLECTIONS.ingredients).doc(ingredientId))
            )
        );
        uniqueIngredientIds.forEach((ingredientId, idx) => {
            ingredientSnaps.set(ingredientId, ingSnapsList[idx]);
        });

        const dishPlans = new Map();
        const ingredientPlans = new Map();
        for (const item of items) {
            if (item.itemType === "dish") {
                const menuSnap = menuSnaps.get(item.menuItemId);
                if (!menuSnap?.exists) throw new ctx.HttpsError("not-found", `Dish ${item.itemName || item.menuItemId} no longer exists.`, { reason: "menu_item_not_found" });
                const menu = menuSnap.data() || {};
                const currentProjection = currentPortionStock(menu, transfer.sourceBranchId);
                const actualLots = lotSnaps.get(item.menuItemId) || [];
                const actualAvailable = actualLots.reduce((sum, lot) => sum + qty(lot.data()?.quantity), 0);
                const virtualSnap = virtualSnaps.get(item.menuItemId);
                const virtualQuantity = Math.max(0, currentProjection - actualAvailable);
                const candidates = [...actualLots];
                if (virtualQuantity > EPSILON) {
                    const virtualData = virtualSnap?.exists ? virtualSnap.data() || {} : {};
                    candidates.push({
                        id: virtualSnap?.id || virtualLotRef(ctx, transfer.sourceBranchId, item.menuItemId).id,
                        ref: virtualSnap?.ref || virtualLotRef(ctx, transfer.sourceBranchId, item.menuItemId),
                        data: () => ({ ...virtualData, quantity: virtualQuantity, unitCost: qty(virtualData.unitCost || menu.dishCost), state: "available", legacyProjection: true }),
                    });
                }
                const allocation = allocateLots(candidates, item.quantity, now);
                const lotAllocations = [...allocation.allocations];
                if (allocation.remaining > EPSILON) {
                    const kitchenLotId = cleanId(`ck_prod_${transferId}_${item.transferItemId}`, "ck_lot");
                    lotAllocations.push({
                        id: kitchenLotId,
                        ref: null,
                        data: {
                            id: kitchenLotId,
                            branchId: transfer.sourceBranchId,
                            menuItemId: item.menuItemId,
                            menuItemName: item.itemName || menu.name || item.menuItemId,
                            quantity: allocation.remaining,
                            unitCost: qty(item.unitCost ?? menu.dishCost),
                            state: "available",
                            isKitchenProduced: true,
                        },
                        quantity: allocation.remaining,
                        isKitchenProduced: true,
                    });
                }
                dishPlans.set(item.transferItemId, { item, menuSnap, menu, allocation: lotAllocations, virtualQuantity });
            } else {
                const snap = ingredientSnaps.get(item.ingredientId);
                if (!snap?.exists) throw new ctx.HttpsError("not-found", `Ingredient ${item.ingredientName || item.ingredientId} no longer exists.`, { reason: "ingredient_not_found" });
                const ingredient = snap.data() || {};
                const sourceStock = qty(asMap(ingredient.branchStocks)[transfer.sourceBranchId]);
                const batches = ingredientBatches(ingredient, transfer.sourceBranchId);
                const isBatchManaged = ingredient.isPerishable === true || batches.length > 0;
                const consumed = isBatchManaged ? consumeIngredientBatches(batches, item.quantity, now) : { batches, allocations: [], remaining: Math.max(0, item.quantity - sourceStock) };
                const available = isBatchManaged ? item.quantity - consumed.remaining : sourceStock;
                if (available + EPSILON < item.quantity) throw new ctx.HttpsError("failed-precondition", `Insufficient ingredient stock for ${item.ingredientName || item.ingredientId}.`, { reason: "insufficient_ingredient_stock", ingredientId: item.ingredientId });
                ingredientPlans.set(item.transferItemId, { item, snap, ingredient, sourceStock, consumed });
            }
        }

        let estimatedWrites = 3 + items.length * 4;
        for (const plan of dishPlans.values()) estimatedWrites += plan.allocation.length * 2;
        if (estimatedWrites > MAX_TRANSACTION_WRITES) throw new ctx.HttpsError("resource-exhausted", "This transfer exceeds the safe atomic inventory limit. Split it into smaller transfers.", { reason: "transaction_write_budget_exceeded" });

        const dispatchedItems = [];
        for (const plan of dishPlans.values()) {
            const { item, menuSnap, menu, allocation } = plan;
            const sourceBefore = currentPortionStock(menu, transfer.sourceBranchId);
            const sourceLotAllocations = [];
            for (const allocationRow of allocation) {
                const lot = allocationRow.data || {};
                if (allocationRow.ref) {
                    const before = qty(lot.quantity);
                    const after = fixed(before - allocationRow.quantity);
                    tx.set(allocationRow.ref, {
                        ...lot,
                        branchId: transfer.sourceBranchId,
                        menuItemId: item.menuItemId,
                        quantity: after,
                        state: after <= EPSILON ? "depleted" : "available",
                        updatedAt: now,
                        ...(lot.legacyProjection ? { legacyProjection: true } : {}),
                    }, { merge: true });
                }
                const transitRef = ctx.db.collection(COLLECTIONS.lots).doc(cleanId(`${transferId}_${item.transferItemId}_${allocationRow.id}`, "transit_lot"));
                tx.set(transitRef, {
                    schemaVersion: 2,
                    state: "in_transit",
                    branchId: transfer.destinationBranchId,
                    sourceBranchId: transfer.sourceBranchId,
                    destinationBranchId: transfer.destinationBranchId,
                    menuItemId: item.menuItemId,
                    menuItemName: item.itemName || menu.name || item.menuItemId,
                    quantity: allocationRow.quantity,
                    unit: item.unit,
                    unitCost: fixed(lot.unitCost ?? item.unitCost ?? menu.dishCost, 6),
                    totalCost: fixed(allocationRow.quantity * qty(lot.unitCost ?? item.unitCost ?? menu.dishCost), 2),
                    expiresAt: lot.expiresAt || item.expiryAt || null,
                    sourceLotId: allocationRow.id,
                    transferId,
                    transferItemId: item.transferItemId,
                    bulkOrderId: item.bulkOrderId,
                    bulkOrderLineId: item.bulkOrderLineId,
                    createdAt: now,
                    updatedAt: now,
                });
                sourceLotAllocations.push({ lotId: allocationRow.id, transitLotId: transitRef.id, quantity: allocationRow.quantity, unitCost: fixed(lot.unitCost ?? item.unitCost ?? menu.dishCost, 6), expiresAt: lot.expiresAt || item.expiryAt || null });
            }
            if (sourceBefore > EPSILON) {
                tx.update(menuSnap.ref, { [path(transfer.sourceBranchId, "pos_sale")]: fixed(Math.max(0, sourceBefore - item.quantity)), updatedAt: now });
            }
            writeMovement(ctx, tx, movementBase({ branchId: transfer.sourceBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: -item.quantity, movementType: "dish_transfer_out", reason: `Dispatched finished dishes to ${transfer.destinationBranchName}`, extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, sourceLotAllocations, unitCost: item.unitCost, totalCost: fixed(item.quantity * item.unitCost, 2) } }));
            writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: item.quantity, movementType: "dish_transfer_in_transit", reason: `Finished dishes dispatched from ${transfer.sourceBranchName}`, extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, unitCost: item.unitCost, totalCost: fixed(item.quantity * item.unitCost, 2) } }));
            dispatchedItems.push({ ...item, sourceLotAllocations });
        }
        for (const plan of ingredientPlans.values()) {
            const { item, snap, ingredient, sourceStock, consumed } = plan;
            const destinationStock = qty(asMap(ingredient.branchStocks)[transfer.destinationBranchId]);
            const updates = {
                [`branchStocks.${transfer.sourceBranchId}`]: fixed(Math.max(0, sourceStock - item.quantity)),
                [`branchInTransitStocks.${transfer.destinationBranchId}`]: fixed(qty(asMap(ingredient.branchInTransitStocks)[transfer.destinationBranchId]) + item.quantity),
                updatedAt: now,
            };
            if (consumed.allocations.length) updates[`branchExpiryBatches.${transfer.sourceBranchId}`] = consumed.batches;
            tx.update(snap.ref, updates);
            writeMovement(ctx, tx, movementBase({ branchId: transfer.sourceBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "ingredient", quantity: -item.quantity, movementType: "transfer_out", reason: `Stock transfer to ${transfer.destinationBranchName}`, extra: { ingredientId: item.ingredientId, ingredientName: item.ingredientName, unitCost: item.unitCost, totalCost: fixed(item.quantity * item.unitCost, 2), batchAllocations: consumed.allocations } }));
            writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "ingredient", quantity: item.quantity, movementType: "transfer_in_transit", reason: `Stock dispatched from ${transfer.sourceBranchName}`, extra: { ingredientId: item.ingredientId, ingredientName: item.ingredientName, balanceBefore: destinationStock, balanceAfter: destinationStock, unitCost: item.unitCost, totalCost: fixed(item.quantity * item.unitCost, 2), batchAllocations: consumed.allocations } }));
            dispatchedItems.push({ ...item, batchAllocations: consumed.allocations });
        }
        tx.update(transferRef, { status: "in_transit", items: dispatchedItems, approvedBy: actor.name, approvedByUid: actor.uid, approvedAt: now, dispatchedAt: now, lastStatusChangedAt: now, updatedAt: now, dispatchOperationId: operationId });
        result = { transferId, status: "in_transit" };
        writeOperation(tx, opRef, { type: "ck.dispatch.v2", operationId, actor, branchIds: transfer.branchIds || [], result });
    });
    return result;
}

function releaseRawClaims({ branchData, line, receivedQuantity }) {
    const releasePortions = Math.min(receivedQuantity, Math.max(0, qty(line.orderedQty ?? line.quantity) - qty(line.receivedQty) - qty(line.localProducedQty)));
    const reservationMap = asMap(branchData.bulkIngredientReservations);
    const updates = {};
    const claims = lineClaims(line);
    for (const claim of claims) {
        if (claim.isDeferred === true) continue;
        const perPortion = qty(claim.quantityPerPortion ?? (qty(claim.totalQty) / Math.max(1, qty(line.orderedQty ?? line.quantity))));
        const release = fixed(perPortion * releasePortions);
        const current = qty(reservationMap[claim.ingredientId]);
        updates[`bulkIngredientReservations.${claim.ingredientId}`] = fixed(Math.max(0, current - release));
    }
    return { releasePortions, updates };
}

async function receiveTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckReceiveTransferV2");
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "ckReceiveTransferV2");
    const transferId = clean(data.transferId, 180);
    const received = asList(data.receivedItems).map((row) => asMap(row));
    const opRef = operationRef(ctx, operationId);
    const transferRef = ctx.db.collection(COLLECTIONS.transfers).doc(transferId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const transferSnap = await tx.get(transferRef);
        if (!transferSnap.exists) throw new ctx.HttpsError("not-found", "Transfer not found.", { reason: "transfer_not_found" });
        const transfer = { id: transferSnap.id, ...(transferSnap.data() || {}) };
        assertBranchAccess(ctx, staffData, [transfer.destinationBranchId], "ckReceiveTransferV2");
        if (["received", "received_with_variance"].includes(transfer.status)) {
            result = { transferId, status: transfer.status, alreadyHandled: true };
            writeOperation(tx, opRef, { type: "ck.receive.v2", operationId, actor, branchIds: transfer.branchIds || [], result });
            return;
        }
        if (transfer.status !== "in_transit") throw new ctx.HttpsError("failed-precondition", "Only in-transit transfers can be received.", { reason: "invalid_transfer_status" });
        const items = normalizedItems(transfer.items);
        const branchRef = ctx.db.collection(COLLECTIONS.branches).doc(transfer.destinationBranchId);
        const menuSnaps = new Map();
        const ingredientSnaps = new Map();
        const transitLotSnaps = new Map();
        const orders = new Map();

        const uniqueDishIds = [];
        const uniqueIngredientIds = [];
        const uniqueOrderRefs = new Map();
        const dishTransferItems = [];
        for (const item of items) {
            if (item.itemType === "dish") {
                dishTransferItems.push(item);
                if (item.menuItemId && !menuSnaps.has(item.menuItemId)) {
                    menuSnaps.set(item.menuItemId, null);
                    uniqueDishIds.push(item.menuItemId);
                }
                if (item.bulkOrderId) {
                    const ref = bulkOrderRef(ctx, transfer.destinationBranchId, item.bulkOrderId);
                    if (!uniqueOrderRefs.has(ref.path)) {
                        uniqueOrderRefs.set(ref.path, ref);
                    }
                }
            } else if (item.ingredientId && !ingredientSnaps.has(item.ingredientId)) {
                ingredientSnaps.set(item.ingredientId, null);
                uniqueIngredientIds.push(item.ingredientId);
            }
        }

        const [branchSnap, menuSnapList, transitSnapList, orderSnapEntries, ingredientSnapList] = await Promise.all([
            tx.get(branchRef),
            Promise.all(uniqueDishIds.map((menuItemId) => tx.get(ctx.db.collection(COLLECTIONS.menuItems).doc(menuItemId)))),
            Promise.all(dishTransferItems.map((item) => tx.get(
                ctx.db.collection(COLLECTIONS.lots)
                    .where("transferId", "==", transferId)
                    .where("transferItemId", "==", item.transferItemId)
                    .where("state", "==", "in_transit")
            ))),
            Promise.all([...uniqueOrderRefs.entries()].map(async ([refPath, ref]) => ({ refPath, ref, snap: await tx.get(ref) }))),
            Promise.all(uniqueIngredientIds.map((ingredientId) => tx.get(ctx.db.collection(COLLECTIONS.ingredients).doc(ingredientId)))),
        ]);

        uniqueDishIds.forEach((menuItemId, idx) => menuSnaps.set(menuItemId, menuSnapList[idx]));
        dishTransferItems.forEach((item, idx) => transitLotSnaps.set(item.transferItemId, transitSnapList[idx].docs));
        orderSnapEntries.forEach(({ refPath, ref, snap }) => {
            const orderData = snap.data() || {};
            orders.set(refPath, {
                ref,
                snap,
                orderData,
                lines: planLines(orderData),
                transferredByMenuItem: {},
            });
        });
        uniqueIngredientIds.forEach((ingredientId, idx) => ingredientSnaps.set(ingredientId, ingredientSnapList[idx]));

        const now = new Date();
        let hasVariance = false;
        const finalizedItems = [];
        const branchData = branchSnap.data() || {};
        const branchReservationUpdates = {};
        for (const item of items) {
            const accepted = fixed(receivedQuantityFor(item, received));
            const shortage = fixed(item.quantity - accepted);
            if (shortage > EPSILON) hasVariance = true;
            if (item.itemType === "dish") {
                const menuSnap = menuSnaps.get(item.menuItemId);
                if (!menuSnap?.exists) throw new ctx.HttpsError("not-found", "A transferred dish no longer exists.", { reason: "menu_item_not_found" });
                const menu = menuSnap.data() || {};
                const transitLots = transitLotSnaps.get(item.transferItemId) || [];
                const transitTotal = transitLots.reduce((sum, lot) => sum + qty(lot.data()?.quantity), 0);
                if (transitTotal + EPSILON < item.quantity) throw new ctx.HttpsError("failed-precondition", "Dish in-transit lot does not match the transfer document.", { reason: "dish_in_transit_mismatch", transferItemId: item.transferItemId });
                let remainingAccepted = accepted;
                for (const lotSnap of sortLots(transitLots)) {
                    const lot = lotSnap.data() || {};
                    const consumedFromTransit = Math.min(qty(lot.quantity), remainingAccepted);
                    remainingAccepted = fixed(remainingAccepted - consumedFromTransit);
                    tx.update(lotSnap.ref, { quantity: 0, state: "depleted", receivedAt: now, updatedAt: now });
                    if (consumedFromTransit > EPSILON) {
                        const destLotRef = ctx.db.collection(COLLECTIONS.lots).doc(cleanId(`received_${transferId}_${item.transferItemId}_${lotSnap.id}`, "received_lot"));
                        tx.set(destLotRef, {
                            ...lot,
                            state: item.bulkOrderId ? "allocated" : "available",
                            branchId: transfer.destinationBranchId,
                            destinationBranchId: transfer.destinationBranchId,
                            quantity: consumedFromTransit,
                            receivedAt: now,
                            updatedAt: now,
                            sourceTransitLotId: lotSnap.id,
                            bulkOrderId: item.bulkOrderId,
                            bulkOrderLineId: item.bulkOrderLineId,
                        });
                        if (item.bulkOrderId) {
                            const allocationRef = ctx.db.collection(COLLECTIONS.allocations).doc(cleanId(`${transferId}_${item.transferItemId}_${lotSnap.id}`, "allocation"));
                            tx.set(allocationRef, {
                                schemaVersion: 2,
                                transferId,
                                transferItemId: item.transferItemId,
                                branchId: transfer.destinationBranchId,
                                bulkOrderId: item.bulkOrderId,
                                bulkOrderLineId: item.bulkOrderLineId,
                                menuItemId: item.menuItemId,
                                lotId: destLotRef.id,
                                receivedQty: consumedFromTransit,
                                consumedQty: 0,
                                state: "available_for_bulk_fulfillment",
                                unitCost: qty(lot.unitCost),
                                expiresAt: lot.expiresAt || null,
                                createdAt: now,
                                updatedAt: now,
                            });
                        }
                    }
                }
                if (!item.bulkOrderId && accepted > EPSILON) {
                    const before = currentPortionStock(menu, transfer.destinationBranchId);
                    tx.update(menuSnap.ref, {
                        [path(transfer.destinationBranchId, "pos_sale")]: fixed(before + accepted),
                        branchIds: ctx.FieldValue.arrayUnion(transfer.destinationBranchId),
                        updatedAt: now,
                    });
                }
                if (item.bulkOrderId && accepted > EPSILON) {
                    // Compatibility projection only. V2 lots/allocation records
                    // are authoritative; this keeps old reporting and widgets
                    // accurate during the phased migration.
                    const before = portionPool(menu, transfer.destinationBranchId, "bulk_order", item.bulkOrderId);
                    tx.update(menuSnap.ref, {
                        [path(transfer.destinationBranchId, "bulk_order", item.bulkOrderId)]: fixed(before + accepted),
                        branchIds: ctx.FieldValue.arrayUnion(transfer.destinationBranchId),
                        updatedAt: now,
                    });
                }
                if (item.bulkOrderId && accepted > EPSILON) {
                    const record = orders.get(bulkOrderRef(ctx, transfer.destinationBranchId, item.bulkOrderId).path);
                    if (!record?.snap.exists) throw new ctx.HttpsError("not-found", "Linked bulk order no longer exists.", { reason: "bulk_order_not_found" });
                    const line = record.lines.find((entry) => clean(entry.lineId, 180) === item.bulkOrderLineId && clean(entry.menuItemId, 180) === item.menuItemId) ||
                        record.lines.find((entry) => clean(entry.menuItemId, 180) === item.menuItemId);
                    if (!line) throw new ctx.HttpsError("failed-precondition", "Linked bulk-order line no longer exists.", { reason: "bulk_line_not_found" });
                    const release = releaseRawClaims({ branchData, line, receivedQuantity: accepted });
                    Object.assign(branchData.bulkIngredientReservations || (branchData.bulkIngredientReservations = {}), Object.fromEntries(Object.entries(release.updates).map(([key, value]) => [key.split(".").pop(), value])));
                    Object.assign(branchReservationUpdates, release.updates);
                    Object.assign(line, {
                        plannedTransferQty: fixed(Math.max(0, qty(line.plannedTransferQty) - item.quantity)),
                        receivedQty: fixed(qty(line.receivedQty) + accepted),
                        rawReleasedQty: fixed(qty(line.rawReleasedQty) + release.releasePortions),
                    });
                    record.transferredByMenuItem[item.menuItemId] = fixed(
                        qty(record.transferredByMenuItem[item.menuItemId]) + accepted,
                    );
                }
                writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: accepted, movementType: item.bulkOrderId ? "bulk_dish_allocation_received" : "dish_transfer_in", reason: `Finished dishes received from ${transfer.sourceBranchName}`, extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, unitCost: item.unitCost, totalCost: fixed(accepted * item.unitCost, 2) } }));
                if (shortage > EPSILON) {
                    const lossRef = ctx.db.collection(COLLECTIONS.waste).doc();
                    tx.set(lossRef, { branchIds: [transfer.destinationBranchId], itemType: "dish", itemId: item.menuItemId, itemName: item.itemName, quantity: shortage, unit: item.unit, reason: "transit_damage", reasonNote: `Transfer ${transfer.transferNumber}: short received`, sourceType: "transfer_in_shrinkage", referenceId: transferId, unitCost: item.unitCost, estimatedLoss: fixed(shortage * item.unitCost, 2), recordedBy: actor.name, wasteDate: now, createdAt: now, updatedAt: now });
                    writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: -shortage, movementType: "transfer_in_shrinkage", reason: "Dish short received in transit", extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, unitCost: item.unitCost, totalCost: fixed(shortage * item.unitCost, 2) } }));
                }
                finalizedItems.push({ ...item, receivedQuantity: accepted, shortageQuantity: shortage });
            } else {
                const ingSnap = ingredientSnaps.get(item.ingredientId);
                if (!ingSnap?.exists) throw new ctx.HttpsError("not-found", "A transferred ingredient no longer exists.", { reason: "ingredient_not_found" });
                const ing = ingSnap.data() || {};
                const stockMap = asMap(ing.branchStocks);
                const transitMap = asMap(ing.branchInTransitStocks);
                const transit = qty(transitMap[transfer.destinationBranchId]);
                if (transit + EPSILON < item.quantity) throw new ctx.HttpsError("failed-precondition", "Ingredient in-transit quantity does not match the transfer document.", { reason: "ingredient_in_transit_mismatch" });
                const updates = {
                    [`branchInTransitStocks.${transfer.destinationBranchId}`]: fixed(Math.max(0, transit - item.quantity)),
                    [`branchStocks.${transfer.destinationBranchId}`]: fixed(qty(stockMap[transfer.destinationBranchId]) + accepted),
                    updatedAt: now,
                };
                const sourceItem = asList(transfer.items).find((row) => clean(asMap(row).transferItemId, 100) === item.transferItemId) || {};
                const allocations = asList(sourceItem.batchAllocations);
                if (allocations.length && accepted > EPSILON) updates[`branchExpiryBatches.${transfer.destinationBranchId}`] = restoreIngredientBatches(ingredientBatches(ing, transfer.destinationBranchId), allocations.map((row) => ({ ...row, quantity: fixed(qty(row.quantity) * (accepted / item.quantity)) })));
                tx.update(ingSnap.ref, updates);
                writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "ingredient", quantity: accepted, movementType: "transfer_in", reason: `Stock received from ${transfer.sourceBranchName}`, extra: { ingredientId: item.ingredientId, ingredientName: item.ingredientName, unitCost: item.unitCost, totalCost: fixed(accepted * item.unitCost, 2) } }));
                if (shortage > EPSILON) writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "ingredient", quantity: -shortage, movementType: "transfer_in_shrinkage", reason: "Ingredient short received in transit", extra: { ingredientId: item.ingredientId, ingredientName: item.ingredientName, unitCost: item.unitCost, totalCost: fixed(shortage * item.unitCost, 2) } }));
                finalizedItems.push({ ...item, receivedQuantity: accepted, shortageQuantity: shortage });
            }
        }
        if (Object.keys(branchReservationUpdates).length) {
            tx.update(branchRef, branchReservationUpdates);
        }
        for (const record of orders.values()) {
            if (!record.snap.exists) continue;
            const updates = {
                fulfillmentV2: writePlan(record.orderData, record.lines),
                lastUpdated: now,
            };
            for (const [menuItemId, receivedQty] of Object.entries(record.transferredByMenuItem)) {
                updates[`transferredPortions.${menuItemId}`] = ctx.FieldValue.increment(receivedQty);
            }
            tx.update(record.ref, updates);
        }
        const finalStatus = hasVariance ? "received_with_variance" : "received";
        tx.update(transferRef, { status: finalStatus, items: finalizedItems, receivedBy: actor.name, receivedByUid: actor.uid, receivedAt: now, receiveNotes: clean(data.notes, 1000), lastStatusChangedAt: now, updatedAt: now, receiveOperationId: operationId, hasDiscrepancy: hasVariance });
        result = { transferId, status: finalStatus, hasDiscrepancy: hasVariance };
        writeOperation(tx, opRef, { type: "ck.receive.v2", operationId, actor, branchIds: transfer.branchIds || [], result });
    });
    return result;
}

async function cancelTransfer(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "ckCancelTransferV2");
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "ckCancelTransferV2");
    const transferId = clean(data.transferId, 180);
    const opRef = operationRef(ctx, operationId);
    const transferRef = ctx.db.collection(COLLECTIONS.transfers).doc(transferId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const snap = await tx.get(transferRef);
        if (!snap.exists) throw new ctx.HttpsError("not-found", "Transfer not found.", { reason: "transfer_not_found" });
        const transfer = { id: snap.id, ...(snap.data() || {}) };
        assertBranchAccess(ctx, staffData, transfer.branchIds || [], "ckCancelTransferV2");
        if (transfer.status === "cancelled") { result = { transferId, status: "cancelled", alreadyHandled: true }; writeOperation(tx, opRef, { type: "ck.cancel.v2", operationId, actor, branchIds: transfer.branchIds || [], result }); return; }
        if (["received", "received_with_variance"].includes(transfer.status)) throw new ctx.HttpsError("failed-precondition", "Received transfers require a reversal or disposition; they cannot be cancelled.", { reason: "transfer_already_received" });
        const items = normalizedItems(transfer.items);
        const orderRefs = new Map();
        for (const item of items.filter((item) => item.itemType === "dish" && item.bulkOrderId)) {
            const ref = bulkOrderRef(ctx, transfer.destinationBranchId, item.bulkOrderId);
            if (!orderRefs.has(ref.path)) orderRefs.set(ref.path, { ref, snap: await tx.get(ref) });
        }
        // Firestore transactions require every read before the first write.
        const menuSnaps = new Map();
        const transitLots = new Map();
        const ingredientSnaps = new Map();
        if (transfer.status === "in_transit") {
            for (const item of items) {
                if (item.itemType === "dish") {
                    if (!menuSnaps.has(item.menuItemId)) {
                        menuSnaps.set(item.menuItemId, await tx.get(ctx.db.collection(COLLECTIONS.menuItems).doc(item.menuItemId)));
                    }
                    transitLots.set(item.transferItemId, await tx.get(ctx.db.collection(COLLECTIONS.lots).where("transferId", "==", transferId).where("transferItemId", "==", item.transferItemId).where("state", "==", "in_transit")));
                } else if (!ingredientSnaps.has(item.ingredientId)) {
                    ingredientSnaps.set(item.ingredientId, await tx.get(ctx.db.collection(COLLECTIONS.ingredients).doc(item.ingredientId)));
                }
            }
        }
        const now = new Date();
        if (transfer.status === "in_transit") {
            for (const item of items) {
                if (item.itemType === "dish") {
                    const menuSnap = menuSnaps.get(item.menuItemId);
                    if (menuSnap?.exists) {
                        const menu = menuSnap.data() || {};
                        const before = currentPortionStock(menu, transfer.sourceBranchId);
                        tx.update(menuSnap.ref, { [path(transfer.sourceBranchId, "pos_sale")]: fixed(before + item.quantity), updatedAt: now });
                    }
                    const transit = transitLots.get(item.transferItemId);
                    for (const lot of (transit?.docs || [])) tx.update(lot.ref, { quantity: 0, state: "depleted", cancelledAt: now, updatedAt: now });
                    writeMovement(ctx, tx, movementBase({ branchId: transfer.sourceBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: item.quantity, movementType: "dish_transfer_cancelled_return", reason: clean(data.reason || "In-transit transfer cancelled", 500), extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId } }));
                } else {
                    const ingSnap = ingredientSnaps.get(item.ingredientId);
                    if (ingSnap?.exists) {
                        const ing = ingSnap.data() || {};
                        tx.update(ingSnap.ref, {
                            [`branchStocks.${transfer.sourceBranchId}`]: fixed(qty(asMap(ing.branchStocks)[transfer.sourceBranchId]) + item.quantity),
                            [`branchInTransitStocks.${transfer.destinationBranchId}`]: fixed(Math.max(0, qty(asMap(ing.branchInTransitStocks)[transfer.destinationBranchId]) - item.quantity)),
                            updatedAt: now,
                        });
                    }
                }
            }
        }
        for (const record of orderRefs.values()) {
            if (!record.snap.exists) continue;
            const order = record.snap.data() || {};
            const lines = planLines(order);
            for (const item of items.filter((entry) => entry.itemType === "dish" && entry.bulkOrderId === record.ref.id)) {
                const line = lines.find((entry) => clean(entry.lineId, 180) === item.bulkOrderLineId);
                if (line) line.plannedTransferQty = fixed(Math.max(0, qty(line.plannedTransferQty) - item.quantity));
            }
            tx.update(record.ref, { fulfillmentV2: writePlan(order, lines), lastUpdated: now });
        }
        tx.update(transferRef, { status: "cancelled", cancelledBy: actor.name, cancelledByUid: actor.uid, cancelledAt: now, cancellationReason: clean(data.reason || "Cancelled", 500), lastStatusChangedAt: now, updatedAt: now, cancelOperationId: operationId });
        result = { transferId, status: "cancelled" };
        writeOperation(tx, opRef, { type: "ck.cancel.v2", operationId, actor, branchIds: transfer.branchIds || [], result });
    });
    return result;
}

async function fulfillBulkOrder(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "bulkFulfillOrderV2");
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "bulkFulfillOrderV2");
    const branchId = clean(data.branchId, 180);
    const bulkOrderId = clean(data.bulkOrderId, 180);
    const allowVariance = data.allowVariance === true;
    const varianceReason = clean(data.varianceReason, 500);
    if (allowVariance) {
        assertManager(actor, "bulkFulfillOrderV2_variance", ctx.HttpsError);
    }
    assertBranchAccess(ctx, staffData, [branchId], "bulkFulfillOrderV2");
    const opRef = operationRef(ctx, operationId);
    const orderRef = bulkOrderRef(ctx, branchId, bulkOrderId);
    const branchRef = ctx.db.collection(COLLECTIONS.branches).doc(branchId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const [orderSnap, branchSnap] = await Promise.all([tx.get(orderRef), tx.get(branchRef)]);
        if (!orderSnap.exists) throw new ctx.HttpsError("not-found", "Bulk order not found.", { reason: "bulk_order_not_found" });
        const order = orderSnap.data() || {};
        if (order.status === "fulfilled") { result = { bulkOrderId, orderId: clean(order.fulfilledOrderId, 180), alreadyHandled: true }; writeOperation(tx, opRef, { type: "bulk.fulfill.v2", operationId, actor, branchIds: [branchId], result }); return; }
        if (!ACTIVE_BULK_STATUS.has(clean(order.status).toLowerCase())) throw new ctx.HttpsError("failed-precondition", "Only confirmed bulk orders can be fulfilled.", { reason: "bulk_order_not_active" });
        const lines = planLines(order);
        if (!lines.length) throw new ctx.HttpsError("failed-precondition", "This order does not have a V2 fulfillment plan. Run migration before fulfillment.", { reason: "missing_fulfillment_plan" });
        const allocationSnaps = await tx.get(ctx.db.collection(COLLECTIONS.lots).where("branchId", "==", branchId).where("state", "==", "allocated").where("bulkOrderId", "==", bulkOrderId));
        const menuSnaps = new Map();
        for (const line of lines) {
            const menuItemId = clean(line.menuItemId, 180);
            if (menuItemId && !menuSnaps.has(menuItemId)) {
                menuSnaps.set(menuItemId, await tx.get(ctx.db.collection(COLLECTIONS.menuItems).doc(menuItemId)));
            }
        }
        const lotsByLine = new Map();
        const lotsByMenuItem = new Map();
        for (const lot of allocationSnaps.docs) {
            const lotData = lot.data() || {};
            if (isExpired(lotData.expiresAt)) continue;
            const key = clean(lotData.bulkOrderLineId, 180);
            if (key) {
                lotsByLine.set(key, [...(lotsByLine.get(key) || []), lot]);
            }
            const itemKey = clean(lotData.menuItemId, 180);
            if (itemKey) {
                lotsByMenuItem.set(itemKey, [...(lotsByMenuItem.get(itemKey) || []), lot]);
            }
        }
        const ingredientNeeds = new Map();
        const fulfillPlan = [];
        const discrepancies = [];
        for (const line of lines) {
            const ordered = qty(line.orderedQty ?? line.quantity);
            const lineLots = lotsByLine.get(clean(line.lineId, 180)) ||
                lotsByMenuItem.get(clean(line.menuItemId, 180)) ||
                [];
            const allocation = allocateLots(lineLots, ordered, new Date());
            const portionsNeededAfterLots = allocation.remaining;

            // Check if local branch has prepared/sellable dish portions in pos_sale
            const menuItemId = clean(line.menuItemId, 180);
            const menuSnap = menuSnaps.get(menuItemId);
            const menuData = menuSnap?.exists ? (menuSnap.data() || {}) : {};
            const availablePosStock = portionPool(menuData, branchId, "pos_sale");
            const dishPortionsFromLocal = Math.min(portionsNeededAfterLots, availablePosStock);
            const rawPortions = fixed(portionsNeededAfterLots - dishPortionsFromLocal);

            const expectedRaw = openRawPortions(line);
            if (rawPortions > expectedRaw + EPSILON) {
                const shortage = fixed(rawPortions - expectedRaw);
                if (!allowVariance) {
                    throw new ctx.HttpsError("failed-precondition", `Bulk order is short for ${clean(line.menuItemName || line.menuItemId, 180)}. Allocate or produce ${shortage} more portions.`, { reason: "bulk_line_shortage", lineId: line.lineId, required: ordered, allocated: fixed(ordered - portionsNeededAfterLots), localDishUsed: dishPortionsFromLocal, localRawAvailable: expectedRaw, shortage });
                }
                discrepancies.push({
                    type: "dish_shortage",
                    lineId: line.lineId,
                    menuItemId: line.menuItemId,
                    menuItemName: line.menuItemName,
                    shortageQuantity: shortage,
                });
            }
            for (const claim of lineClaims(line)) {
                if (claim.isDeferred === true && !allowVariance) throw new ctx.HttpsError("failed-precondition", "Deferred ingredient procurement must be resolved before fulfillment.", { reason: "deferred_claim_unresolved", ingredientId: claim.ingredientId });
                const perPortion = qty(claim.quantityPerPortion ?? qty(claim.totalQty) / Math.max(1, ordered));
                const needed = fixed(perPortion * Math.min(rawPortions, expectedRaw));
                if (needed > EPSILON) ingredientNeeds.set(clean(claim.ingredientId, 180), { claim, quantity: fixed(qty(ingredientNeeds.get(clean(claim.ingredientId, 180))?.quantity) + needed) });
            }
            fulfillPlan.push({
                line,
                allocated: allocation.allocations,
                allocatedQty: fixed(ordered - portionsNeededAfterLots),
                dishPortionsFromLocal,
                rawPortions,
            });
        }
        const ingredientSnaps = new Map();
        for (const ingredientId of ingredientNeeds.keys()) ingredientSnaps.set(ingredientId, await tx.get(ctx.db.collection(COLLECTIONS.ingredients).doc(ingredientId)));
        const branchData = branchSnap.data() || {};
        const reserveMap = asMap(branchData.bulkIngredientReservations);
        for (const [ingredientId, need] of ingredientNeeds) {
            const snap = ingredientSnaps.get(ingredientId);
            if (!snap?.exists) {
                if (!allowVariance) throw new ctx.HttpsError("not-found", "A recipe ingredient no longer exists.", { reason: "ingredient_not_found", ingredientId });
                continue;
            }
            const ingredient = snap.data() || {};
            const available = qty(asMap(ingredient.branchStocks)[branchId]);
            const reserved = qty(reserveMap[ingredientId]);
            if (available + EPSILON < need.quantity) {
                const shortage = fixed(need.quantity - available);
                if (!allowVariance) {
                    throw new ctx.HttpsError("failed-precondition", `Insufficient stock for ${clean(ingredient.name || ingredientId, 180)}. Available: ${available}, Required: ${need.quantity}.`, { reason: "reserved_ingredient_shortage", ingredientId, required: need.quantity, available, reserved, shortage });
                }
                discrepancies.push({
                    type: "ingredient_shortage",
                    ingredientId,
                    ingredientName: clean(ingredient.name || ingredientId, 180),
                    requiredQuantity: need.quantity,
                    availableQuantity: available,
                    reservedQuantity: reserved,
                    shortageQuantity: shortage,
                });
            }
        }
        const estimatedWrites = 5 + fulfillPlan.reduce((count, row) => count + row.allocated.length * 2, 0) + fulfillPlan.length * 2 + ingredientNeeds.size * 2 + discrepancies.length;
        if (estimatedWrites > MAX_TRANSACTION_WRITES) throw new ctx.HttpsError("resource-exhausted", "This bulk order exceeds the safe atomic fulfillment limit. Split it before fulfillment.", { reason: "transaction_write_budget_exceeded" });
        const now = new Date();
        const posOrderRef = ctx.db.collection(COLLECTIONS.orders).doc(cleanId(`bulk_${bulkOrderId}`, "bulk_order"));
        const existingPos = await tx.get(posOrderRef);
        if (existingPos.exists) { result = { bulkOrderId, orderId: posOrderRef.id, alreadyHandled: true }; writeOperation(tx, opRef, { type: "bulk.fulfill.v2", operationId, actor, branchIds: [branchId], result }); return; }
        for (const row of fulfillPlan) {
            for (const allocation of row.allocated) {
                const lot = allocation.data || {};
                const remaining = fixed(qty(lot.quantity) - allocation.quantity);
                tx.update(allocation.ref, { quantity: remaining, state: remaining <= EPSILON ? "consumed" : "allocated", consumedAt: remaining <= EPSILON ? now : null, updatedAt: now });
                writeMovement(ctx, tx, movementBase({ branchId, sourceBranchId: branchId, destinationBranchId: branchId, transfer: null, actor, operationId, itemType: "dish", quantity: -allocation.quantity, movementType: "bulk_order_dish_consumption", reason: `Bulk-order fulfillment ${bulkOrderId}`, extra: { menuItemId: row.line.menuItemId, itemName: row.line.menuItemName, bulkOrderId, bulkOrderLineId: row.line.lineId, lotId: allocation.id, unitCost: qty(lot.unitCost), totalCost: fixed(allocation.quantity * qty(lot.unitCost), 2) } }));
            }
            row.line.consumedAllocatedQty = fixed(qty(row.line.consumedAllocatedQty) + row.allocatedQty);
            row.line.consumedLocalDishQty = fixed(qty(row.line.consumedLocalDishQty) + row.dishPortionsFromLocal);
            row.line.rawConsumedQty = fixed(qty(row.line.rawConsumedQty) + row.rawPortions);

            const menuItemId = clean(row.line.menuItemId, 180);
            const menuSnap = menuSnaps.get(menuItemId);
            if (menuSnap?.exists) {
                const menuUpdates = {
                    [path(branchId, "bulk_order", bulkOrderId)]: ctx.FieldValue.delete(),
                    updatedAt: now,
                };
                if (row.dishPortionsFromLocal > EPSILON) {
                    const currentPos = portionPool(menuSnap.data() || {}, branchId, "pos_sale");
                    menuUpdates[path(branchId, "pos_sale")] = fixed(Math.max(0, currentPos - row.dishPortionsFromLocal));
                    writeMovement(ctx, tx, movementBase({
                        branchId,
                        sourceBranchId: branchId,
                        destinationBranchId: branchId,
                        transfer: null,
                        actor,
                        operationId,
                        itemType: "dish",
                        quantity: -row.dishPortionsFromLocal,
                        movementType: "bulk_order_dish_consumption",
                        reason: `Bulk-order fulfillment ${bulkOrderId} (consumed from local prepared dish stock)`,
                        extra: {
                            menuItemId: row.line.menuItemId,
                            itemName: row.line.menuItemName,
                            bulkOrderId,
                            bulkOrderLineId: row.line.lineId,
                            unitCost: qty(menuSnap.data()?.dishCost),
                            totalCost: fixed(row.dishPortionsFromLocal * qty(menuSnap.data()?.dishCost), 2),
                        },
                    }));
                }
                tx.update(menuSnap.ref, menuUpdates);
            }
        }
        const branchUpdates = {};
        for (const [ingredientId, need] of ingredientNeeds) {
            const snap = ingredientSnaps.get(ingredientId);
            if (!snap?.exists) continue;
            const ingredient = snap.data() || {};
            const before = qty(asMap(ingredient.branchStocks)[branchId]);
            const deduction = Math.min(before, need.quantity);
            if (deduction > EPSILON) {
                tx.update(snap.ref, { [`branchStocks.${branchId}`]: fixed(before - deduction), updatedAt: now });
                branchUpdates[`bulkIngredientReservations.${ingredientId}`] = fixed(Math.max(0, qty(reserveMap[ingredientId]) - deduction));
                writeMovement(ctx, tx, movementBase({ branchId, sourceBranchId: branchId, destinationBranchId: branchId, transfer: null, actor, operationId, itemType: "ingredient", quantity: -deduction, movementType: "bulk_order_raw_consumption", reason: `Bulk-order fulfillment ${bulkOrderId}`, extra: { ingredientId, ingredientName: need.claim.ingredientName, bulkOrderId, unit: need.claim.unit } }));
            }
        }
        if (Object.keys(branchUpdates).length) tx.update(branchRef, branchUpdates);

        for (const disc of discrepancies) {
            writeMovement(ctx, tx, movementBase({
                branchId,
                sourceBranchId: branchId,
                destinationBranchId: branchId,
                transfer: null,
                actor,
                operationId,
                itemType: disc.type === "dish_shortage" ? "dish" : "ingredient",
                quantity: -disc.shortageQuantity,
                movementType: "unreconciled_bulk_variance",
                reason: `Manager override variance fulfillment for bulk order ${bulkOrderId}: ${varianceReason || "Discrepancy authorized by manager"}`,
                extra: { bulkOrderId, ...disc },
            }));
        }

        const posItems = lines.map((line) => ({ menuItemId: line.menuItemId, itemId: line.menuItemId, productId: line.menuItemId, name: line.menuItemName, quantity: qty(line.orderedQty ?? line.quantity), price: qty(line.unitPrice), total: fixed(qty(line.orderedQty ?? line.quantity) * qty(line.unitPrice), 2), bulkOrderLineId: line.lineId }));
        const allPrepared = fulfillPlan.every((row) => row.rawPortions <= EPSILON);

        const paymentData = asMap(data.payment);
        const hasPayment = Object.keys(paymentData).length > 0;
        const additionalPaid = hasPayment ? qty(paymentData.appliedAmount ?? paymentData.amount ?? paymentData.total) : 0;
        const priorPaid = qty(order.paidAmount ?? order.advanceDeposit);
        const totalPaid = fixed(priorPaid + additionalPaid);
        const orderTotal = qty(order.totalAmount);
        const balanceDue = Math.max(0, fixed(orderTotal - totalPaid));
        const paymentStatus = balanceDue <= EPSILON ? "paid" : (totalPaid > EPSILON ? "partial" : "unpaid");

        const mergedPaymentHistory = [...asList(order.paymentHistory)];
        if (hasPayment && additionalPaid > EPSILON) {
            mergedPaymentHistory.push({
                type: "fulfillment_settlement",
                method: clean(paymentData.method || paymentData.paymentMethod || "card", 40),
                amount: additionalPaid,
                appliedAmount: additionalPaid,
                recordedBy: actor.name,
                operationId,
                timestamp: now,
                createdAt: now,
            });
        }

        tx.set(posOrderRef, {
            branchIds: [branchId],
            source: "pos",
            orderSource: "pos",
            status: allPrepared ? "prepared" : "pending",
            orderStatus: allPrepared ? "prepared" : "pending",
            bulkOrderId,
            eventName: clean(order.eventName, 180),
            customerName: clean(order.customerName, 180),
            customerPhone: clean(order.customerPhone, 80),
            items: posItems,
            subtotal: qty(order.totalAmount),
            totalAmount: orderTotal,
            paidAmount: totalPaid,
            balanceDue,
            paymentStatus,
            paymentHistory: mergedPaymentHistory,
            paymentMethod: hasPayment ? clean(paymentData.method || paymentData.paymentMethod || "card", 40) : (totalPaid >= orderTotal ? "advance_deposit" : "split"),
            inventoryDeducted: true,
            inventoryDeductedAt: now,
            inventoryDeductionStatus: discrepancies.length ? "completed_with_variance" : "completed_v2",
            ...(discrepancies.length ? {
                hasDiscrepancy: true,
                discrepancies,
                varianceApprovedBy: actor.name,
                varianceReason: varianceReason || "Manager override",
            } : {}),
            createdAt: now,
            updatedAt: now,
            fulfillmentOperationId: operationId,
        });
        tx.update(orderRef, {
            status: "fulfilled",
            fulfilledAt: now,
            fulfilledOrderId: posOrderRef.id,
            paidAmount: totalPaid,
            balanceDue,
            paymentStatus,
            paymentHistory: mergedPaymentHistory,
            fulfillmentV2: writePlan(order, lines),
            lastUpdated: now,
            fulfillmentOperationId: operationId,
            ...(discrepancies.length ? {
                hasFulfillmentVariance: true,
                fulfillmentDiscrepancies: discrepancies,
                varianceApprovedBy: actor.name,
                varianceReason: varianceReason || "Manager override",
            } : {}),
        });
        result = { bulkOrderId, orderId: posOrderRef.id, status: "fulfilled", hasDiscrepancy: discrepancies.length > 0, discrepancies };
        writeOperation(tx, opRef, { type: "bulk.fulfill.v2", operationId, actor, branchIds: [branchId], result });
    });
    return result;
}

async function resolveCancellation(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "resolveBulkCancellationV2");
    assertManager(actor, "resolveBulkCancellationV2", ctx.HttpsError);
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "resolveBulkCancellationV2");
    const branchId = clean(data.branchId, 180);
    const bulkOrderId = clean(data.bulkOrderId, 180);
    const disposition = clean(data.disposition, 80);
    if (!["return_to_pos", "waste"].includes(disposition)) throw new ctx.HttpsError("invalid-argument", "Choose return_to_pos or waste.", { reason: "invalid_cancellation_disposition" });
    assertBranchAccess(ctx, staffData, [branchId], "resolveBulkCancellationV2");
    const opRef = operationRef(ctx, operationId);
    const orderRef = bulkOrderRef(ctx, branchId, bulkOrderId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const orderSnap = await tx.get(orderRef);
        if (!orderSnap.exists || clean(orderSnap.data()?.status).toLowerCase() !== "cancelled") throw new ctx.HttpsError("failed-precondition", "Only a cancelled bulk order can be disposed.", { reason: "bulk_order_not_cancelled" });
        const lots = await tx.get(ctx.db.collection(COLLECTIONS.lots).where("branchId", "==", branchId).where("state", "==", "allocated").where("bulkOrderId", "==", bulkOrderId));
        const menuSnaps = new Map();
        for (const lotSnap of lots.docs) {
            const menuItemId = clean(lotSnap.data()?.menuItemId, 180);
            if (menuItemId && !menuSnaps.has(menuItemId)) {
                menuSnaps.set(menuItemId, await tx.get(ctx.db.collection(COLLECTIONS.menuItems).doc(menuItemId)));
            }
        }
        const now = new Date();
        let quantity = 0;
        for (const lotSnap of lots.docs) {
            const lot = lotSnap.data() || {};
            const amount = qty(lot.quantity);
            if (amount <= EPSILON) continue;
            const expired = isExpired(lot.expiresAt, now);
            const effectiveDisposition = expired ? "waste" : disposition;
            tx.update(lotSnap.ref, { state: effectiveDisposition === "return_to_pos" ? "available" : "wasted", bulkOrderId: null, bulkOrderLineId: null, quantity: amount, disposition: effectiveDisposition, disposedAt: now, disposedBy: actor.name, updatedAt: now });
            if (effectiveDisposition === "return_to_pos") {
                const menuSnap = menuSnaps.get(clean(lot.menuItemId, 180));
                if (menuSnap?.exists) tx.update(menuSnap.ref, {
                    [path(branchId, "bulk_order", bulkOrderId)]: ctx.FieldValue.increment(-amount),
                    [path(branchId, "pos_sale")]: ctx.FieldValue.increment(amount),
                    updatedAt: now,
                });
            } else {
                const menuSnap = menuSnaps.get(clean(lot.menuItemId, 180));
                if (menuSnap?.exists) tx.update(menuSnap.ref, {
                    [path(branchId, "bulk_order", bulkOrderId)]: ctx.FieldValue.increment(-amount),
                    updatedAt: now,
                });
            }
            if (effectiveDisposition !== "return_to_pos") {
                tx.set(ctx.db.collection(COLLECTIONS.waste).doc(), { branchIds: [branchId], itemType: "dish", itemId: lot.menuItemId, itemName: lot.menuItemName, quantity: amount, unit: lot.unit || "portions", reason: expired ? "expired" : "bulk_order_cancelled", reasonNote: `Bulk order ${bulkOrderId} disposition`, unitCost: qty(lot.unitCost), estimatedLoss: fixed(amount * qty(lot.unitCost), 2), recordedBy: actor.name, wasteDate: now, createdAt: now, updatedAt: now });
            }
            writeMovement(ctx, tx, movementBase({ branchId, sourceBranchId: branchId, destinationBranchId: branchId, transfer: null, actor, operationId, itemType: "dish", quantity: effectiveDisposition === "return_to_pos" ? amount : -amount, movementType: effectiveDisposition === "return_to_pos" ? "bulk_allocation_released" : "bulk_allocation_wasted", reason: `Cancelled bulk order disposition: ${effectiveDisposition}`, extra: { menuItemId: lot.menuItemId, itemName: lot.menuItemName, bulkOrderId, lotId: lotSnap.id, unitCost: qty(lot.unitCost), totalCost: fixed(amount * qty(lot.unitCost), 2) } }));
            quantity = fixed(quantity + amount);
        }
        tx.update(orderRef, { cancellationDisposition: disposition, cancellationDispositionBy: actor.name, cancellationDispositionAt: now, lastUpdated: now });
        result = { bulkOrderId, disposition, quantity };
        writeOperation(tx, opRef, { type: "bulk.cancel.resolve.v2", operationId, actor, branchIds: [branchId], result });
    });
    return result;
}

async function cancelBulkOrder(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "bulkCancelOrderV2");
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "bulkCancelOrderV2");
    const branchId = clean(data.branchId, 180);
    const bulkOrderId = clean(data.bulkOrderId, 180);
    const reason = clean(data.reason || "Cancelled from bulk order workflow", 500);
    assertBranchAccess(ctx, staffData, [branchId], "bulkCancelOrderV2");
    const opRef = operationRef(ctx, operationId);
    const orderRef = bulkOrderRef(ctx, branchId, bulkOrderId);
    const branchRef = ctx.db.collection(COLLECTIONS.branches).doc(branchId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const [orderSnap, branchSnap] = await Promise.all([tx.get(orderRef), tx.get(branchRef)]);
        if (!orderSnap.exists) throw new ctx.HttpsError("not-found", "Bulk order not found.", { reason: "bulk_order_not_found" });
        const order = orderSnap.data() || {};
        if (clean(order.status).toLowerCase() === "fulfilled") throw new ctx.HttpsError("failed-precondition", "A fulfilled bulk order must be reversed through the POS cancellation workflow.", { reason: "bulk_order_already_fulfilled" });
        if (clean(order.status).toLowerCase() === "cancelled") {
            result = { bulkOrderId, status: "cancelled", alreadyHandled: true, requiresDisposition: order.cancellationDisposition == null };
            writeOperation(tx, opRef, { type: "bulk.cancel.v2", operationId, actor, branchIds: [branchId], result });
            return;
        }
        const lines = planLines(order);
        if (!lines.length) throw new ctx.HttpsError("failed-precondition", "This order has no V2 fulfillment plan. Migrate it before cancelling.", { reason: "missing_fulfillment_plan" });
        const allocatedLots = await tx.get(ctx.db.collection(COLLECTIONS.lots).where("branchId", "==", branchId).where("state", "==", "allocated").where("bulkOrderId", "==", bulkOrderId));
        const branch = branchSnap.data() || {};
        const reserves = asMap(branch.bulkIngredientReservations);
        const releaseByIngredient = new Map();
        for (const line of lines) {
            const rawPortions = openRawPortions(line);
            for (const claim of lineClaims(line)) {
                if (claim.isDeferred === true) continue;
                const perPortion = qty(claim.quantityPerPortion ?? qty(claim.totalQty) / Math.max(1, qty(line.orderedQty ?? line.quantity)));
                const release = fixed(perPortion * rawPortions);
                releaseByIngredient.set(clean(claim.ingredientId, 180), fixed(qty(releaseByIngredient.get(clean(claim.ingredientId, 180))) + release));
            }
        }
        const branchUpdates = {};
        for (const [ingredientId, release] of releaseByIngredient) {
            branchUpdates[`bulkIngredientReservations.${ingredientId}`] = fixed(Math.max(0, qty(reserves[ingredientId]) - release));
        }
        if (Object.keys(branchUpdates).length) tx.update(branchRef, branchUpdates);
        const needsDisposition = allocatedLots.docs.some((lot) => qty(lot.data()?.quantity) > EPSILON);
        const now = new Date();
        tx.update(orderRef, {
            status: "cancelled",
            cancelledAt: now,
            cancelledBy: actor.name,
            cancellationReason: reason,
            cancellationSource: "bulk_v2",
            cancellationDispositionRequired: needsDisposition,
            cancellationDisposition: needsDisposition ? null : "not_required",
            lastUpdated: now,
            fulfillmentV2: writePlan(order, lines),
        });
        result = { bulkOrderId, status: "cancelled", requiresDisposition: needsDisposition };
        writeOperation(tx, opRef, { type: "bulk.cancel.v2", operationId, actor, branchIds: [branchId], result });
    });
    return result;
}

async function amendBulkOrder(ctx, request) {
    const { staffData, actor } = await requireStaff(ctx, request, "bulkAmendOrderV2");
    assertManager(actor, "bulkAmendOrderV2", ctx.HttpsError);
    const data = asMap(request.data);
    const operationId = requireOperationId(data.operationId, ctx.HttpsError, "bulkAmendOrderV2");
    const branchId = clean(data.branchId, 180);
    const bulkOrderId = clean(data.bulkOrderId, 180);
    const reason = clean(data.reason, 500);
    if (!reason) throw new ctx.HttpsError("invalid-argument", "An amendment reason is required.", { reason: "missing_amendment_reason" });
    assertBranchAccess(ctx, staffData, [branchId], "bulkAmendOrderV2");
    const requested = new Map(asList(data.lines).map((row) => [clean(asMap(row).lineId, 180), qty(asMap(row).quantity)]));
    const opRef = operationRef(ctx, operationId);
    const orderRef = bulkOrderRef(ctx, branchId, bulkOrderId);
    let result;
    await ctx.db.runTransaction(async (tx) => {
        const prior = await tx.get(opRef);
        const priorResult = completedOperation(prior);
        if (priorResult) { result = priorResult; return; }
        const branchRef = ctx.db.collection(COLLECTIONS.branches).doc(branchId);
        const [snap, branchSnap] = await Promise.all([tx.get(orderRef), tx.get(branchRef)]);
        if (!snap.exists) throw new ctx.HttpsError("not-found", "Bulk order not found.", { reason: "bulk_order_not_found" });
        const order = snap.data() || {};
        if (!ACTIVE_BULK_STATUS.has(clean(order.status).toLowerCase())) throw new ctx.HttpsError("failed-precondition", "Only confirmed bulk orders can be amended.", { reason: "bulk_order_not_active" });
        const branchData = branchSnap.data() || {};
        const reserves = asMap(branchData.bulkIngredientReservations);
        const branchUpdates = {};

        const lines = planLines(order);
        for (const line of lines) {
            const proposed = requested.get(clean(line.lineId, 180));
            if (proposed === undefined) continue;
            const committed = qty(line.plannedTransferQty) + qty(line.receivedQty) + qty(line.localProducedQty) + qty(line.rawConsumedQty);
            if (proposed + EPSILON < committed) throw new ctx.HttpsError("failed-precondition", "A line cannot be reduced below dispatched, received, produced, or consumed quantity.", { reason: "amendment_below_committed_quantity", lineId: line.lineId, committed });
            
            const oldOrdered = qty(line.orderedQty ?? line.quantity);
            const delta = fixed(proposed - oldOrdered);
            if (Math.abs(delta) > EPSILON) {
                for (const claim of lineClaims(line)) {
                    if (claim.isDeferred === true) continue;
                    const perPortion = qty(claim.quantityPerPortion ?? (qty(claim.totalQty) / Math.max(1, oldOrdered)));
                    const ingDelta = fixed(perPortion * delta);
                    const currentRes = qty(reserves[claim.ingredientId]);
                    const newRes = fixed(Math.max(0, currentRes + ingDelta));
                    reserves[claim.ingredientId] = newRes;
                    branchUpdates[`bulkIngredientReservations.${claim.ingredientId}`] = newRes;
                }
            }

            line.orderedQty = fixed(proposed);
            line.quantity = fixed(proposed);
        }

        if (Object.keys(branchUpdates).length) {
            tx.update(branchRef, branchUpdates);
        }

        tx.update(orderRef, { fulfillmentV2: writePlan(order, lines), amendmentHistory: ctx.FieldValue.arrayUnion([{ operationId, reason, actor: actor.name, at: new Date() }]), lastUpdated: new Date() });
        result = { bulkOrderId, amended: true };
        writeOperation(tx, opRef, { type: "bulk.amend.v2", operationId, actor, branchIds: [branchId], result });
    });
    return result;
}

function registerCentralKitchenV2(exports, ctx) {
    callable(ctx, exports, "bulkSearchFulfillmentTargets", (request) => searchTargets(ctx, request));
    callable(ctx, exports, "ckCreateTransferV2", (request) => createTransfer(ctx, request));
    callable(ctx, exports, "ckDispatchTransferV2", (request) => dispatchTransfer(ctx, request));
    callable(ctx, exports, "ckReceiveTransferV2", (request) => receiveTransfer(ctx, request));
    callable(ctx, exports, "ckCancelTransferV2", (request) => cancelTransfer(ctx, request));
    callable(ctx, exports, "bulkFulfillOrderV2", (request) => fulfillBulkOrder(ctx, request));
    callable(ctx, exports, "bulkCancelOrderV2", (request) => cancelBulkOrder(ctx, request));
    callable(ctx, exports, "resolveBulkCancellationV2", (request) => resolveCancellation(ctx, request));
    callable(ctx, exports, "bulkAmendOrderV2", (request) => amendBulkOrder(ctx, request));
}

module.exports = {
    registerCentralKitchenV2,
    __test: { normalizedItems, availableLineCapacity, openRawPortions, releaseRawClaims, consumeIngredientBatches, restoreIngredientBatches },
};
