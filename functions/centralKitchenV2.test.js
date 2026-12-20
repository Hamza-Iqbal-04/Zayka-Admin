"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { registerCentralKitchenV2, __test } = require("./centralKitchenV2");

class FakeHttpsError extends Error {
    constructor(code, message, details) {
        super(message);
        this.code = code;
        this.details = details;
    }
}

function setNested(obj, dotPath, value, sentinel) {
    const parts = dotPath.split(".");
    let cur = obj;
    for (let i = 0; i < parts.length - 1; i++) {
        const key = parts[i];
        if (!cur[key] || typeof cur[key] !== "object") cur[key] = {};
        cur = cur[key];
    }
    const leaf = parts[parts.length - 1];
    if (value && value.__type === "delete") {
        delete cur[leaf];
    } else if (value && value.__type === "increment") {
        cur[leaf] = (Number(cur[leaf]) || 0) + value.by;
    } else if (value && value.__type === "arrayUnion") {
        const existing = Array.isArray(cur[leaf]) ? [...cur[leaf]] : [];
        for (const el of value.items) {
            if (!existing.some((x) => JSON.stringify(x) === JSON.stringify(el))) existing.push(el);
        }
        cur[leaf] = existing;
    } else {
        cur[leaf] = value;
    }
}

function createFakeDb(seed = {}) {
    const store = new Map(Object.entries(seed).map(([k, v]) => [k, structuredClone(v)]));
    let seq = 0;

    function makeRef(docPath) {
        return {
            path: docPath,
            id: docPath.split("/").pop(),
            collection(sub) {
                return makeCol(`${docPath}/${sub}`);
            },
        };
    }

    function makeSnap(docPath) {
        const exists = store.has(docPath);
        const raw = exists ? structuredClone(store.get(docPath)) : undefined;
        return {
            id: docPath.split("/").pop(),
            ref: makeRef(docPath),
            exists,
            data: () => raw,
        };
    }

    function makeQuery(colPath, filters = [], lim = null) {
        return {
            _colPath: colPath,
            _filters: filters,
            _limit: lim,
            where(field, op, value) {
                return makeQuery(colPath, [...filters, { field, op, value }], lim);
            },
            limit(n) {
                return makeQuery(colPath, filters, n);
            },
            async get() {
                const prefix = `${colPath}/`;
                const docs = [];
                for (const [docPath, data] of store.entries()) {
                    if (!docPath.startsWith(prefix)) continue;
                    const rest = docPath.slice(prefix.length);
                    if (rest.includes("/")) continue;
                    const match = filters.every(({ field, op, value }) => {
                        const actual = data[field];
                        if (op === "==") return actual === value;
                        if (op === "in") return Array.isArray(value) && value.includes(actual);
                        if (op === "array-contains") return Array.isArray(actual) && actual.includes(value);
                        return false;
                    });
                    if (match) docs.push(makeSnap(docPath));
                }
                return { docs: lim != null ? docs.slice(0, lim) : docs };
            },
        };
    }

    function makeCol(colPath) {
        return {
            ...makeQuery(colPath),
            doc(id) {
                const docId = id || `auto_${++seq}`;
                return makeRef(`${colPath}/${docId}`);
            },
        };
    }

    return {
        store,
        collection: (name) => makeCol(name),
        async runTransaction(fn) {
            const writes = [];
            const tx = {
                async get(target) {
                    if (typeof target.where === "function") return target.get();
                    return makeSnap(target.path);
                },
                set(ref, data, opts) {
                    writes.push({ op: "set", path: ref.path, data: structuredClone(data), merge: !!opts?.merge });
                },
                update(ref, data) {
                    writes.push({ op: "update", path: ref.path, data: structuredClone(data) });
                },
            };
            const res = await fn(tx);
            for (const w of writes) {
                if (w.op === "set") {
                    if (w.merge && store.has(w.path)) {
                        store.set(w.path, { ...store.get(w.path), ...w.data });
                    } else {
                        store.set(w.path, w.data);
                    }
                } else {
                    const current = store.has(w.path) ? structuredClone(store.get(w.path)) : {};
                    for (const [k, v] of Object.entries(w.data)) {
                        setNested(current, k, v);
                    }
                    store.set(w.path, current);
                }
            }
            return res;
        },
    };
}

