const test = require("node:test");
const assert = require("node:assert/strict");

const {
    hasRelevantDashboardOrderChanges,
    calculateStatsFromOrders,
    applyDashboardOrderDelta,
    isActive,
    isDelivered,
    isCancelledOrRefunded,
    isBillable,
    getQatarOperatingDayStr,
    computeOrderRevenueBreakdown,
    OPERATING_DAY_CUTOFF_HOUR,
} = require("./dashboardLedger");
const {
    computeRecurringExpenseAmount,
    computeBranchMonthlyPnl,
    computeBranchLiveSummary,
    safePercentage,
    COGS_BASIS,
} = require("./dashboardSummary");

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

test("calculateStatsFromOrders and applyDashboardOrderDelta subtract partial refunds and match hourly revenue", () => {
    const {
        calculateStatsFromOrders,
        applyDashboardOrderDelta,
    } = require("./dashboardLedger");

    const nowMs = new Date("2026-10-05T18:00:00+03:00").getTime();

    const orderFull = {
        id: "ord_ref_1",
        status: "delivered",
        Order_type: "delivery",
        source: "talabat",
        isAggregatorOrder: true,
        totalAmount: 100,
        aggregatorTotalDeduction: 20,
        branchIds: ["b1"],
        timestamp: "2026-10-05T15:10:00+03:00",
        items: [{ name: "Shawarma", quantity: 2 }],
    };

    const orderPartialRefund = {
        ...orderFull,
        refundAmount: 25,
    };

    const orderOverRefund = {
        id: "ord_ref_2",
        status: "paid",
        Order_type: "dine_in",
        source: "pos",
        totalAmount: 40,
        refundedAmount: 99, // Must clamp to order total (0 net revenue)
        branchIds: ["b1"],
        timestamp: "2026-10-05T16:20:00+03:00",
        items: [{ name: "Juice", quantity: 1 }],
    };

    const stats = calculateStatsFromOrders([orderPartialRefund, orderOverRefund], nowMs);
    assert.equal(stats.totalRevenue, 75);
    const hourlyTotal = Math.round(stats.hourlyData.reduce((sum, h) => sum + h.revenue, 0) * 100) / 100;
    assert.equal(hourlyTotal, stats.totalRevenue);
    assert.equal(stats.hourlyData[15].revenue, 75);
    assert.equal(stats.hourlyData[16].revenue, 0);
    assert.equal(stats.aggregatorSummary.grossSales, 75);
    assert.equal(stats.aggregatorSummary.deductions, 20);
    assert.equal(stats.aggregatorSummary.netReceivable, 55);

    // Incremental transition from full -> partial refund matches full recalculation
    let incremental = calculateStatsFromOrders([orderFull], nowMs);
    incremental = applyDashboardOrderDelta(incremental, orderFull, orderPartialRefund, nowMs);
    incremental = applyDashboardOrderDelta(incremental, null, orderOverRefund, nowMs);
    assert.deepEqual(incremental, stats);
});

test("hasRelevantDashboardOrderChanges detects partial refund and aggregator deduction updates", () => {
    const base = {
        status: "delivered",
        totalAmount: 100,
        isAggregatorOrder: true,
        source: "talabat",
        branchIds: ["b1"],
        timestamp: "2026-10-05T12:00:00Z",
        items: [{ name: "Burger", quantity: 1 }],
    };

    assert.equal(hasRelevantDashboardOrderChanges(base, { ...base, refundAmount: 15 }), true);
    assert.equal(hasRelevantDashboardOrderChanges(base, { ...base, refundedAmount: 10 }), true);
    assert.equal(hasRelevantDashboardOrderChanges(base, { ...base, aggregatorTotalDeduction: 22 }), true);
    assert.equal(hasRelevantDashboardOrderChanges(base, { ...base, aggregatorDeductionAmount: 18 }), true);
    assert.equal(hasRelevantDashboardOrderChanges(base, { ...base, aggregatorCommissionAmount: 12 }), true);
});

