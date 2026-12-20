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

function globalAdminRole(role) {
    return ["dev_admin", "devadmin", "super_admin", "superadmin", "admin"].includes(clean(role).toLowerCase());
}

function managerRole(role) {
    return [...["dev_admin", "devadmin", "super_admin", "superadmin", "admin"], "branch_admin", "branchadmin", "branch_manager", "branchmanager", "manager"].includes(clean(role).toLowerCase());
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

function assertBranchAccess(ctx, staffData, branchIds, action, options = {}) {
    const requested = ctx.normalizeIdList(branchIds);
    if (!requested.length) {
        throw new ctx.HttpsError("invalid-argument", "A branch is required.", { reason: "missing_branch", action });
    }
    const role = ctx.normalizeStaffRole(staffData.role || staffData.staffType || "");
    if (globalAdminRole(role)) return requested;
    const assigned = new Set(ctx.normalizeIdList([
        ...ctx.normalizeIdList(staffData.branchIds),
        ...ctx.normalizeIdList(staffData.assignedBranchIds),
        ...ctx.normalizeIdList(staffData.branchId),
        ...ctx.normalizeIdList(staffData.branch),
    ]));
    if (assigned.has("*") || assigned.has("all")) return requested;
    const requireAll = options?.mode === "all";
    const allowed = requireAll
        ? requested.every((branchId) => assigned.has(branchId))
        : requested.some((branchId) => assigned.has(branchId));
    if (!allowed) {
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

function receivedDetailFor(item, received, HttpsError) {
    const exact = received.find((row) => clean(row.transferItemId, 100) === item.transferItemId);
    const legacy = exact || received.find((row) => {
        const identifier = item.itemType === "dish" ? item.menuItemId : item.ingredientId;
        return clean(row.menuItemId || row.ingredientId, 180) === identifier;
    });
    const rawValue = legacy?.receivedQuantity ?? legacy?.quantity;
    let quantity = item.quantity;
    if (rawValue !== undefined && rawValue !== null && rawValue !== "") {
        const parsed = typeof rawValue === "number" ? rawValue : Number.parseFloat(String(rawValue).replace(/,/g, ""));
        if (!Number.isFinite(parsed) || parsed < 0) {
            if (HttpsError) {
                throw new HttpsError("invalid-argument", `Invalid received quantity for ${item.itemName || item.ingredientName || item.transferItemId}.`, { reason: "invalid_received_quantity", transferItemId: item.transferItemId });
            }
            quantity = 0;
        } else if (parsed > item.quantity + EPSILON) {
            if (HttpsError) {
                throw new HttpsError("invalid-argument", `Received quantity (${parsed}) cannot exceed dispatched quantity (${item.quantity}) for ${item.itemName || item.ingredientName || item.transferItemId}.`, { reason: "received_exceeds_dispatched", transferItemId: item.transferItemId, dispatched: item.quantity, received: parsed });
            }
            quantity = item.quantity;
        } else {
            quantity = Math.min(item.quantity, fixed(parsed));
        }
    }
    return {
        quantity: fixed(quantity),
        discrepancyReason: clean(legacy?.discrepancyReason || legacy?.reason, 300),
    };
}

function receivedQuantityFor(item, received) {
    return receivedDetailFor(item, received).quantity;
}

function callable(ctx, exports, name, handler) {
    const opts = { region: ctx.GCP_LOCATION, maxInstances: 10 };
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
        .where("status", "in", ["confirmed"]).limit(100).get();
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
    const transferType = clean(data.transferType || "production_distribution", 80);
    if (!sourceBranchId || !destinationBranchId || sourceBranchId === destinationBranchId) {
        throw new ctx.HttpsError("invalid-argument", "Choose different source and destination branches.", { reason: "invalid_transfer_branches" });
    }
    // Branch requests are initiated by the destination branch; dispatches/distributions by source.
    if (transferType === "branch_request") {
        assertBranchAccess(ctx, staffData, [destinationBranchId], "ckCreateTransferV2");
    } else {
        assertBranchAccess(ctx, staffData, [sourceBranchId], "ckCreateTransferV2");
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
            if (orderStatus !== "confirmed") {
                throw new ctx.HttpsError("failed-precondition", `Cannot transfer to a ${orderStatus || "non-confirmed"} bulk order. Confirm the bulk order first.`, { reason: "bulk_order_not_confirmed", bulkOrderId: item.bulkOrderId });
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
            transferType,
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
        assertBranchAccess(ctx, staffData, [transfer.sourceBranchId], "ckDispatchTransferV2");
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
        // Track running balances in-memory across duplicate menuItemId / ingredientId lines.
        const runningLotState = new Map();
        const runningMenuState = new Map();
        const runningIngredientState = new Map();
        for (const item of items) {
            if (item.itemType === "dish") {
                const menuSnap = menuSnaps.get(item.menuItemId);
                if (!menuSnap?.exists) throw new ctx.HttpsError("not-found", `Dish ${item.itemName || item.menuItemId} no longer exists.`, { reason: "menu_item_not_found" });
                const menu = menuSnap.data() || {};
                if (!runningMenuState.has(item.menuItemId)) {
                    const actualLots = lotSnaps.get(item.menuItemId) || [];
                    const actualAvailable = actualLots.reduce((sum, lot) => sum + qty(lot.data()?.quantity), 0);
                    const currentProjection = currentPortionStock(menu, transfer.sourceBranchId);
                    const virtualSnap = virtualSnaps.get(item.menuItemId);
                    const virtualRefObj = virtualSnap?.ref || virtualLotRef(ctx, transfer.sourceBranchId, item.menuItemId);
                    const virtualData = virtualSnap?.exists ? virtualSnap.data() || {} : {};
                    const virtualQuantity = Math.max(0, fixed(currentProjection - actualAvailable));
                    const candidateRefs = actualLots.map((lot) => {
                        const lotData = lot.data() || {};
                        runningLotState.set(lot.id, { ref: lot.ref, id: lot.id, data: { ...lotData }, remaining: qty(lotData.quantity) });
                        return lot.id;
                    });
                    if (virtualQuantity > EPSILON) {
                        const virtualId = virtualSnap?.id || virtualRefObj.id;
                        runningLotState.set(virtualId, {
                            ref: virtualRefObj,
                            id: virtualId,
                            data: { ...virtualData, unitCost: qty(virtualData.unitCost || menu.dishCost), state: "available", legacyProjection: true },
                            remaining: virtualQuantity,
                            isVirtual: true,
                        });
                        if (!candidateRefs.includes(virtualId)) candidateRefs.push(virtualId);
                    }
                    runningMenuState.set(item.menuItemId, {
                        menuSnap,
                        menu,
                        initialProjection: currentProjection,
                        totalDispatched: 0,
                        candidateLotIds: candidateRefs,
                    });
                }
                const menuState = runningMenuState.get(item.menuItemId);
                const candidates = menuState.candidateLotIds
                    .map((id) => runningLotState.get(id))
                    .filter((entry) => entry && entry.remaining > EPSILON)
                    .map((entry) => ({
                        id: entry.id,
                        ref: entry.ref,
                        data: () => ({ ...entry.data, quantity: entry.remaining }),
                    }));
                const allocation = allocateLots(candidates, item.quantity, now);
                if (allocation.remaining > EPSILON) {
                    throw new ctx.HttpsError(
                        "failed-precondition",
                        `Insufficient finished dish stock for ${item.itemName || menu.name || item.menuItemId}. Available: ${fixed(item.quantity - allocation.remaining)}, Required: ${item.quantity}. Produce stock before dispatching.`,
                        {
                            reason: "insufficient_dish_stock",
                            menuItemId: item.menuItemId,
                            available: fixed(item.quantity - allocation.remaining),
                            required: item.quantity,
                        },
                    );
                }
                for (const row of allocation.allocations) {
                    const tracked = runningLotState.get(row.id);
                    if (tracked) {
                        tracked.remaining = fixed(Math.max(0, tracked.remaining - row.quantity));
                        tracked.touched = true;
                    }
                }
                menuState.totalDispatched = fixed(menuState.totalDispatched + item.quantity);
                dishPlans.set(item.transferItemId, { item, menuSnap, menu, allocation: allocation.allocations });
            } else {
                const snap = ingredientSnaps.get(item.ingredientId);
                if (!snap?.exists) throw new ctx.HttpsError("not-found", `Ingredient ${item.ingredientName || item.ingredientId} no longer exists.`, { reason: "ingredient_not_found" });
                const ingredient = snap.data() || {};
                if (!runningIngredientState.has(item.ingredientId)) {
                    runningIngredientState.set(item.ingredientId, {
                        snap,
                        ingredient,
                        sourceStock: qty(asMap(ingredient.branchStocks)[transfer.sourceBranchId]),
                        destInTransit: qty(asMap(ingredient.branchInTransitStocks)[transfer.destinationBranchId]),
                        batches: ingredientBatches(ingredient, transfer.sourceBranchId),
                        batchesMutated: false,
                        isBatchManaged: ingredient.isPerishable === true || ingredientBatches(ingredient, transfer.sourceBranchId).length > 0,
                    });
                }
                const ingState = runningIngredientState.get(item.ingredientId);
                const consumed = ingState.isBatchManaged
                    ? consumeIngredientBatches(ingState.batches, item.quantity, now)
                    : { batches: ingState.batches, allocations: [], remaining: Math.max(0, fixed(item.quantity - ingState.sourceStock)) };
                const available = ingState.isBatchManaged ? fixed(item.quantity - consumed.remaining) : ingState.sourceStock;
                if (available + EPSILON < item.quantity) {
                    throw new ctx.HttpsError("failed-precondition", `Insufficient ingredient stock for ${item.ingredientName || item.ingredientId}.`, { reason: "insufficient_ingredient_stock", ingredientId: item.ingredientId });
                }
                ingState.sourceStock = fixed(Math.max(0, ingState.sourceStock - item.quantity));
                ingState.destInTransit = fixed(ingState.destInTransit + item.quantity);
                if (consumed.allocations.length) {
                    ingState.batches = consumed.batches;
                    ingState.batchesMutated = true;
                }
                ingredientPlans.set(item.transferItemId, { item, consumed });
            }
        }

        let estimatedWrites = 3 + items.length * 3 + runningMenuState.size + runningIngredientState.size;
        for (const plan of dishPlans.values()) estimatedWrites += plan.allocation.length * 2;
        if (estimatedWrites > MAX_TRANSACTION_WRITES) throw new ctx.HttpsError("resource-exhausted", "This transfer exceeds the safe atomic inventory limit. Split it into smaller transfers.", { reason: "transaction_write_budget_exceeded" });

        // Commit each mutated source lot exactly once with its final remaining balance.
        for (const tracked of runningLotState.values()) {
            if (!tracked.touched || !tracked.ref) continue;
            const after = fixed(tracked.remaining);
            tx.set(tracked.ref, {
                ...tracked.data,
                branchId: transfer.sourceBranchId,
                menuItemId: tracked.data.menuItemId || tracked.data.id,
                quantity: after,
                state: after <= EPSILON ? "depleted" : "available",
                updatedAt: now,
                ...(tracked.data.legacyProjection ? { legacyProjection: true } : {}),
            }, { merge: true });
        }

        const dispatchedItems = [];
        for (const plan of dishPlans.values()) {
            const { item, menu, allocation } = plan;
            const sourceLotAllocations = [];
            for (const allocationRow of allocation) {
                const lot = allocationRow.data || {};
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
            writeMovement(ctx, tx, movementBase({ branchId: transfer.sourceBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: -item.quantity, movementType: "dish_transfer_out", reason: `Dispatched finished dishes to ${transfer.destinationBranchName}`, extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, sourceLotAllocations, unitCost: item.unitCost, totalCost: fixed(item.quantity * item.unitCost, 2) } }));
            writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: item.quantity, movementType: "dish_transfer_in_transit", reason: `Finished dishes dispatched from ${transfer.sourceBranchName}`, extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, unitCost: item.unitCost, totalCost: fixed(item.quantity * item.unitCost, 2) } }));
            dispatchedItems.push({ ...item, sourceLotAllocations });
        }
        // Single update per menu_items doc.
        for (const menuState of runningMenuState.values()) {
            if (menuState.initialProjection > EPSILON && menuState.totalDispatched > EPSILON) {
                tx.update(menuState.menuSnap.ref, {
                    [path(transfer.sourceBranchId, "pos_sale")]: fixed(Math.max(0, menuState.initialProjection - menuState.totalDispatched)),
                    updatedAt: now,
                });
            }
        }
        // Single update per ingredients doc + movements per line.
        for (const ingState of runningIngredientState.values()) {
            const updates = {
                [`branchStocks.${transfer.sourceBranchId}`]: ingState.sourceStock,
                [`branchInTransitStocks.${transfer.destinationBranchId}`]: ingState.destInTransit,
                updatedAt: now,
            };
            if (ingState.batchesMutated) updates[`branchExpiryBatches.${transfer.sourceBranchId}`] = ingState.batches;
            tx.update(ingState.snap.ref, updates);
        }
        for (const plan of ingredientPlans.values()) {
            const { item, consumed } = plan;
            const ingState = runningIngredientState.get(item.ingredientId);
            const destinationStock = qty(asMap(ingState.ingredient.branchStocks)[transfer.destinationBranchId]);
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
        const estimatedReceiveWrites = 3 + items.length * 4 + [...transitLotSnaps.values()].reduce((s, list) => s + list.length * 2, 0);
        if (estimatedReceiveWrites > MAX_TRANSACTION_WRITES) {
            throw new ctx.HttpsError("resource-exhausted", "This transfer exceeds the safe atomic receive limit. Split it into smaller transfers.", { reason: "transaction_write_budget_exceeded" });
        }
        // Aggregate per-doc mutations across duplicate menuItemId / ingredientId lines.
        const menuReceiveAgg = new Map();
        const ingReceiveAgg = new Map();
        for (const item of items) {
            const detail = receivedDetailFor(item, received, ctx.HttpsError);
            const accepted = detail.quantity;
            const discrepancyReason = detail.discrepancyReason;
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
                if (accepted > EPSILON) {
                    if (!menuReceiveAgg.has(item.menuItemId)) {
                        menuReceiveAgg.set(item.menuItemId, { ref: menuSnap.ref, menu, posAdd: 0, bulkAdd: new Map() });
                    }
                    const agg = menuReceiveAgg.get(item.menuItemId);
                    if (!item.bulkOrderId) {
                        agg.posAdd = fixed(agg.posAdd + accepted);
                    } else {
                        agg.bulkAdd.set(item.bulkOrderId, fixed(qty(agg.bulkAdd.get(item.bulkOrderId)) + accepted));
                    }
                }
                if (item.bulkOrderId) {
                    const record = orders.get(bulkOrderRef(ctx, transfer.destinationBranchId, item.bulkOrderId).path);
                    if (!record?.snap.exists) throw new ctx.HttpsError("not-found", "Linked bulk order no longer exists.", { reason: "bulk_order_not_found" });
                    const line = record.lines.find((entry) => clean(entry.lineId, 180) === item.bulkOrderLineId && clean(entry.menuItemId, 180) === item.menuItemId) ||
                        record.lines.find((entry) => clean(entry.menuItemId, 180) === item.menuItemId);
                    if (!line) throw new ctx.HttpsError("failed-precondition", "Linked bulk-order line no longer exists.", { reason: "bulk_line_not_found" });
                    let releasedPortions = 0;
                    if (accepted > EPSILON) {
                        const release = releaseRawClaims({ branchData, line, receivedQuantity: accepted });
                        Object.assign(branchData.bulkIngredientReservations || (branchData.bulkIngredientReservations = {}), Object.fromEntries(Object.entries(release.updates).map(([key, value]) => [key.split(".").pop(), value])));
                        Object.assign(branchReservationUpdates, release.updates);
                        releasedPortions = release.releasePortions;
                        record.transferredByMenuItem[item.menuItemId] = fixed(
                            qty(record.transferredByMenuItem[item.menuItemId]) + accepted,
                        );
                    }
                    Object.assign(line, {
                        plannedTransferQty: fixed(Math.max(0, qty(line.plannedTransferQty) - item.quantity)),
                        receivedQty: fixed(qty(line.receivedQty) + accepted),
                        rawReleasedQty: fixed(qty(line.rawReleasedQty) + releasedPortions),
                    });
                }
                writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: accepted, movementType: item.bulkOrderId ? "bulk_dish_allocation_received" : "dish_transfer_in", reason: `Finished dishes received from ${transfer.sourceBranchName}`, extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, unitCost: item.unitCost, totalCost: fixed(accepted * item.unitCost, 2), ...(discrepancyReason ? { discrepancyReason } : {}) } }));
                if (shortage > EPSILON) {
                    const lossRef = ctx.db.collection(COLLECTIONS.waste).doc();
                    const wasteNote = discrepancyReason
                        ? `Transfer ${transfer.transferNumber}: short received (${discrepancyReason})`
                        : `Transfer ${transfer.transferNumber}: short received`;
                    tx.set(lossRef, { branchIds: [transfer.destinationBranchId], itemType: "dish", itemId: item.menuItemId, itemName: item.itemName, quantity: shortage, unit: item.unit, reason: discrepancyReason || "transit_damage", reasonNote: wasteNote, sourceType: "transfer_in_shrinkage", referenceId: transferId, unitCost: item.unitCost, estimatedLoss: fixed(shortage * item.unitCost, 2), recordedBy: actor.name, wasteDate: now, createdAt: now, updatedAt: now });
                    writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: -shortage, movementType: "transfer_in_shrinkage", reason: discrepancyReason ? `Dish short received in transit: ${discrepancyReason}` : "Dish short received in transit", extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId, unitCost: item.unitCost, totalCost: fixed(shortage * item.unitCost, 2), ...(discrepancyReason ? { discrepancyReason } : {}) } }));
                }
                finalizedItems.push({ ...item, receivedQuantity: accepted, shortageQuantity: shortage, ...(discrepancyReason ? { discrepancyReason } : {}) });
            } else {
                const ingSnap = ingredientSnaps.get(item.ingredientId);
                if (!ingSnap?.exists) throw new ctx.HttpsError("not-found", "A transferred ingredient no longer exists.", { reason: "ingredient_not_found" });
                const ing = ingSnap.data() || {};
                if (!ingReceiveAgg.has(item.ingredientId)) {
                    ingReceiveAgg.set(item.ingredientId, {
                        ref: ingSnap.ref,
                        transit: qty(asMap(ing.branchInTransitStocks)[transfer.destinationBranchId]),
                        stock: qty(asMap(ing.branchStocks)[transfer.destinationBranchId]),
                        batches: ingredientBatches(ing, transfer.destinationBranchId),
                        batchesMutated: false,
                    });
                }
                const ingAgg = ingReceiveAgg.get(item.ingredientId);
                if (ingAgg.transit + EPSILON < item.quantity) throw new ctx.HttpsError("failed-precondition", "Ingredient in-transit quantity does not match the transfer document.", { reason: "ingredient_in_transit_mismatch", ingredientId: item.ingredientId });
                ingAgg.transit = fixed(Math.max(0, ingAgg.transit - item.quantity));
                ingAgg.stock = fixed(ingAgg.stock + accepted);
                const sourceItem = asList(transfer.items).find((row) => clean(asMap(row).transferItemId, 100) === item.transferItemId) || {};
                const allocations = asList(sourceItem.batchAllocations);
                if (allocations.length && accepted > EPSILON) {
                    ingAgg.batches = restoreIngredientBatches(
                        ingAgg.batches,
                        allocations.map((row) => ({ ...row, quantity: fixed(qty(row.quantity) * (accepted / item.quantity)) })),
                    );
                    ingAgg.batchesMutated = true;
                }
                writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "ingredient", quantity: accepted, movementType: "transfer_in", reason: `Stock received from ${transfer.sourceBranchName}`, extra: { ingredientId: item.ingredientId, ingredientName: item.ingredientName, unitCost: item.unitCost, totalCost: fixed(accepted * item.unitCost, 2), ...(discrepancyReason ? { discrepancyReason } : {}) } }));
                if (shortage > EPSILON) {
                    const lossRef = ctx.db.collection(COLLECTIONS.waste).doc();
                    const wasteNote = discrepancyReason
                        ? `Transfer ${transfer.transferNumber}: short received (${discrepancyReason})`
                        : `Transfer ${transfer.transferNumber}: short received`;
                    tx.set(lossRef, { branchIds: [transfer.destinationBranchId], itemType: "ingredient", itemId: item.ingredientId, itemName: item.ingredientName, quantity: shortage, unit: item.unit, reason: discrepancyReason || "transit_damage", reasonNote: wasteNote, sourceType: "transfer_in_shrinkage", referenceId: transferId, unitCost: item.unitCost, estimatedLoss: fixed(shortage * item.unitCost, 2), recordedBy: actor.name, wasteDate: now, createdAt: now, updatedAt: now });
                    writeMovement(ctx, tx, movementBase({ branchId: transfer.destinationBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "ingredient", quantity: -shortage, movementType: "transfer_in_shrinkage", reason: discrepancyReason ? `Ingredient short received in transit: ${discrepancyReason}` : "Ingredient short received in transit", extra: { ingredientId: item.ingredientId, ingredientName: item.ingredientName, unitCost: item.unitCost, totalCost: fixed(shortage * item.unitCost, 2), ...(discrepancyReason ? { discrepancyReason } : {}) } }));
                }
                finalizedItems.push({ ...item, receivedQuantity: accepted, shortageQuantity: shortage, ...(discrepancyReason ? { discrepancyReason } : {}) });
            }
        }
        // Single update per menu_items doc.
        for (const agg of menuReceiveAgg.values()) {
            const updates = {
                branchIds: ctx.FieldValue.arrayUnion(transfer.destinationBranchId),
                updatedAt: now,
            };
            if (agg.posAdd > EPSILON) {
                updates[path(transfer.destinationBranchId, "pos_sale")] = fixed(currentPortionStock(agg.menu, transfer.destinationBranchId) + agg.posAdd);
            }
            for (const [bulkId, addQty] of agg.bulkAdd) {
                if (addQty > EPSILON) {
                    updates[path(transfer.destinationBranchId, "bulk_order", bulkId)] = fixed(portionPool(agg.menu, transfer.destinationBranchId, "bulk_order", bulkId) + addQty);
                }
            }
            tx.update(agg.ref, updates);
        }
        // Single update per ingredients doc.
        for (const ingAgg of ingReceiveAgg.values()) {
            const updates = {
                [`branchInTransitStocks.${transfer.destinationBranchId}`]: ingAgg.transit,
                [`branchStocks.${transfer.destinationBranchId}`]: ingAgg.stock,
                updatedAt: now,
            };
            if (ingAgg.batchesMutated) {
                updates[`branchExpiryBatches.${transfer.destinationBranchId}`] = ingAgg.batches;
            }
            tx.update(ingAgg.ref, updates);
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
        if (transfer.status === "cancelled") { result = { transferId, status: "cancelled", alreadyHandled: true }; writeOperation(tx, opRef, { type: "ck.cancel.v2", operationId, actor, branchIds: transfer.branchIds || [], result }); return; }
        if (["received", "received_with_variance"].includes(transfer.status)) throw new ctx.HttpsError("failed-precondition", "Received transfers require a reversal or disposition; they cannot be cancelled.", { reason: "transfer_already_received" });
        // In-transit cancellations return stock to the source branch, so require source branch access.
        // Pending transfers may be cancelled by either party.
        if (transfer.status === "in_transit") {
            assertBranchAccess(ctx, staffData, [transfer.sourceBranchId], "ckCancelTransferV2");
        } else {
            assertBranchAccess(ctx, staffData, transfer.branchIds || [transfer.sourceBranchId, transfer.destinationBranchId], "ckCancelTransferV2");
        }
        const items = normalizedItems(transfer.items);
        const rawItems = asList(transfer.items).map((row) => asMap(row));
        const orderRefs = new Map();
        for (const item of items.filter((item) => item.itemType === "dish" && item.bulkOrderId)) {
            const ref = bulkOrderRef(ctx, transfer.destinationBranchId, item.bulkOrderId);
            if (!orderRefs.has(ref.path)) orderRefs.set(ref.path, { ref, snap: await tx.get(ref) });
        }
        // Firestore transactions require every read before the first write.
        const menuSnaps = new Map();
        const transitLots = new Map();
        const sourceLotSnaps = new Map();
        const ingredientSnaps = new Map();
        if (transfer.status === "in_transit") {
            for (const item of items) {
                if (item.itemType === "dish") {
                    if (!menuSnaps.has(item.menuItemId)) {
                        menuSnaps.set(item.menuItemId, await tx.get(ctx.db.collection(COLLECTIONS.menuItems).doc(item.menuItemId)));
                    }
                    transitLots.set(item.transferItemId, await tx.get(ctx.db.collection(COLLECTIONS.lots).where("transferId", "==", transferId).where("transferItemId", "==", item.transferItemId).where("state", "==", "in_transit")));
                    const rawItem = rawItems.find((row) => clean(row.transferItemId, 100) === item.transferItemId) || {};
                    for (const alloc of asList(rawItem.sourceLotAllocations)) {
                        const lotId = clean(asMap(alloc).lotId, 180);
                        // Skip legacy synthetic kitchen-produced lots that never existed in finished_dish_lots.
                        if (!lotId || lotId.startsWith("ck_prod_") || sourceLotSnaps.has(lotId)) continue;
                        sourceLotSnaps.set(lotId, await tx.get(ctx.db.collection(COLLECTIONS.lots).doc(lotId)));
                    }
                } else if (!ingredientSnaps.has(item.ingredientId)) {
                    ingredientSnaps.set(item.ingredientId, await tx.get(ctx.db.collection(COLLECTIONS.ingredients).doc(item.ingredientId)));
                }
            }
            const estimatedCancelWrites = 3 + items.length * 2 + sourceLotSnaps.size +
                [...transitLots.values()].reduce((s, l) => s + (l?.docs?.length || 0), 0);
            if (estimatedCancelWrites > MAX_TRANSACTION_WRITES) {
                throw new ctx.HttpsError("resource-exhausted", "This transfer exceeds the safe atomic cancel limit. Contact an administrator to reverse it.", { reason: "transaction_write_budget_exceeded" });
            }
        }
        const now = new Date();
        if (transfer.status === "in_transit") {
            const menuRestoreAgg = new Map();
            const sourceLotRestoreAgg = new Map();
            const ingRestoreAgg = new Map();
            for (const item of items) {
                const rawItem = rawItems.find((row) => clean(row.transferItemId, 100) === item.transferItemId) || {};
                if (item.itemType === "dish") {
                    if (!menuRestoreAgg.has(item.menuItemId)) {
                        menuRestoreAgg.set(item.menuItemId, { snap: menuSnaps.get(item.menuItemId), addQty: 0 });
                    }
                    menuRestoreAgg.get(item.menuItemId).addQty = fixed(menuRestoreAgg.get(item.menuItemId).addQty + item.quantity);
                    for (const allocRaw of asList(rawItem.sourceLotAllocations)) {
                        const alloc = asMap(allocRaw);
                        const lotId = clean(alloc.lotId, 180);
                        const restoreQty = fixed(qty(alloc.quantity));
                        if (!lotId || lotId.startsWith("ck_prod_") || restoreQty <= EPSILON) continue;
                        if (!sourceLotRestoreAgg.has(lotId)) {
                            sourceLotRestoreAgg.set(lotId, {
                                snap: sourceLotSnaps.get(lotId),
                                addQty: 0,
                                unitCost: qty(alloc.unitCost ?? item.unitCost),
                                expiresAt: alloc.expiresAt || item.expiryAt || null,
                                menuItemId: item.menuItemId,
                                menuItemName: item.itemName,
                                unit: item.unit,
                            });
                        }
                        sourceLotRestoreAgg.get(lotId).addQty = fixed(sourceLotRestoreAgg.get(lotId).addQty + restoreQty);
                    }
                    const transit = transitLots.get(item.transferItemId);
                    for (const lot of (transit?.docs || [])) tx.update(lot.ref, { quantity: 0, state: "depleted", cancelledAt: now, updatedAt: now });
                    writeMovement(ctx, tx, movementBase({ branchId: transfer.sourceBranchId, sourceBranchId: transfer.sourceBranchId, destinationBranchId: transfer.destinationBranchId, transfer, actor, operationId, itemType: "dish", quantity: item.quantity, movementType: "dish_transfer_cancelled_return", reason: clean(data.reason || "In-transit transfer cancelled", 500), extra: { menuItemId: item.menuItemId, itemName: item.itemName, bulkOrderId: item.bulkOrderId, bulkOrderLineId: item.bulkOrderLineId } }));
                } else {
                    const ingSnap = ingredientSnaps.get(item.ingredientId);
                    if (ingSnap?.exists) {
                        if (!ingRestoreAgg.has(item.ingredientId)) {
                            const ing = ingSnap.data() || {};
                            ingRestoreAgg.set(item.ingredientId, {
                                ref: ingSnap.ref,
                                stock: qty(asMap(ing.branchStocks)[transfer.sourceBranchId]),
                                transit: qty(asMap(ing.branchInTransitStocks)[transfer.destinationBranchId]),
                                batches: ingredientBatches(ing, transfer.sourceBranchId),
                                batchesMutated: false,
                            });
                        }
                        const agg = ingRestoreAgg.get(item.ingredientId);
                        agg.stock = fixed(agg.stock + item.quantity);
                        agg.transit = fixed(Math.max(0, agg.transit - item.quantity));
                        const allocations = asList(rawItem.batchAllocations);
                        if (allocations.length) {
                            agg.batches = restoreIngredientBatches(agg.batches, allocations);
                            agg.batchesMutated = true;
                        }
                        writeMovement(ctx, tx, movementBase({
                            branchId: transfer.sourceBranchId,
                            sourceBranchId: transfer.sourceBranchId,
                            destinationBranchId: transfer.destinationBranchId,
                            transfer,
                            actor,
                            operationId,
                            itemType: "ingredient",
                            quantity: item.quantity,
                            movementType: "transfer_cancelled_return",
                            reason: clean(data.reason || "In-transit transfer cancelled", 500),
                            extra: {
                                ingredientId: item.ingredientId,
                                ingredientName: item.ingredientName,
                                unitCost: item.unitCost,
                                totalCost: fixed(item.quantity * item.unitCost, 2),
                                ...(allocations.length ? { batchAllocations: allocations } : {}),
                            },
                        }));
                    }
                }
            }
            // Restore original source finished_dish_lots (single write per lot).
            for (const [lotId, agg] of sourceLotRestoreAgg) {
                const lotRef = agg.snap?.ref || ctx.db.collection(COLLECTIONS.lots).doc(lotId);
                const existingData = agg.snap?.exists ? (agg.snap.data() || {}) : {};
                const restoredQty = fixed(qty(existingData.quantity) + agg.addQty);
                tx.set(lotRef, {
                    ...existingData,
                    branchId: existingData.branchId || transfer.sourceBranchId,
                    menuItemId: existingData.menuItemId || agg.menuItemId,
                    menuItemName: existingData.menuItemName || agg.menuItemName,
                    unit: existingData.unit || agg.unit,
                    unitCost: qty(existingData.unitCost ?? agg.unitCost),
                    expiresAt: existingData.expiresAt || agg.expiresAt || null,
                    quantity: restoredQty,
                    state: "available",
                    updatedAt: now,
                }, { merge: true });
            }
            // Single update per menu_items doc.
            for (const agg of menuRestoreAgg.values()) {
                if (agg.snap?.exists && agg.addQty > EPSILON) {
                    const menu = agg.snap.data() || {};
                    const before = currentPortionStock(menu, transfer.sourceBranchId);
                    tx.update(agg.snap.ref, { [path(transfer.sourceBranchId, "pos_sale")]: fixed(before + agg.addQty), updatedAt: now });
                }
            }
            // Single update per ingredients doc.
            for (const agg of ingRestoreAgg.values()) {
                const updates = {
                    [`branchStocks.${transfer.sourceBranchId}`]: agg.stock,
                    [`branchInTransitStocks.${transfer.destinationBranchId}`]: agg.transit,
                    updatedAt: now,
                };
                if (agg.batchesMutated) {
                    updates[`branchExpiryBatches.${transfer.sourceBranchId}`] = agg.batches;
                }
                tx.update(agg.ref, updates);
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
        const immediateClaimRelease = new Map();
        const fulfillPlan = [];
        const discrepancies = [];
        // Track remaining lot & local pos_sale balances across lines to prevent double-consumption.
        const remainingByLotId = new Map();
        for (const lot of allocationSnaps.docs) {
            const lotData = lot.data() || {};
            if (!isExpired(lotData.expiresAt)) {
                remainingByLotId.set(lot.id, qty(lotData.quantity));
            }
        }
        const remainingPosByMenu = new Map();
        for (const line of lines) {
            const ordered = qty(line.orderedQty ?? line.quantity);
            const rawLineLots = lotsByLine.get(clean(line.lineId, 180)) ||
                lotsByMenuItem.get(clean(line.menuItemId, 180)) ||
                [];
            const lineLots = rawLineLots
                .filter((lot) => qty(remainingByLotId.get(lot.id)) > EPSILON)
                .map((lot) => ({
                    id: lot.id,
                    ref: lot.ref,
                    data: () => ({ ...(lot.data() || {}), quantity: qty(remainingByLotId.get(lot.id)) }),
                }));
            const allocation = allocateLots(lineLots, ordered, new Date());
            for (const taken of allocation.allocations) {
                remainingByLotId.set(taken.id, fixed(Math.max(0, qty(remainingByLotId.get(taken.id)) - taken.quantity)));
            }
            const portionsNeededAfterLots = allocation.remaining;

            // Check if local branch has prepared/sellable dish portions in pos_sale
            const menuItemId = clean(line.menuItemId, 180);
            const menuSnap = menuSnaps.get(menuItemId);
            const menuData = menuSnap?.exists ? (menuSnap.data() || {}) : {};
            if (!remainingPosByMenu.has(menuItemId)) {
                remainingPosByMenu.set(menuItemId, portionPool(menuData, branchId, "pos_sale"));
            }
            const availablePosStock = qty(remainingPosByMenu.get(menuItemId));
            const dishPortionsFromLocal = Math.min(portionsNeededAfterLots, availablePosStock);
            remainingPosByMenu.set(menuItemId, fixed(Math.max(0, availablePosStock - dishPortionsFromLocal)));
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
                const ingIdClean = clean(claim.ingredientId, 180);
                const perPortion = qty(claim.quantityPerPortion ?? qty(claim.totalQty) / Math.max(1, ordered));
                const needed = fixed(perPortion * Math.min(rawPortions, expectedRaw));
                if (needed > EPSILON) ingredientNeeds.set(ingIdClean, { claim, quantity: fixed(qty(ingredientNeeds.get(ingIdClean)?.quantity) + needed) });
                if (claim.isDeferred !== true && ingIdClean) {
                    const releaseTotal = fixed(perPortion * expectedRaw);
                    if (releaseTotal > EPSILON) {
                        immediateClaimRelease.set(ingIdClean, fixed(qty(immediateClaimRelease.get(ingIdClean)) + releaseTotal));
                    }
                }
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
        const finalLotUpdates = new Map();
        const menuFulfillAgg = new Map();
        for (const row of fulfillPlan) {
            for (const allocation of row.allocated) {
                const lot = allocation.data || {};
                const remaining = fixed(qty(remainingByLotId.get(allocation.id)));
                finalLotUpdates.set(allocation.id, { ref: allocation.ref, remaining });
                writeMovement(ctx, tx, movementBase({ branchId, sourceBranchId: branchId, destinationBranchId: branchId, transfer: null, actor, operationId, itemType: "dish", quantity: -allocation.quantity, movementType: "bulk_order_dish_consumption", reason: `Bulk-order fulfillment ${bulkOrderId}`, extra: { menuItemId: row.line.menuItemId, itemName: row.line.menuItemName, bulkOrderId, bulkOrderLineId: row.line.lineId, lotId: allocation.id, unitCost: qty(lot.unitCost), totalCost: fixed(allocation.quantity * qty(lot.unitCost), 2) } }));
            }
            row.line.consumedAllocatedQty = fixed(qty(row.line.consumedAllocatedQty) + row.allocatedQty);
            row.line.consumedLocalDishQty = fixed(qty(row.line.consumedLocalDishQty) + row.dishPortionsFromLocal);
            row.line.rawConsumedQty = fixed(qty(row.line.rawConsumedQty) + row.rawPortions);

            const menuItemId = clean(row.line.menuItemId, 180);
            const menuSnap = menuSnaps.get(menuItemId);
            if (menuSnap?.exists) {
                if (!menuFulfillAgg.has(menuItemId)) {
                    menuFulfillAgg.set(menuItemId, { ref: menuSnap.ref, localDeduct: 0 });
                }
                if (row.dishPortionsFromLocal > EPSILON) {
                    menuFulfillAgg.get(menuItemId).localDeduct = fixed(menuFulfillAgg.get(menuItemId).localDeduct + row.dishPortionsFromLocal);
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
            }
        }
        // Single update per lot doc and per menu_items doc.
        for (const { ref, remaining } of finalLotUpdates.values()) {
            tx.update(ref, { quantity: remaining, state: remaining <= EPSILON ? "consumed" : "allocated", consumedAt: remaining <= EPSILON ? now : null, updatedAt: now });
        }
        for (const [menuItemId, agg] of menuFulfillAgg) {
            const menuUpdates = {
                [path(branchId, "bulk_order", bulkOrderId)]: ctx.FieldValue.delete(),
                updatedAt: now,
            };
            if (agg.localDeduct > EPSILON) {
                menuUpdates[path(branchId, "pos_sale")] = fixed(Math.max(0, qty(remainingPosByMenu.get(menuItemId))));
            }
            tx.update(agg.ref, menuUpdates);
        }
        const branchUpdates = {};
        const handledReservationIds = new Set();
        for (const [ingredientId, need] of ingredientNeeds) {
            const snap = ingredientSnaps.get(ingredientId);
            if (!snap?.exists) continue;
            const ingredient = snap.data() || {};
            const before = qty(asMap(ingredient.branchStocks)[branchId]);
            const deduction = Math.min(before, need.quantity);
            if (deduction > EPSILON) {
                tx.update(snap.ref, { [`branchStocks.${branchId}`]: fixed(before - deduction), updatedAt: now });
                const releaseQty = Math.max(deduction, qty(immediateClaimRelease.get(ingredientId)));
                handledReservationIds.add(ingredientId);
                branchUpdates[`bulkIngredientReservations.${ingredientId}`] = fixed(Math.max(0, qty(reserveMap[ingredientId]) - releaseQty));
                writeMovement(ctx, tx, movementBase({ branchId, sourceBranchId: branchId, destinationBranchId: branchId, transfer: null, actor, operationId, itemType: "ingredient", quantity: -deduction, movementType: "bulk_order_raw_consumption", reason: `Bulk-order fulfillment ${bulkOrderId}`, extra: { ingredientId, ingredientName: need.claim.ingredientName, bulkOrderId, unit: need.claim.unit } }));
            }
        }
        // Also release any remaining immediate ingredient reservations covered by CK/local cooked dish portions
        for (const [ingredientId, releaseQty] of immediateClaimRelease) {
            if (handledReservationIds.has(ingredientId)) continue;
            const existingReserved = qty(reserveMap[ingredientId]);
            if (existingReserved > EPSILON && releaseQty > EPSILON) {
                branchUpdates[`bulkIngredientReservations.${ingredientId}`] = fixed(Math.max(0, existingReserved - releaseQty));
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

        const rawFulfillmentType = clean(order.fulfillmentType || "in_house", 60).toLowerCase();
        const mappedOrderType = (rawFulfillmentType === "delivery" || rawFulfillmentType === "catering_delivery")
            ? "delivery"
            : ((rawFulfillmentType === "takeaway" || rawFulfillmentType === "pickup") ? "takeaway" : "dine_in");
        const orderTableId = clean(order.tableId, 120);
        const orderTableName = clean(order.tableName, 120);
        const orderTableIds = asList(order.tableIds).map((t) => clean(t, 120)).filter(Boolean);
        const initialPosStatus = allPrepared ? "prepared" : "pending";

        tx.set(posOrderRef, {
            branchId,
            branchIds: [branchId],
            source: "pos",
            orderSource: "pos",
            posOrder: true,
            Order_type: mappedOrderType,
            orderType: mappedOrderType,
            status: initialPosStatus,
            orderStatus: initialPosStatus,
            bulkOrderId,
            eventName: clean(order.eventName, 180),
            bulkOrderEventName: clean(order.eventName, 180),
            ...(order.eventDate ? { eventDate: order.eventDate, scheduledFor: order.eventDate } : {}),
            customerName: clean(order.customerName, 180),
            customerPhone: clean(order.customerPhone, 80),
            ...(mappedOrderType === "dine_in" && orderTableId ? {
                tableId: orderTableId,
                tableName: orderTableName || orderTableId,
                tableNumber: orderTableName || orderTableId,
                tableIds: orderTableIds.length ? orderTableIds : [orderTableId],
            } : {}),
            ...(qty(order.partySize) > 0 ? { guestCount: Math.max(1, Math.round(qty(order.partySize))) } : {}),
            ...(mappedOrderType === "delivery" ? {
                deliveryAddress: clean(order.deliveryAddress, 300),
                deliveryPhone: clean(order.deliveryPhone || order.customerPhone, 80),
                ...(order.dispatchTime ? { dispatchTime: order.dispatchTime } : {}),
                ...(order.driverNotes ? { driverNotes: clean(order.driverNotes, 300) } : {}),
            } : {}),
            items: posItems,
            subtotal: qty(order.subtotal ?? order.totalAmount),
            taxAmount: qty(order.taxAmount),
            discount: qty(order.discount ?? order.discountAmount),
            deliveryFee: qty(order.deliveryFee),
            totalAmount: orderTotal,
            paidAmount: totalPaid,
            balanceDue,
            isPaid: paymentStatus === "paid",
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
            timestamps: { [initialPosStatus]: now },
            timestamp: now,
            createdAt: now,
            createdBy: clean(actor.email || actor.id || "system", 180),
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
        const [allocatedLots, pendingTransfers, inTransitTransfers] = await Promise.all([
            tx.get(ctx.db.collection(COLLECTIONS.lots).where("branchId", "==", branchId).where("state", "==", "allocated").where("bulkOrderId", "==", bulkOrderId)),
            tx.get(ctx.db.collection(COLLECTIONS.transfers).where("branchIds", "array-contains", branchId).where("status", "==", "pending")),
            tx.get(ctx.db.collection(COLLECTIONS.transfers).where("branchIds", "array-contains", branchId).where("status", "==", "in_transit")),
        ]);
        const activeLinkedTransfers = [...pendingTransfers.docs, ...inTransitTransfers.docs].filter((doc) => {
            const t = doc.data() || {};
            return asList(t.items).some((row) => clean(asMap(row).bulkOrderId, 180) === bulkOrderId);
        });
        if (activeLinkedTransfers.length > 0) {
            const numbers = activeLinkedTransfers.map((doc) => clean(doc.data()?.transferNumber || doc.id, 60)).join(", ");
            throw new ctx.HttpsError(
                "failed-precondition",
                `Cancel or receive linked transfer(s) first before cancelling this bulk order: ${numbers}.`,
                { reason: "active_transfers_exist", transferIds: activeLinkedTransfers.map((doc) => doc.id) },
            );
        }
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
        const reserves = { ...asMap(branchData.bulkIngredientReservations) };
        const branchUpdates = {};

        const lines = planLines(order);
        const increasedIngredientIds = new Set();
        const plannedIngredientDeltas = new Map();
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
                    const ingId = clean(claim.ingredientId, 180);
                    if (!ingId) continue;
                    const perPortion = qty(claim.quantityPerPortion ?? (qty(claim.totalQty) / Math.max(1, oldOrdered)));
                    const ingDelta = fixed(perPortion * delta);
                    plannedIngredientDeltas.set(ingId, fixed(qty(plannedIngredientDeltas.get(ingId)) + ingDelta));
                    if (ingDelta > EPSILON) increasedIngredientIds.add(ingId);
                }
            }
        }
        // Validate stock availability before applying any reservation increase.
        if (increasedIngredientIds.size > 0) {
            const ingIds = [...increasedIngredientIds];
            const ingSnaps = await Promise.all(ingIds.map((ingId) => tx.get(ctx.db.collection(COLLECTIONS.ingredients).doc(ingId))));
            ingIds.forEach((ingId, idx) => {
                const ingSnap = ingSnaps[idx];
                if (!ingSnap?.exists) {
                    throw new ctx.HttpsError("not-found", `Ingredient ${ingId} no longer exists.`, { reason: "ingredient_not_found", ingredientId: ingId });
                }
                const ingData = ingSnap.data() || {};
                const available = qty(asMap(ingData.branchStocks)[branchId]);
                const targetReserved = fixed(Math.max(0, qty(reserves[ingId]) + qty(plannedIngredientDeltas.get(ingId))));
                if (targetReserved > available + EPSILON) {
                    throw new ctx.HttpsError(
                        "failed-precondition",
                        `Insufficient stock for ${clean(ingData.name || ingId, 180)} to increase this bulk order. Available: ${available}, Required reserved: ${targetReserved}.`,
                        { reason: "insufficient_ingredient_stock", ingredientId: ingId, available, required: targetReserved },
                    );
                }
            });
        }
        for (const [ingId, ingDelta] of plannedIngredientDeltas) {
            const newRes = fixed(Math.max(0, qty(reserves[ingId]) + ingDelta));
            reserves[ingId] = newRes;
            branchUpdates[`bulkIngredientReservations.${ingId}`] = newRes;
        }
        for (const line of lines) {
            const proposed = requested.get(clean(line.lineId, 180));
            if (proposed === undefined) continue;
            line.orderedQty = fixed(proposed);
            line.quantity = fixed(proposed);
        }

        const newSubtotal = fixed(lines.reduce((sum, line) => sum + qty(line.orderedQty ?? line.quantity) * qty(line.unitPrice), 0), 2);
        const taxAmount = qty(order.taxAmount);
        const discount = qty(order.discount ?? order.discountAmount);
        const deliveryFee = qty(order.deliveryFee);
        const newTotalAmount = Math.max(0, fixed(newSubtotal + taxAmount + deliveryFee - discount, 2));
        const priorPaid = qty(order.paidAmount ?? order.advanceDeposit);
        const newBalanceDue = Math.max(0, fixed(newTotalAmount - priorPaid, 2));
        const newPaymentStatus = newBalanceDue <= EPSILON ? "paid" : (priorPaid > EPSILON ? "partial" : "unpaid");

        if (Object.keys(branchUpdates).length) {
            tx.update(branchRef, branchUpdates);
        }

        tx.update(orderRef, {
            subtotal: newSubtotal,
            totalAmount: newTotalAmount,
            balanceDue: newBalanceDue,
            paymentStatus: newPaymentStatus,
            fulfillmentV2: writePlan(order, lines),
            amendmentHistory: ctx.FieldValue.arrayUnion([{ operationId, reason, actor: actor.name, at: new Date() }]),
            lastUpdated: new Date(),
        });
        result = { bulkOrderId, amended: true, totalAmount: newTotalAmount, balanceDue: newBalanceDue, paymentStatus: newPaymentStatus };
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
    __test: {
        normalizedItems,
        availableLineCapacity,
        openRawPortions,
        releaseRawClaims,
        consumeIngredientBatches,
        restoreIngredientBatches,
        globalAdminRole,
        managerRole,
        assertBranchAccess,
        receivedQuantityFor,
        receivedDetailFor,
    },
};