function createHarness(seed, staffByUid) {
    const db = createFakeDb(seed);
    const exports = {};
    const ctx = {
        db,
        GCP_LOCATION: "us-central1",
        HttpsError: FakeHttpsError,
        FieldValue: {
            delete: () => ({ __type: "delete" }),
            increment: (by) => ({ __type: "increment", by }),
            arrayUnion: (...items) => ({ __type: "arrayUnion", items }),
        },
        logger: { error: () => {} },
        onCall: (_opts, fn) => fn,
        requireServerFunctionFeature: async () => {},
        normalizeStaffRole: (role) => String(role || "").trim().toLowerCase(),
        normalizeIdList: (val) => {
            if (!val) return [];
            const list = Array.isArray(val) ? val : [val];
            return [...new Set(list.map((v) => String(v || "").trim()).filter(Boolean))];
        },
        loadCallableStaffData: async (auth) => staffByUid[auth.uid] || null,
    };
    registerCentralKitchenV2(exports, ctx);
    return { db, callables: exports, ctx };
}

test("availableLineCapacity calculates allocatable dish portions accurately", () => {
    const line = {
        orderedQty: 10,
        plannedTransferQty: 3,
        receivedQty: 4,
        localProducedQty: 1,
    };
    // 10 - 3 - 4 - 1 = 2
    assert.equal(__test.availableLineCapacity(line), 2);
});

test("openRawPortions calculates remaining local raw portions needed", () => {
    const line = {
        orderedQty: 10,
        receivedQty: 4,
        localProducedQty: 2,
        rawConsumedQty: 1,
    };
    // 10 - 4 - 2 - 1 = 3
    assert.equal(__test.openRawPortions(line), 3);
});

test("releaseRawClaims releases proportional ingredient locks for transferred dishes", () => {
    const branchData = {
        bulkIngredientReservations: {
            "ing_rice": 20.0,
            "ing_chicken": 10.0,
        },
    };
    const line = {
        orderedQty: 10,
        receivedQty: 0,
        localProducedQty: 0,
        ingredientClaims: [
            { ingredientId: "ing_rice", totalQty: 20.0, quantityPerPortion: 2.0 },
            { ingredientId: "ing_chicken", totalQty: 10.0, quantityPerPortion: 1.0 },
        ],
    };
    // If receiving 5 portions, it should release 5 * 2.0 = 10.0 rice, 5 * 1.0 = 5.0 chicken
    const result = __test.releaseRawClaims({
        branchData,
        line,
        receivedQuantity: 5,
    });
    assert.equal(result.releasePortions, 5);
    assert.equal(result.updates["bulkIngredientReservations.ing_rice"], 10.0);
    assert.equal(result.updates["bulkIngredientReservations.ing_chicken"], 5.0);
});

test("consumeIngredientBatches consumes earliest expiring batches FEFO", () => {
    const now = new Date("2026-10-07T00:00:00Z");
    const batches = [
        { batchId: "b2", quantity: 5, expiryDate: new Date("2026-10-15T00:00:00Z") },
        { batchId: "b1", quantity: 5, expiryDate: new Date("2026-10-10T00:00:00Z") },
        { batchId: "expired", quantity: 5, expiryDate: new Date("2026-10-01T00:00:00Z") },
    ];
    const { batches: updated, allocations, remaining } = __test.consumeIngredientBatches(batches, 7, now);
    assert.equal(remaining, 0);
    assert.equal(allocations.length, 2);
    assert.equal(allocations[0].batchId, "b1");
    assert.equal(allocations[0].quantity, 5);
    assert.equal(allocations[1].batchId, "b2");
    assert.equal(allocations[1].quantity, 2);
});