test("calculateStatsFromOrders uses refundedAmount when refundAmount is explicitly 0", () => {
    const nowMs = new Date("2026-10-05T18:00:00+03:00").getTime();
    const order = {
        id: "ord_ref_zero",
        status: "delivered",
        Order_type: "delivery",
        source: "app",
        totalAmount: 120,
        refundAmount: 0,
        refundedAmount: 50,
        branchIds: ["b1"],
        timestamp: "2026-10-05T15:10:00+03:00",
        items: [{ name: "Burger", quantity: 1 }],
    };

    const stats = calculateStatsFromOrders([order], nowMs);
    assert.equal(stats.totalRevenue, 70);
    assert.equal(stats.hourlyData[15].revenue, 70);
});

test("status classification handles void, voided, failed, served, done, settled, pickedup, and picked_up consistently", () => {
    const cancelledStatuses = ["cancelled", "canceled", "refunded", "void", "voided", "rejected", "failed"];
    for (const status of cancelledStatuses) {
        assert.equal(isCancelledOrRefunded({ status }), true, `expected ${status} cancelled/refunded`);
        assert.equal(isActive({ status }), false, `expected ${status} inactive`);
        assert.equal(isDelivered({ status }), false, `expected ${status} not delivered`);
    }

    const terminalDeliveredStatuses = [
        "delivered", "completed", "paid", "collected", "closed", "settled",
        "served", "done", "pickedup", "picked_up", "picked-up", "picked up",
    ];
    for (const status of terminalDeliveredStatuses) {
        assert.equal(isCancelledOrRefunded({ status }), false, `expected ${status} not cancelled`);
        assert.equal(isActive({ status }), false, `expected ${status} inactive`);
        assert.equal(isDelivered({ status }), true, `expected ${status} delivered`);
        assert.equal(isBillable({ status }), true, `expected ${status} billable`);
    }

    for (const status of ["pending", "preparing", "ready", "out_for_delivery"]) {
        assert.equal(isActive({ status }), true, `expected ${status} active`);
        assert.equal(isDelivered({ status }), false, `expected ${status} not delivered`);
        assert.equal(isCancelledOrRefunded({ status }), false, `expected ${status} not cancelled`);
    }
});

test("getQatarOperatingDayStr enforces 06:00 Asia/Qatar boundary and handles invalid dates safely", () => {
    // 05:59 QAT -> previous operating day
    assert.equal(getQatarOperatingDayStr(new Date("2026-10-05T05:59:59+03:00")), "2026-10-04");
    // 06:00 QAT -> current operating day
    assert.equal(getQatarOperatingDayStr(new Date("2026-10-05T06:00:00+03:00")), "2026-10-05");
    assert.equal(OPERATING_DAY_CUTOFF_HOUR, 6);

    // Invalid inputs must not throw and must return a valid YYYY-MM-DD date
    for (const bad of [null, undefined, new Date("invalid"), "not-a-date", NaN, {}]) {
        const result = getQatarOperatingDayStr(bad);
        assert.match(result, /^\d{4}-\d{2}-\d{2}$/);
    }
});

