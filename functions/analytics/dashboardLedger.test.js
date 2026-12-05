const test = require("node:test");
const assert = require("node:assert/strict");

const { hasRelevantDashboardOrderChanges } = require("./dashboardLedger");

test("hasRelevantDashboardOrderChanges returns true on order creation", () => {
    assert.equal(hasRelevantDashboardOrderChanges(null, { status: "pending", totalAmount: 100 }), true);
});

test("hasRelevantDashboardOrderChanges returns true on order deletion", () => {
    assert.equal(hasRelevantDashboardOrderChanges({ status: "pending", totalAmount: 100 }, null), true);
});

test("hasRelevantDashboardOrderChanges returns false for non-revenue, non-status metadata updates", () => {
    const baseOrder = {
        status: "preparing",
        totalAmount: 150.50,
        branchIds: ["branch_1"],
        timestamp: "2026-10-05T12:00:00Z",
        items: [{ name: "Biryani", quantity: 2 }],
    };

    // Updating internal fields like pricingIntegrityVerified, fcmSentAt, dishCost, etc.
    const updatedOrder = {
        ...baseOrder,
        pricingIntegrityVerified: true,
        orderNumber: "ZKD-261005-001",
        orderNumberAssignedAt: "2026-10-05T12:00:01Z",
        fcmTokens: ["token_123"],
        adminNotificationSuccessCount: 2,
        metadata: { cashierId: "staff_4" },
    };

    assert.equal(hasRelevantDashboardOrderChanges(baseOrder, updatedOrder), false);
});

test("hasRelevantDashboardOrderChanges returns true when status changes", () => {
    const before = { status: "preparing", totalAmount: 50 };
    const after = { status: "delivered", totalAmount: 50 };
    assert.equal(hasRelevantDashboardOrderChanges(before, after), true);
});

test("hasRelevantDashboardOrderChanges returns true when amount changes", () => {
    const before = { status: "pending", totalAmount: 50 };
    const after = { status: "pending", totalAmount: 75 };
    assert.equal(hasRelevantDashboardOrderChanges(before, after), true);
});

test("hasRelevantDashboardOrderChanges returns true when item quantity changes", () => {
    const before = {
        status: "preparing",
        totalAmount: 100,
        items: [{ name: "Burger", quantity: 1 }],
    };
    const after = {
        status: "preparing",
        totalAmount: 100,
        items: [{ name: "Burger", quantity: 2 }],
    };
    assert.equal(hasRelevantDashboardOrderChanges(before, after), true);
});

test("hasRelevantDashboardOrderChanges returns true when branch changes", () => {
    const before = { status: "pending", totalAmount: 50, branchIds: ["branch_1"] };
    const after = { status: "pending", totalAmount: 50, branchIds: ["branch_2"] };
    assert.equal(hasRelevantDashboardOrderChanges(before, after), true);
});