test("assertBranchAccess scopes branch_admin and manager to assigned branches only", () => {
    const ctx = {
        HttpsError: FakeHttpsError,
        normalizeStaffRole: (r) => String(r || "").toLowerCase(),
        normalizeIdList: (v) => (Array.isArray(v) ? v : v ? [v] : []),
    };
    // branch_admin cannot access branch_b
    assert.throws(
        () => __test.assertBranchAccess(ctx, { role: "branch_admin", branchIds: ["branch_a"] }, ["branch_b"], "test"),
        (err) => err.code === "permission-denied",
    );
    // manager cannot access branch_b
    assert.throws(
        () => __test.assertBranchAccess(ctx, { role: "manager", branchIds: ["branch_a"] }, ["branch_b"], "test"),
        (err) => err.code === "permission-denied",
    );
    // super_admin can access any branch
    assert.deepEqual(
        __test.assertBranchAccess(ctx, { role: "super_admin", branchIds: ["branch_a"] }, ["branch_b"], "test"),
        ["branch_b"],
    );
    // wildcard branch assignment grants global access
    assert.deepEqual(
        __test.assertBranchAccess(ctx, { role: "branch_manager", branchIds: ["*"] }, ["branch_b"], "test"),
        ["branch_b"],
    );
});

test("receivedDetailFor validates negative and over-dispatched quantities", () => {
    const item = { transferItemId: "t1", itemType: "ingredient", ingredientId: "i1", quantity: 10, itemName: "Rice" };
    assert.throws(
        () => __test.receivedDetailFor(item, [{ transferItemId: "t1", receivedQuantity: -1 }], FakeHttpsError),
        (err) => err.code === "invalid-argument",
    );
    assert.throws(
        () => __test.receivedDetailFor(item, [{ transferItemId: "t1", receivedQuantity: 12 }], FakeHttpsError),
        (err) => err.code === "invalid-argument",
    );
    const ok = __test.receivedDetailFor(item, [{ transferItemId: "t1", receivedQuantity: 8, discrepancyReason: "Spilled" }], FakeHttpsError);
    assert.equal(ok.quantity, 8);
    assert.equal(ok.discrepancyReason, "Spilled");
});

test("dispatchTransfer rejects destination-only staff and refuses phantom dish stock", async () => {
    const seed = {
        "stock_transfers/tr1": {
            id: "tr1",
            transferNumber: "TR2-1",
            sourceBranchId: "ck",
            sourceBranchName: "CK",
            destinationBranchId: "b1",
            destinationBranchName: "Branch 1",
            branchIds: ["ck", "b1"],
            status: "pending",
            items: [{ transferItemId: "d1", itemType: "dish", menuItemId: "m1", itemName: "Noodles", quantity: 5, unit: "portions", unitCost: 10 }],
        },
        "menu_items/m1": { name: "Noodles", dishCost: 10, branchPortionStocks: { ck: { pos_sale: 2 } } },
    };
    const staff = {
        destMgr: { id: "destMgr", data: { role: "branch_manager", branchIds: ["b1"], name: "Dest" } },
        ckMgr: { id: "ckMgr", data: { role: "branch_manager", branchIds: ["ck"], name: "CK" } },
    };
    const { callables } = createHarness(seed, staff);
    await assert.rejects(
        () => callables.ckDispatchTransferV2({ auth: { uid: "destMgr" }, data: { transferId: "tr1", operationId: "op1" } }),
        (err) => err.code === "permission-denied",
    );
    await assert.rejects(
        () => callables.ckDispatchTransferV2({ auth: { uid: "ckMgr" }, data: { transferId: "tr1", operationId: "op2" } }),
        (err) => err.code === "failed-precondition" && err.details?.reason === "insufficient_dish_stock",
    );
});

