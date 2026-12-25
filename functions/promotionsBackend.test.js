"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const admin = require("firebase-admin");

if (!admin.apps.length) {
    admin.initializeApp({ projectId: "test-project" });
}

const {
    normalizeCouponDoc,
    calculateCouponDiscount,
    evaluateCouponEligibility,
    evaluateComboAvailability,
    evaluatePromoSaleEligibility,
    computePromoSaleDiscount,
    normalizeChannelScope,
    buildAuditDiff,
    isMenuItemUnavailable,
    extractOrderComboCounts,
} = require("./promotionsBackend");

const { buildTalabatPromotionPayload } = require("./integrations/aggregatorCatalogClient");
const {
    SERVER_FUNCTION_FEATURE_REQUIREMENTS,
    normalizeServerFeatureMap,
    serverFunctionAllows,
} = require("./featureGate");
const { __private: aggPrivate } = require("./aggregatorControls");

test("normalizeCouponDoc aligns canonical and legacy fields and normalizes flat -> fixed", () => {
    const legacy = normalizeCouponDoc(
        {
            code: "save10",
            type: "flat",
            discount: 10,
            maxDiscount: 25,
            minOrderValue: 40,
            isActive: true,
            branchids: ["b1", "b1", "b2"],
            channelScope: ["Web", "POS", "talabat"],
            startDate: "2026-01-01T00:00:00Z",
            endDate: "2026-12-31T23:59:59Z",
            maxUses: 100,
            usageCount: 12,
            maxUsesPerUser: 2,
        },
        "legacy_id"
    );

    assert.equal(legacy.id, "legacy_id");
    assert.equal(legacy.code, "SAVE10");
    assert.equal(legacy.type, "fixed");
    assert.equal(legacy.value, 10);
    assert.equal(legacy.maxDiscount, 25);
    assert.equal(legacy.minSubtotal, 40);
    assert.equal(legacy.active, true);
    assert.deepEqual(legacy.branchIds, ["b1", "b2"]);
    assert.deepEqual(legacy.channelScope, ["direct_web", "pos", "talabat"]);
    assert.equal(legacy.maxUses, 100);
    assert.equal(legacy.usageCount, 12);
    assert.equal(legacy.maxUsesPerUser, 2);

    const canonical = normalizeCouponDoc(
        {
            code: "PCT20",
            type: "percentage",
            value: 20,
            max_discount: 15,
            min_subtotal: 50,
            active: true,
            valid_from: "2026-03-01T00:00:00Z",
            valid_until: "2026-04-01T00:00:00Z",
        },
        "PCT20"
    );
    assert.equal(canonical.type, "percentage");
    assert.equal(canonical.value, 20);
    assert.equal(canonical.maxDiscount, 15);
    assert.equal(canonical.minSubtotal, 50);
    assert.equal(canonical.active, true);
});

test("calculateCouponDiscount handles percentage, fixed, flat, maxDiscount cap, subtotal cap, and invalid bounds", () => {
    assert.equal(calculateCouponDiscount({ type: "percentage", value: 20, max_discount: 15 }, 100), 15);
    assert.equal(calculateCouponDiscount({ type: "percentage", value: 10, max_discount: 50 }, 80), 8);
    assert.equal(calculateCouponDiscount({ type: "fixed", value: 25 }, 100), 25);
    assert.equal(calculateCouponDiscount({ type: "flat", value: 25 }, 100), 25);
    assert.equal(calculateCouponDiscount({ type: "fixed", value: 120 }, 75), 75);
    assert.equal(calculateCouponDiscount({ type: "percentage", value: 150 }, 100), 0);
    assert.equal(calculateCouponDiscount({ type: "fixed", value: -5 }, 100), 0);
    assert.equal(calculateCouponDiscount({ type: "bogo", value: 10 }, 100), 0);
});

