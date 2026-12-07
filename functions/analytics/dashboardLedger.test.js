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

test("applyDashboardOrderDelta matches calculateStatsFromOrders across create, status update, item update, and cancel transitions", () => {
    const {
        calculateStatsFromOrders,
        applyDashboardOrderDelta,
    } = require("./dashboardLedger");

    const nowMs = new Date("2026-10-05T14:00:00+03:00").getTime();

    const order1Pending = {
        id: "ord_1",
        status: "pending",
        Order_type: "delivery",
        source: "app",
        totalAmount: 100,
        branchIds: ["b1"],
        timestamp: "2026-10-05T12:15:00+03:00",
        items: [{ name: "Biryani", quantity: 2 }],
    };

    const order1Delivered = {
        ...order1Pending,
        status: "delivered",
    };

    const order1UpdatedItems = {
        ...order1Delivered,
        totalAmount: 120,
        items: [{ name: "Biryani", quantity: 3 }],
    };

    const order2Agg = {
        id: "ord_2",
        status: "delivered",
        Order_type: "delivery",
        source: "talabat",
        isAggregatorOrder: true,
        totalAmount: 80,
        aggregatorTotalDeduction: 16,
        branchIds: ["b1"],
        timestamp: "2026-10-05T13:10:00+03:00",
        items: [{ name: "Karachi", quantity: 1 }],
    };

    // Start empty and apply transitions incrementally
    let incremental = calculateStatsFromOrders([], nowMs);
    incremental = applyDashboardOrderDelta(incremental, null, order1Pending, nowMs);
    incremental = applyDashboardOrderDelta(incremental, order1Pending, order1Delivered, nowMs);
    incremental = applyDashboardOrderDelta(incremental, order1Delivered, order1UpdatedItems, nowMs);
    incremental = applyDashboardOrderDelta(incremental, null, order2Agg, nowMs);

    const expectedAfterAdd = calculateStatsFromOrders([order1UpdatedItems, order2Agg], nowMs);
    assert.deepEqual(incremental, expectedAfterAdd);

    // Cancel order1UpdatedItems -> should exclude from revenue, counts, bestSeller & hourlyData
    const order1Cancelled = { ...order1UpdatedItems, status: "cancelled" };
    incremental = applyDashboardOrderDelta(incremental, order1UpdatedItems, order1Cancelled, nowMs);

    const expectedAfterCancel = calculateStatsFromOrders([order1Cancelled, order2Agg], nowMs);
    assert.deepEqual(incremental, expectedAfterCancel);
    assert.equal(incremental.totalRevenue, 80);
    assert.equal(incremental.orderCount, 1);
    assert.equal(incremental.bestSeller, "Karachi x1");
    assert.equal(incremental.aggregatorSummary.netReceivable, 64);
});