test("dispatchTransfer, receiveTransfer, and in-transit cancelTransfer handle duplicate lines and restore FEFO batches", async () => {
    const future = new Date("2027-01-10T00:00:00Z");
    const seed = {
        "Branch/ck": { name: "Central Kitchen", isCentralKitchen: true },
        "Branch/b1": { name: "Branch 1", isCentralKitchen: false },
        "ingredients/ing1": {
            name: "Chicken",
            isPerishable: true,
            branchStocks: { ck: 20, b1: 0 },
            branchInTransitStocks: { b1: 0 },
            branchExpiryBatches: {
                ck: [
                    { batchId: "b_old", quantity: 6, expiryDate: new Date("2027-01-05T00:00:00Z") },
                    { batchId: "b_new", quantity: 14, expiryDate: future },
                ],
            },
        },
        "stock_transfers/tr_dup": {
            id: "tr_dup",
            transferNumber: "TR2-DUP",
            sourceBranchId: "ck",
            sourceBranchName: "Central Kitchen",
            destinationBranchId: "b1",
            destinationBranchName: "Branch 1",
            branchIds: ["ck", "b1"],
            status: "pending",
            items: [
                { transferItemId: "l1", itemType: "ingredient", ingredientId: "ing1", ingredientName: "Chicken", quantity: 5, unit: "kg", unitCost: 4 },
                { transferItemId: "l2", itemType: "ingredient", ingredientId: "ing1", ingredientName: "Chicken", quantity: 4, unit: "kg", unitCost: 4 },
            ],
        },
    };
    const staff = {
        ckMgr: { id: "ckMgr", data: { role: "branch_manager", branchIds: ["ck"], name: "CK" } },
        b1Mgr: { id: "b1Mgr", data: { role: "branch_manager", branchIds: ["b1"], name: "B1" } },
    };
    const { db, callables } = createHarness(seed, staff);
    await callables.ckDispatchTransferV2({ auth: { uid: "ckMgr" }, data: { transferId: "tr_dup", operationId: "op_d" } });
    assert.equal(db.store.get("ingredients/ing1").branchStocks.ck, 11);
    assert.equal(db.store.get("ingredients/ing1").branchInTransitStocks.b1, 9);

    // Destination-only cannot cancel in-transit transfer
    await assert.rejects(
        () => callables.ckCancelTransferV2({ auth: { uid: "b1Mgr" }, data: { transferId: "tr_dup", operationId: "op_c_bad" } }),
        (err) => err.code === "permission-denied",
    );

    // Source cancels in-transit -> restores stock, batches, and writes transfer_cancelled_return movement
    await callables.ckCancelTransferV2({ auth: { uid: "ckMgr" }, data: { transferId: "tr_dup", operationId: "op_c_ok", reason: "Truck broke" } });
    const ingAfter = db.store.get("ingredients/ing1");
    assert.equal(ingAfter.branchStocks.ck, 20);
    assert.equal(ingAfter.branchInTransitStocks.b1, 0);
    const totalBatchQty = ingAfter.branchExpiryBatches.ck.reduce((s, b) => s + b.quantity, 0);
    assert.equal(totalBatchQty, 20);
    const movements = [...db.store.entries()].filter(([k]) => k.startsWith("stock_movements/")).map(([, v]) => v);
    assert.equal(movements.some((m) => m.movementType === "transfer_cancelled_return"), true);
});

test("receiveTransfer writes waste_entries for short-received ingredients and preserves discrepancyReason", async () => {
    const seed = {
        "Branch/b1": { name: "Branch 1" },
        "ingredients/ing1": { name: "Oil", isPerishable: false, branchStocks: { b1: 1 }, branchInTransitStocks: { b1: 10 } },
        "stock_transfers/tr_r": {
            id: "tr_r",
            transferNumber: "TR2-R",
            sourceBranchId: "ck",
            sourceBranchName: "CK",
            destinationBranchId: "b1",
            destinationBranchName: "Branch 1",
            branchIds: ["ck", "b1"],
            status: "in_transit",
            items: [
                { transferItemId: "l1", itemType: "ingredient", ingredientId: "ing1", ingredientName: "Oil", quantity: 6, unit: "L", unitCost: 5 },
                { transferItemId: "l2", itemType: "ingredient", ingredientId: "ing1", ingredientName: "Oil", quantity: 4, unit: "L", unitCost: 5 },
            ],
        },
    };
    const staff = { b1Mgr: { id: "b1Mgr", data: { role: "branch_manager", branchIds: ["b1"], name: "B1" } } };
    const { db, callables } = createHarness(seed, staff);
    await callables.ckReceiveTransferV2({
        auth: { uid: "b1Mgr" },
        data: {
            transferId: "tr_r",
            operationId: "op_rcv",
            receivedItems: [
                { transferItemId: "l1", receivedQuantity: 5, discrepancyReason: "Leaked jug" },
                { transferItemId: "l2", receivedQuantity: 4 },
            ],
        },
    });
    assert.equal(db.store.get("ingredients/ing1").branchStocks.b1, 10);
    assert.equal(db.store.get("ingredients/ing1").branchInTransitStocks.b1, 0);
    const wasteDocs = [...db.store.entries()].filter(([k]) => k.startsWith("waste_entries/")).map(([, v]) => v);
    assert.equal(wasteDocs.length, 1);
    assert.equal(wasteDocs[0].itemType, "ingredient");
    assert.equal(wasteDocs[0].quantity, 1);
    assert.equal(wasteDocs[0].reason, "Leaked jug");
});

