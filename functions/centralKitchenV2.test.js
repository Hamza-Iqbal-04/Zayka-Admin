"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { __test } = require("./centralKitchenV2");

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