test("deliveryFeePaidByMerchant is included in aggDeductions and aggregatorSummary.companies is populated", () => {
    const nowMs = new Date("2026-10-05T18:00:00+03:00").getTime();
    const talabatOrder = {
        id: "ord_agg_1",
        status: "served",
        Order_type: "delivery",
        source: "talabat",
        isAggregatorOrder: true,
        totalAmount: 100,
        aggregatorTotalDeduction: 15,
        deliveryFeePaidByMerchant: 5,
        branchIds: ["b1"],
        timestamp: "2026-10-05T12:00:00+03:00",
        items: [{ name: "Kebab", quantity: 1 }],
    };
    const snoonuOrder = {
        id: "ord_agg_2",
        status: "picked_up",
        Order_type: "delivery",
        source: "snoonu",
        aggregatorName: "Snoonu",
        isAggregatorOrder: true,
        totalAmount: 80,
        commissionAmount: 12,
        deliveryFeePaidByMerchant: 4,
        aggregatorRiderMode: "own",
        ownRiderCost: 7,
        branchIds: ["b1"],
        timestamp: "2026-10-05T13:00:00+03:00",
        items: [{ name: "Fries", quantity: 2 }],
    };

    const stats = calculateStatsFromOrders([talabatOrder, snoonuOrder], nowMs);
    assert.equal(stats.activeOrders, 0);
    assert.equal(stats.deliveredOrders, 2);
    assert.equal(stats.billableOrderCount, 2);
    assert.equal(stats.aggregatorSummary.grossSales, 180);
    assert.equal(stats.aggregatorSummary.deductions, 36); // (15+5) + (12+4)
    assert.equal(stats.aggregatorSummary.ownRiderCost, 7);
    assert.equal(stats.aggregatorSummary.netReceivable, 144);
    assert.equal(stats.aggregatorSummary.netAfterOwnRiderCost, 137);
    assert.equal(stats.aggregatorSummary.companies.length, 2);
    assert.equal(stats.aggregatorSummary.companies[0].source, "talabat");
    assert.equal(stats.aggregatorSummary.companies[0].deductions, 20);
    assert.equal(stats.aggregatorSummary.companies[1].source, "snoonu");
    assert.equal(stats.aggregatorSummary.companies[1].deductions, 16);
    assert.equal(stats.aggregatorSummary.companies[1].ownRiderCost, 7);

    // Incremental parity
    let inc = calculateStatsFromOrders([], nowMs);
    inc = applyDashboardOrderDelta(inc, null, talabatOrder, nowMs);
    inc = applyDashboardOrderDelta(inc, null, snoonuOrder, nowMs);
    assert.deepEqual(inc, stats);
});

test("netRevenueExTax, taxTotal, tipsTotal, deliveryFeesTotal, and billableOrderCount are computed accurately", () => {
    const nowMs = new Date("2026-10-05T18:00:00+03:00").getTime();

    const billableWithTaxTip = {
        id: "ord_tax_1",
        status: "done",
        Order_type: "delivery",
        source: "pos",
        subtotal: 100,
        deliveryFee: 10,
        taxAmount: 5,
        tipAmount: 15,
        totalAmount: 130,
        branchIds: ["b1"],
        timestamp: "2026-10-05T14:00:00+03:00",
        items: [{ name: "Mandi", quantity: 1 }],
    };
    const billablePartialRefund = {
        id: "ord_tax_2",
        status: "settled",
        Order_type: "dine_in",
        source: "pos",
        subtotal: 100,
        taxAmount: 10,
        taxInclusive: true,
        tipAmount: 10,
        tipIncludedInTotal: true,
        totalAmount: 120,
        refundAmount: 60, // 50% refund -> scales tax & tip by 0.5
        branchIds: ["b1"],
        timestamp: "2026-10-05T15:00:00+03:00",
        items: [{ name: "Tea", quantity: 2 }],
    };
    const activePending = {
        id: "ord_open",
        status: "preparing",
        Order_type: "dine_in",
        source: "pos",
        totalAmount: 50,
        branchIds: ["b1"],
        timestamp: "2026-10-05T17:50:00+03:00",
        items: [{ name: "Water", quantity: 1 }],
    };
    const voidedOrder = {
        id: "ord_void",
        status: "void",
        totalAmount: 200,
        branchIds: ["b1"],
        timestamp: "2026-10-05T15:00:00+03:00",
    };
    const failedOrder = {
        id: "ord_fail",
        status: "failed",
        totalAmount: 90,
        branchIds: ["b1"],
        timestamp: "2026-10-05T15:00:00+03:00",
    };

    const breakdown1 = computeOrderRevenueBreakdown(billableWithTaxTip);
    assert.equal(breakdown1.netBillable, 130);
    assert.equal(breakdown1.taxAmount, 5);
    assert.equal(breakdown1.tipAmount, 15);
    assert.equal(breakdown1.deliveryFeeAmount, 10);
    assert.equal(breakdown1.netRevenueExTax, 110);

    const stats = calculateStatsFromOrders(
        [billableWithTaxTip, billablePartialRefund, activePending, voidedOrder, failedOrder],
        nowMs
    );
    assert.equal(stats.operatingDayCutoffHour, 6);
    assert.equal(stats.orderCount, 3); // void and failed excluded
    assert.equal(stats.billableOrderCount, 2); // pending excluded from billable
    assert.equal(stats.activeOrders, 1);
    assert.equal(stats.deliveredOrders, 2);
    assert.equal(stats.totalRevenue, 190); // 130 + (120 - 60)
    assert.equal(stats.taxTotal, 10); // 5 + 5
    assert.equal(stats.tipsTotal, 20); // 15 + 5
    assert.equal(stats.deliveryFeesTotal, 10);
    assert.equal(stats.netRevenueExTax, 160); // 110 + 50

    // Incremental parity
    let inc = calculateStatsFromOrders([], nowMs);
    for (const o of [billableWithTaxTip, billablePartialRefund, activePending, voidedOrder, failedOrder]) {
        inc = applyDashboardOrderDelta(inc, null, o, nowMs);
    }
    assert.deepEqual(inc, stats);
});