test("cancelBulkOrder blocks when active linked transfers exist and amendBulkOrder validates stock + recalculates totals", async () => {
    const seed = {
        "Branch/b1": { name: "Branch 1", bulkIngredientReservations: { ing1: 10 } },
        "Branch/b1/bulkOrders/bo1": {
            status: "confirmed",
            totalAmount: 100,
            subtotal: 100,
            paidAmount: 20,
            taxAmount: 10,
            discount: 5,
            deliveryFee: 15,
            fulfillmentV2: {
                version: 2,
                lines: [
                    {
                        lineId: "l1",
                        menuItemId: "m1",
                        menuItemName: "Tray",
                        orderedQty: 10,
                        quantity: 10,
                        unitPrice: 10,
                        plannedTransferQty: 0,
                        receivedQty: 0,
                        localProducedQty: 0,
                        rawConsumedQty: 0,
                        ingredientClaims: [{ ingredientId: "ing1", quantityPerPortion: 1, totalQty: 10 }],
                    },
                ],
            },
        },
        "ingredients/ing1": { name: "Rice", branchStocks: { b1: 12 } },
        "stock_transfers/tr_blk": {
            branchIds: ["ck", "b1"],
            transferNumber: "TR2-BLK",
            status: "pending",
            items: [{ itemType: "dish", menuItemId: "m1", bulkOrderId: "bo1", quantity: 5 }],
        },
    };
    const staff = { mgr: { id: "mgr", data: { role: "branch_admin", branchIds: ["b1"], name: "Mgr" } } };
    const { db, callables } = createHarness(seed, staff);
    await assert.rejects(
        () => callables.bulkCancelOrderV2({ auth: { uid: "mgr" }, data: { branchId: "b1", bulkOrderId: "bo1", operationId: "op_bo_c" } }),
        (err) => err.code === "failed-precondition" && err.details?.reason === "active_transfers_exist",
    );
    await assert.rejects(
        () => callables.bulkAmendOrderV2({
            auth: { uid: "mgr" },
            data: { branchId: "b1", bulkOrderId: "bo1", operationId: "op_bo_a1", reason: "More guests", lines: [{ lineId: "l1", quantity: 15 }] },
        }),
        (err) => err.code === "failed-precondition" && err.details?.reason === "insufficient_ingredient_stock",
    );
    const amended = await callables.bulkAmendOrderV2({
        auth: { uid: "mgr" },
        data: { branchId: "b1", bulkOrderId: "bo1", operationId: "op_bo_a2", reason: "Small bump", lines: [{ lineId: "l1", quantity: 12 }] },
    });
    assert.equal(amended.totalAmount, 140); // 12*10 + 10 + 15 - 5
    assert.equal(amended.balanceDue, 120);
    assert.equal(amended.paymentStatus, "partial");
    assert.equal(db.store.get("Branch/b1").bulkIngredientReservations.ing1, 12);
});

