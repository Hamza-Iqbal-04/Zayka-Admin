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

test("computeBranchOpenStatusPayload correctly calculates manual override and next transition", () => {
    const mockTimestamp = {
        fromDate: (date) => ({ toDate: () => date, toMillis: () => date.getTime() }),
    };
    const mockFieldValue = {
        serverTimestamp: () => "SERVER_TIMESTAMP",
        increment: (val) => val,
    };

    // Case 1: Active schedule, closing manually -> override
    const activeScheduleData = {
        timezone: "Asia/Qatar",
        workingHours: {
            monday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
            tuesday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
            wednesday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
            thursday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
            friday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
            saturday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
            sunday: { isOpen: true, slots: [{ open: "00:00", close: "23:59" }] },
        },
    };

    const closingResult = __private.computeBranchOpenStatusPayload({
        data: activeScheduleData,
        isOpen: false,
        actorName: "admin@test.com",
        operationId: "op_close_1",
        Timestamp: mockTimestamp,
        FieldValue: mockFieldValue,
    });

    assert.equal(closingResult.isScheduleOpen, true);
    assert.equal(closingResult.updatePayload.isOpen, false);
    assert.equal(closingResult.updatePayload.manuallyClosed, true);
    assert.equal(closingResult.updatePayload.manuallyOpened, false);
    assert.equal(closingResult.updatePayload.statusReason, "Manually Closed (Override)");
    assert.ok(closingResult.updatePayload.nextStatusTransitionAt != null);

    // Case 2: Active schedule, opening -> follows schedule (not override)
    const openingResult = __private.computeBranchOpenStatusPayload({
        data: activeScheduleData,
        isOpen: true,
        actorName: "admin@test.com",
        operationId: "op_open_1",
        Timestamp: mockTimestamp,
        FieldValue: mockFieldValue,
    });

    assert.equal(openingResult.isScheduleOpen, true);
    assert.equal(openingResult.updatePayload.isOpen, true);
    assert.equal(openingResult.updatePayload.manuallyClosed, false);
    assert.equal(openingResult.updatePayload.manuallyOpened, false);
    assert.match(openingResult.updatePayload.statusReason, /Opened/);

    // Case 3: Off-hours schedule, opening manually -> override
    const closedScheduleData = {
        timezone: "Asia/Qatar",
        workingHours: {
            monday: { isOpen: false, slots: [] },
            tuesday: { isOpen: false, slots: [] },
            wednesday: { isOpen: false, slots: [] },
            thursday: { isOpen: false, slots: [] },
            friday: { isOpen: false, slots: [] },
            saturday: { isOpen: false, slots: [] },
            sunday: { isOpen: false, slots: [] },
        },
    };

    // Case 4: Missing working hours / empty data -> graceful fallback
    const emptyData = { timezone: "Invalid/Timezone" };
    const emptyResult = __private.computeBranchOpenStatusPayload({
        data: emptyData,
        isOpen: true,
        actorName: "admin@test.com",
        operationId: "op_empty",
        Timestamp: mockTimestamp,
        FieldValue: mockFieldValue,
    });
    assert.equal(emptyResult.isScheduleOpen, false);
    assert.equal(emptyResult.updatePayload.isOpen, true);
    assert.equal(emptyResult.updatePayload.manuallyOpened, true);
    assert.ok(emptyResult.updatePayload.nextStatusTransitionAt != null);

    // Case 5: Overnight schedule test (e.g., 20:00 to 04:00 next day)
    const overnightScheduleData = {
        timezone: "Asia/Qatar",
        workingHours: {
            monday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
            tuesday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
            wednesday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
            thursday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
            friday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
            saturday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
            sunday: { isOpen: true, slots: [{ open: "20:00", close: "04:00" }] },
        },
    };

    const overnightResult = __private.computeBranchOpenStatusPayload({
        data: overnightScheduleData,
        isOpen: true,
        actorName: "admin@test.com",
        operationId: "op_overnight",
        Timestamp: mockTimestamp,
        FieldValue: mockFieldValue,
    });
    assert.ok(overnightResult.updatePayload.nextStatusTransitionAt != null);
});