test("computeRecurringExpenseAmount applies exact frequency multipliers for monthly and daily periods", () => {
    const daysInMonth = 30;
    assert.equal(computeRecurringExpenseAmount({ amount: 10, frequency: "daily" }, "monthly", daysInMonth), 300);
    assert.equal(computeRecurringExpenseAmount({ amount: 10, frequency: "daily" }, "daily", daysInMonth), 10);

    assert.equal(Math.round(computeRecurringExpenseAmount({ amount: 70, frequency: "weekly" }, "monthly", daysInMonth) * 100) / 100, 300);
    assert.equal(computeRecurringExpenseAmount({ amount: 70, frequency: "weekly" }, "daily", daysInMonth), 10);

    assert.equal(Math.round(computeRecurringExpenseAmount({ amount: 140, frequency: "biweekly" }, "monthly", daysInMonth) * 100) / 100, 300);
    assert.equal(computeRecurringExpenseAmount({ amount: 140, frequency: "bi_weekly" }, "daily", daysInMonth), 10);

    assert.equal(computeRecurringExpenseAmount({ amount: 3000, frequency: "monthly" }, "monthly", daysInMonth), 3000);
    assert.equal(computeRecurringExpenseAmount({ amount: 3000, frequency: "monthly" }, "daily", daysInMonth), 100);

    assert.equal(computeRecurringExpenseAmount({ amount: 900, frequency: "quarterly" }, "monthly", daysInMonth), 300);
    assert.equal(Math.round(computeRecurringExpenseAmount({ amount: 912.5, frequency: "quarterly" }, "daily", daysInMonth) * 100) / 100, 10);

    assert.equal(computeRecurringExpenseAmount({ amount: 1200, frequency: "yearly" }, "monthly", daysInMonth), 100);
    assert.equal(computeRecurringExpenseAmount({ amount: 1200, frequency: "annual" }, "monthly", daysInMonth), 100);
    assert.equal(computeRecurringExpenseAmount({ amount: 365, frequency: "yearly" }, "daily", daysInMonth), 1);

    // Inactive recurring expense must return 0
    assert.equal(computeRecurringExpenseAmount({ amount: 1000, frequency: "monthly", isActive: false }, "monthly", daysInMonth), 0);
    assert.equal(computeRecurringExpenseAmount({ amount: 1000, frequency: "monthly", status: "paused" }, "monthly", daysInMonth), 0);
});

test("safePercentage prevents NaN and Infinity on zero or invalid denominators", () => {
    assert.equal(safePercentage(50, 0), 0);
    assert.equal(safePercentage(50, -10), 0);
    assert.equal(safePercentage(NaN, 100), 0);
    assert.equal(safePercentage(Infinity, 100), 0);
    assert.equal(safePercentage(25, 100, 1), 25);
    assert.equal(safePercentage(-15, 100, 1), -15);
});