test("fulfillBulkOrder does not double-consume lots across duplicate menuItemId lines and preserves fee fields", async () => {
    const seed = {
        "Branch/b1": { name: "Branch 1", bulkIngredientReservations: {} },
        "Branch/b1/bulkOrders/bo2": {
            status: "confirmed",
            eventName: "Gala",
            customerName: "Ali",
            totalAmount: 130,
            subtotal: 120,
            taxAmount: 10,
            discount: 5,
            deliveryFee: 5,
            paidAmount: 0,
            fulfillmentV2: {
                version: 2,
                lines: [
                    { lineId: "l1", menuItemId: "m1", menuItemName: "Tray", orderedQty: 5, quantity: 5, unitPrice: 12, plannedTransferQty: 0, receivedQty: 5, localProducedQty: 0, rawConsumedQty: 0, ingredientClaims: [] },
                    { lineId: "l2", menuItemId: "m1", menuItemName: "Tray", orderedQty: 5, quantity: 5, unitPrice: 12, plannedTransferQty: 0, receivedQty: 5, localProducedQty: 0, rawConsumedQty: 0, ingredientClaims: [] },
                ],
            },
        },
        "menu_items/m1": { name: "Tray", dishCost: 6, branchPortionStocks: { b1: { pos_sale: 0, bulk_order: { bo2: 6 } } } },
        "finished_dish_lots/lot_shared": {
            branchId: "b1",
            menuItemId: "m1",
            bulkOrderId: "bo2",
            state: "allocated",
            quantity: 6,
            unitCost: 6,
        },
    };
    const staff = { mgr: { id: "mgr", data: { role: "branch_manager", branchIds: ["b1"], name: "Mgr" } } };
    const { db, callables } = createHarness(seed, staff);
    const res = await callables.bulkFulfillOrderV2({
        auth: { uid: "mgr" },
        data: { branchId: "b1", bulkOrderId: "bo2", operationId: "op_f_dup", allowVariance: true, varianceReason: "Short cooked" },
    });
    assert.equal(res.status, "fulfilled");
    assert.equal(db.store.get("finished_dish_lots/lot_shared").quantity, 0);
    assert.equal(db.store.get("finished_dish_lots/lot_shared").state, "consumed");
    const posOrder = db.store.get(`Orders/${res.orderId}`);
    assert.equal(posOrder.subtotal, 120);
    assert.equal(posOrder.taxAmount, 10);
    assert.equal(posOrder.discount, 5);
    assert.equal(posOrder.deliveryFee, 5);
    assert.equal(posOrder.totalAmount, 130);
});

test("receiveTransfer releases plannedTransferQty even when accepted == 0", async () => {
    const seed = {
        "Branch/b1": { name: "Branch 1", bulkIngredientReservations: {} },
        "Branch/b1/bulkOrders/bo3": {
            status: "confirmed",
            fulfillmentV2: {
                version: 2,
                lines: [{ lineId: "l1", menuItemId: "m1", menuItemName: "Soup", orderedQty: 5, quantity: 5, unitPrice: 8, plannedTransferQty: 5, receivedQty: 0, localProducedQty: 0, rawConsumedQty: 0, ingredientClaims: [] }],
            },
        },
        "menu_items/m1": { name: "Soup", dishCost: 3, branchPortionStocks: { b1: { pos_sale: 0 } } },
        "finished_dish_lots/tl1": { transferId: "tr_z", transferItemId: "d1", state: "in_transit", branchId: "b1", menuItemId: "m1", quantity: 5, unitCost: 3 },
        "stock_transfers/tr_z": {
            id: "tr_z",
            transferNumber: "TR2-Z",
            sourceBranchId: "ck",
            sourceBranchName: "CK",
            destinationBranchId: "b1",
            destinationBranchName: "Branch 1",
            branchIds: ["ck", "b1"],
            status: "in_transit",
            items: [{ transferItemId: "d1", itemType: "dish", menuItemId: "m1", itemName: "Soup", quantity: 5, unit: "portions", unitCost: 3, bulkOrderId: "bo3", bulkOrderLineId: "l1" }],
        },
    };
    const staff = { mgr: { id: "mgr", data: { role: "branch_manager", branchIds: ["b1"], name: "Mgr" } } };
    const { db, callables } = createHarness(seed, staff);
    await callables.ckReceiveTransferV2({
        auth: { uid: "mgr" },
        data: { transferId: "tr_z", operationId: "op_z", receivedItems: [{ transferItemId: "d1", receivedQuantity: 0, discrepancyReason: "Spoiled" }] },
    });
    const bo = db.store.get("Branch/b1/bulkOrders/bo3");
    assert.equal(bo.fulfillmentV2.lines[0].plannedTransferQty, 0);
    assert.equal(bo.fulfillmentV2.lines[0].receivedQty, 0);
});