test("evaluateCouponEligibility checks active, type, value, dates, branch, channel, minSubtotal, and usage caps", () => {
    const now = new Date("2026-06-15T12:00:00Z");
    const base = {
        code: "SUMMER15",
        type: "percentage",
        value: 15,
        max_discount: 30,
        min_subtotal: 50,
        valid_from: "2026-06-01T00:00:00Z",
        valid_until: "2026-06-30T23:59:59Z",
        active: true,
        branchIds: ["branch_a"],
        channelScope: ["direct_web", "talabat"],
        maxUses: 10,
        usageCount: 3,
        maxUsesPerUser: 2,
    };

    assert.equal(
        evaluateCouponEligibility(base, { now, branchId: "branch_a", channel: "web", subtotal: 100, userUsageCount: 1 }).eligible,
        true
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, active: false }, { now }).reason,
        "inactive"
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, type: "bogo" }, { now }).reason,
        "invalid_type"
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, value: 0 }, { now }).reason,
        "invalid_value"
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, value: 105 }, { now }).reason,
        "invalid_value"
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, valid_from: "2026-06-20T00:00:00Z" }, { now }).reason,
        "not_started"
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, valid_until: "2026-06-10T00:00:00Z" }, { now }).reason,
        "expired"
    );
    assert.equal(
        evaluateCouponEligibility(base, { now, branchId: "branch_b", channel: "direct_web", subtotal: 100 }).reason,
        "branch_not_eligible"
    );
    assert.equal(
        evaluateCouponEligibility(base, { now, branchId: "branch_a", channel: "pos", subtotal: 100 }).reason,
        "channel_not_eligible"
    );
    assert.equal(
        evaluateCouponEligibility(base, { now, branchId: "branch_a", channel: "direct_web", subtotal: 30 }).reason,
        "min_subtotal_not_met"
    );
    assert.equal(
        evaluateCouponEligibility({ ...base, usageCount: 10 }, { now, branchId: "branch_a", channel: "direct_web", subtotal: 100 }).reason,
        "max_uses_reached"
    );
    assert.equal(
        evaluateCouponEligibility(base, { now, branchId: "branch_a", channel: "direct_web", subtotal: 100, userUsageCount: 2 }).reason,
        "user_limit_reached"
    );
});

test("evaluateComboAvailability respects active, unavailable component, branch, schedule in Asia/Qatar, and max qty", () => {
    // 2026-06-15T10:00:00Z is Monday 13:00 in Asia/Qatar (UTC+3)
    const now = new Date("2026-06-15T10:00:00Z");
    const combo = {
        isActive: true,
        isLimitedTime: true,
        startDate: "2026-06-01T00:00:00Z",
        endDate: "2026-06-30T23:59:59Z",
        branchIds: ["b1"],
        availableDays: [1, 2, 3],
        availableStartHour: 12,
        availableEndHour: 15,
        maxQuantityPerOrder: 3,
    };

    assert.equal(evaluateComboAvailability(combo, { now, branchId: "b1", quantity: 2 }).available, true);
    assert.equal(evaluateComboAvailability({ ...combo, hasUnavailableComponent: true }, { now, branchId: "b1" }).reason, "component_unavailable");
    assert.equal(evaluateComboAvailability(combo, { now, branchId: "b2" }).reason, "branch_not_eligible");
    assert.equal(evaluateComboAvailability(combo, { now, branchId: "b1", quantity: 4 }).reason, "max_quantity_exceeded");
    assert.equal(
        evaluateComboAvailability(combo, { now: new Date("2026-06-15T08:00:00Z"), branchId: "b1" }).reason,
        "outside_hours"
    );
    assert.equal(
        evaluateComboAvailability(combo, { now: new Date("2026-06-18T10:00:00Z"), branchId: "b1" }).reason,
        "day_not_eligible"
    );
});

test("promoSale eligibility and bounded discount calculation", () => {
    const now = new Date("2026-06-15T12:00:00Z");
    const promo = {
        isActive: true,
        discountType: "percentage",
        discountValue: 25,
        maxDiscountCap: 20,
        minOrderValue: 40,
        startDate: "2026-06-01T00:00:00Z",
        endDate: "2026-06-30T23:59:59Z",
        branchIds: ["b1"],
        channelScope: ["direct_web"],
    };

    assert.equal(evaluatePromoSaleEligibility(promo, { now, branchId: "b1", channel: "direct_web", subtotal: 100 }).eligible, true);
    assert.equal(computePromoSaleDiscount(promo, 100), 20);
    assert.equal(evaluatePromoSaleEligibility(promo, { now, branchId: "b1", channel: "pos", subtotal: 100 }).reason, "channel_not_eligible");
});

test("buildAuditDiff skips pure counter/timestamp updates and captures real changes", () => {
    assert.equal(
        buildAuditDiff(
            { code: "A", value: 10, usageCount: 1, updatedAt: "2026-01-01" },
            { code: "A", value: 10, usageCount: 2, updatedAt: "2026-01-02" }
        ),
        null
    );
    const diff = buildAuditDiff(
        { code: "A", value: 10, active: true },
        { code: "A", value: 20, active: true }
    );
    assert.equal(diff.actionType, "updated");
    assert.deepEqual(diff.changedFields, ["value"]);
    assert.deepEqual(diff.before, { value: 10 });
    assert.deepEqual(diff.after, { value: 20 });
});

