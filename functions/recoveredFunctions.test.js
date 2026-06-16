const test = require("node:test");
const assert = require("node:assert/strict");

const {
    normalizeServerFeatureMap,
} = require("./featureGate");
const {
    __private,
} = require("./recoveredFunctions");

test("background report sections are limited by enabled report tier", () => {
    const basic = normalizeServerFeatureMap({
        reports: { enabled: true, sales_report: true, finance_report: false, operations_report: false },
    });
    const allowed = __private.allowedReportSectionsForFeatures(basic);
    assert.equal(allowed.has("sales_summary"), true);
    assert.equal(allowed.has("order_details"), true);
    assert.equal(allowed.has("cash_flow"), false);
    assert.equal(allowed.has("inventory_stock"), false);
});

test("transfer item normalization rejects malformed rows", () => {
    assert.throws(() => __private.normalizeTransferItems([{ ingredientId: "ing1", quantity: 0 }]));
    assert.throws(() => __private.normalizeTransferItems([{ itemType: "dish", quantity: 1 }]));
    const rows = __private.normalizeTransferItems([
        { ingredientId: "ing1", ingredientName: "Flour", quantity: "2.5", costPerUnit: "3" },
        { itemType: "dish", menuItemId: "dish1", itemName: "Combo", quantity: 2, pricePerUnit: 10 },
    ]);
    assert.equal(rows.length, 2);
    assert.equal(rows[0].quantity, 2.5);
    assert.equal(rows[1].itemType, "dish");
});

test("unit conversion covers common stock units", () => {
    assert.equal(__private.convertUnit(1, "kg", "g"), 1000);
    assert.equal(__private.convertUnit(500, "g", "kg"), 0.5);
    assert.equal(__private.convertUnit(2, "l", "ml"), 2000);
    assert.equal(__private.convertUnit(3, "piece", "pcs"), 3);
    assert.equal(__private.convertUnit(1, "kg", "ml"), null);
});

test("perishable FIFO skips expired and unknown-expiry stock", () => {
    const admin = {
        firestore: {
            Timestamp: {
                fromDate: (date) => ({ toDate: () => date, _date: date }),
            },
        },
    };
    const future = new Date(Date.now() + 24 * 60 * 60 * 1000);
    const past = new Date(Date.now() - 24 * 60 * 60 * 1000);
    const mutation = __private.consumeFifo(admin, [
        { batchId: "expired", quantity: 10, expiryDate: past, receivedAt: past, status: "active" },
        { batchId: "unknown", quantity: 10, receivedAt: past, status: "unknown_expiry" },
        { batchId: "good", quantity: 8, expiryDate: future, receivedAt: past, status: "active" },
    ], 5);
    assert.equal(mutation.appliedQuantity, 5);
    assert.equal(mutation.clamped, false);
    assert.equal(mutation.allocations.length, 1);
    assert.equal(mutation.allocations[0].batchId, "good");
});