test("computeBranchMonthlyPnl applies recurring frequency multipliers, includes ownRiderCost, and reports COGS basis", async () => {
    const mockExpenses = [
        {
            id: "exp_daily",
            data: () => ({
                amount: 10,
                status: "active",
                isRecurring: true,
                frequency: "daily",
                startDate: new Date("2026-09-01T00:00:00Z"),
                branchIds: ["b1"],
            }),
        },
        {
            id: "exp_yearly",
            data: () => ({
                amount: 1200,
                status: "active",
                isRecurring: true,
                frequency: "yearly",
                startDate: new Date("2026-01-01T00:00:00Z"),
                branchIds: ["b1"],
            }),
        },
        {
            id: "exp_inactive",
            data: () => ({
                amount: 500,
                status: "active",
                isActive: false,
                isRecurring: true,
                frequency: "monthly",
                startDate: new Date("2026-01-01T00:00:00Z"),
                branchIds: ["b1"],
            }),
        },
        {
            id: "exp_cogs",
            data: () => ({
                amount: 200,
                status: "completed",
                category: "COGS",
                sourceType: "purchase_order",
                isRecurring: false,
                startDate: new Date("2026-10-10T12:00:00+03:00"),
                branchIds: ["b1"],
            }),
        },
    ];

    const makeSnap = (docs) => ({ docs });
    const mockDb = {
        collection(name) {
            if (name === "DashboardStats") {
                return {
                    doc(id) {
                        return { id, _col: name };
                    },
                };
            }
            if (name === "config" || name === "settings") {
                return {
                    doc(id) {
                        return {
                            async get() {
                                if (name === "config" && id === "app_features") {
                                    return {
                                        exists: true,
                                        data: () => ({
                                            features: {
                                                settings: { enabled: true, menu_management: true },
                                                inventory: { enabled: true, stock_management: true },
                                                supply_chain: { enabled: true, ingredients: true, recipes: true },
                                            },
                                        }),
                                    };
                                }
                                return { exists: false };
                            },
                        };
                    },
                };
            }
            return {
                _name: name,
                _filters: [],
                where(field, op, value) {
                    const next = { ...this, _filters: [...this._filters, { field, op, value }] };
                    return next;
                },
                select() {
                    return this;
                },
                async get() {
                    if (name === "expenses") {
                        const isRecurringQuery = this._filters.some((f) => f.field === "isRecurring" && f.value === true);
                        if (isRecurringQuery) {
                            return makeSnap(mockExpenses.filter((d) => d.data().isRecurring === true));
                        }
                        return makeSnap(mockExpenses.filter((d) => d.data().isRecurring !== true));
                    }
                    return makeSnap([]);
                },
            };
        },
        async getAll(...refs) {
            return refs.map((ref) => {
                if (ref.id === "branch_b1_2026-10-05") {
                    return {
                        exists: true,
                        data: () => ({
                            totalRevenue: 1000,
                            orderCount: 10,
                            aggregatorSummary: { deductions: 50, ownRiderCost: 25 },
                        }),
                    };
                }
                return { exists: false };
            });
        },
    };

    // October has 31 days: daily(10)*31=310 + yearly(1200)/12=100 + aggDed(50) + ownRider(25) = 485
    const pnl = await computeBranchMonthlyPnl(mockDb, "b1", "2026-10");
    assert.equal(pnl.monthKey, "2026-10");
    assert.equal(pnl.operatingDayCutoffHour, 6);
    assert.equal(pnl.cogsBasis, COGS_BASIS);
    assert.equal(pnl.cogsBasis, "purchases_cash_basis");
    assert.equal(pnl.recipeStockControlEnabled, true);
    assert.equal(pnl.totalRevenue, 1000);
    assert.equal(pnl.totalCogs, 200);
    assert.equal(pnl.grossProfit, 800);
    assert.equal(pnl.totalAggregatorDeductions, 50);
    assert.equal(pnl.aggregatorOwnRiderCost, 25);
    assert.equal(pnl.totalOperatingExpenses, 485);
    assert.equal(pnl.netProfit, 315);
    assert.equal(pnl.foodCostPct, 20);
    assert.equal(pnl.netMarginPct, 31.5);
});