test("isMenuItemUnavailable and extractOrderComboCounts detect 86d items and combo quantities", () => {
    assert.equal(isMenuItemUnavailable(null), true);
    assert.equal(isMenuItemUnavailable({ isAvailable: false }), true);
    assert.equal(isMenuItemUnavailable({ manually86d: true }), true);
    assert.equal(isMenuItemUnavailable({ isActive: false }), true);
    assert.equal(isMenuItemUnavailable({ isActive: true, isAvailable: true }), false);

    const counts = extractOrderComboCounts([
        { itemId: "m1", quantity: 2 },
        { comboId: "c1", isCombo: true, quantity: 2 },
        { itemId: "c1", isCombo: true, quantity: 1 },
        { comboId: "c2", quantity: 3 },
    ]);
    assert.equal(counts.get("c1"), 3);
    assert.equal(counts.get("c2"), 3);
    assert.equal(counts.has("m1"), false);
});

test("buildTalabatPromotionPayload validates type/value bounds and maps caps", () => {
    const validPct = buildTalabatPromotionPayload(
        {
            code: "tala20",
            type: "percentage",
            value: 20,
            min_subtotal: 50,
            max_discount: 25,
            maxUses: 100,
            maxUsesPerUser: 2,
            valid_from: "2026-06-01T00:00:00Z",
            valid_until: "2026-06-30T00:00:00Z",
            active: true,
        },
        "vendor_123"
    );
    assert.equal(validPct.payload.code, "TALA20");
    assert.equal(validPct.payload.type, "PERCENTAGE");
    assert.equal(validPct.payload.value, 20);
    assert.equal(validPct.payload.max_discount_amount, 25);
    assert.equal(validPct.payload.usage_limit, 100);
    assert.equal(validPct.payload.usage_limit_per_customer, 2);
    assert.equal(validPct.warnings.length, 2);

    const validFlat = buildTalabatPromotionPayload(
        { code: "FLAT10", type: "flat", value: 10, active: true },
        "vendor_123"
    );
    assert.equal(validFlat.payload.type, "AMOUNT");
    assert.equal(validFlat.payload.value, 10);

    assert.throws(
        () => buildTalabatPromotionPayload({ code: "BAD", type: "bogo", value: 10 }, "vendor_123"),
        /Unsupported coupon type/
    );
    assert.throws(
        () => buildTalabatPromotionPayload({ code: "ZERO", type: "fixed", value: 0 }, "vendor_123"),
        /greater than 0/
    );
    assert.throws(
        () => buildTalabatPromotionPayload({ code: "OVER", type: "percentage", value: 105 }, "vendor_123"),
        /exceed 100/
    );
    assert.throws(
        () => buildTalabatPromotionPayload({
            code: "DATES",
            type: "fixed",
            value: 5,
            valid_from: "2026-07-01T00:00:00Z",
            valid_until: "2026-06-01T00:00:00Z",
        }, "vendor_123"),
        /before valid_until/
    );
});

test("pushCouponToAggregator feature gate and promotion permission helper work correctly", () => {
    assert.ok(SERVER_FUNCTION_FEATURE_REQUIREMENTS.pushCouponToAggregator);
    const enabled = normalizeServerFeatureMap({
        promotions: { enabled: true, coupons: true },
    });
    const disabled = normalizeServerFeatureMap({
        promotions: { enabled: true, coupons: false },
    });
    assert.equal(serverFunctionAllows(enabled, "pushCouponToAggregator"), true);
    assert.equal(serverFunctionAllows(disabled, "pushCouponToAggregator"), false);

    assert.equal(aggPrivate._canManagePromotions({ role: "super_admin", isActive: true }), true);
    assert.equal(aggPrivate._canManagePromotions({ role: "branch_admin", isActive: true }), true);
    assert.equal(aggPrivate._canManagePromotions({ role: "cashier", isActive: true, permissions: { canManagePromotions: true } }), true);
    assert.equal(aggPrivate._canManagePromotions({ role: "cashier", isActive: true, permissions: {} }), false);
    assert.equal(aggPrivate._canManagePromotions({ role: "super_admin", isActive: false }), false);
    assert.deepEqual(normalizeChannelScope(["Web", "direct_web", "POS"]), ["direct_web", "pos"]);
});
