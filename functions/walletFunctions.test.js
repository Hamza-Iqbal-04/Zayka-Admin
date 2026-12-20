const test = require("node:test");
const assert = require("node:assert/strict");

const { __private } = require("./walletFunctions");

test("wallet settings normalize to safe defaults and explicit limits", () => {
    const settings = __private.normalizeSettings({
        enabled: true,
        currency: "qar",
        pointValueMinor: 25,
        currentRateVersion: 3,
        maxRedeemPercent: 50,
        maxDailyRedeemPoints: 200,
        minRedeemPoints: 5,
        maxRedeemPointsPerOrder: 100,
        holdTtlMinutes: 7,
        expiryEnabled: true,
        expiryDays: 365,
        apps: { qr: true, pos: true },
    });

    assert.equal(settings.enabled, true);
    assert.equal(settings.currency, "QAR");
    assert.equal(settings.pointValueMinor, 25);
    assert.equal(settings.currentRateVersion, 3);
    assert.equal(settings.maxRedeemPercent, 50);
    assert.equal(settings.maxDailyRedeemPoints, 200);
    assert.equal(settings.minRedeemPoints, 5);
    assert.equal(settings.maxRedeemPointsPerOrder, 100);
    assert.equal(settings.holdTtlMinutes, 7);
    assert.equal(settings.expiryEnabled, true);
    assert.equal(settings.expiryDays, 365);
    assert.equal(settings.apps.qr, true);
});

test("wallet identity uses stable hashed ids without exposing phone in document id", () => {
    const a = __private.walletIdFor("phone", "+97455001003");
    const b = __private.walletIdFor("phone", "+97455001003");
    const c = __private.walletIdFor("email", "guest@example.com");

    assert.equal(a, b);
    assert.match(a, /^phone_[a-f0-9]{40}$/);
    assert.notEqual(a, c);
    assert.equal(a.includes("55001003"), false);
});

test("point value conversion uses minor currency units", () => {
    const settings = __private.normalizeSettings({
        enabled: true,
        pointValueMinor: 10,
    });
    assert.equal(__private.pointsToMinor(25, settings), 250);
});

test("expiry lots are consumed FIFO by expiry date", () => {
    const lots = [
        { lotId: "late", pointsRemaining: 10, expiresAt: "2026-12-31T00:00:00.000Z" },
        { lotId: "early", pointsRemaining: 7, expiresAt: "2026-01-01T00:00:00.000Z" },
    ];

    const result = __private.consumeExpiryLots(lots, 9);
    assert.deepEqual(result.consumed, [
        { lotId: "early", points: 7 },
        { lotId: "late", points: 2 },
    ]);
    assert.equal(result.lots.length, 1);
    assert.equal(result.lots[0].lotId, "late");
    assert.equal(result.lots[0].pointsRemaining, 8);
});

test("phone and email normalization are conservative", () => {
    assert.equal(__private.normalizePhone("+974 5500-1003"), "+97455001003");
    assert.equal(__private.normalizePhone("123"), "");
    assert.equal(__private.normalizeEmail(" Guest@Example.COM "), "guest@example.com");
    assert.equal(__private.normalizeEmail("not-email"), "");
});

test("wallet hold ids are recovered from top-level and nested payment records", () => {
    const ids = __private.walletHoldIdsFromOrder({
        walletHoldIds: ["hold_top"],
        payments: [
            { method: "cash" },
            { method: "wallet_points", walletHoldId: "hold_payment" },
        ],
        payment: {
            paymentParts: [
                { walletHoldId: "hold_part" },
                { walletHoldId: "hold_payment" },
            ],
        },
    });

    assert.deepEqual(ids, ["hold_part", "hold_payment", "hold_top"]);
});

test("only unapplied admin credits are reversible", () => {
    assert.equal(__private.canReverseManualCredit({
        type: "admin_credit",
        status: "applied",
        pointsDelta: 25,
    }), true);
    assert.equal(__private.canReverseManualCredit({
        type: "admin_credit",
        status: "reversed",
        pointsDelta: 25,
    }), false);
    assert.equal(__private.canReverseManualCredit({
        type: "admin_debit",
        status: "applied",
        pointsDelta: -25,
    }), false);
    assert.equal(__private.canReverseManualCredit({
        type: "admin_credit",
        status: "applied",
        pointsDelta: 25,
        reversalTransactionId: "wallet_reverse_1",
    }), false);
});

test("assertHoldOwnership enforces customer hold isolation and staff branch access", () => {
    const ownerWalletId = __private.walletIdFor("phone", "+97455001003");
    const hold = {
        holdId: "hold_1",
        walletId: ownerWalletId,
        branchId: "branch_a",
        actor: { uid: "cust_1" },
    };

    // System actor always permitted
    assert.doesNotThrow(() => __private.assertHoldOwnership(hold, { kind: "system" }, "wallet_capture"));

    // Matching customer uid or phone walletId permitted
    assert.doesNotThrow(() => __private.assertHoldOwnership(hold, { kind: "customer", uid: "cust_1" }, "wallet_capture"));
    assert.doesNotThrow(() => __private.assertHoldOwnership(hold, { kind: "customer", uid: "other_uid", phone: "+97455001003" }, "wallet_capture"));

    // Different customer rejected
    assert.throws(
        () => __private.assertHoldOwnership(hold, { kind: "customer", uid: "attacker", phone: "+97499998888" }, "wallet_capture"),
        /permission/i
    );

    // Staff must match branch unless super_admin
    assert.doesNotThrow(() => __private.assertHoldOwnership(hold, { kind: "staff", role: "cashier", branchIds: ["branch_a"] }, "wallet_capture"));
    assert.throws(
        () => __private.assertHoldOwnership(hold, { kind: "staff", role: "cashier", branchIds: ["branch_b"] }, "wallet_capture"),
        /branch/i
    );
    assert.doesNotThrow(() => __private.assertHoldOwnership(hold, { kind: "staff", role: "super_admin", branchIds: [] }, "wallet_capture"));
});

test("wallet POS actions recognize POS User aliases while denying unrelated roles", () => {
    for (const role of ["cashier", "pos_user", "POS User", "pos-user", "pos_operator", "pos_cashier"]) {
        assert.equal(__private.canUsePos({ role }), true, `role=${role}`);
    }
    assert.equal(__private.canUsePos({ role: "staff", permissions: { canManagePOS: true } }), true);
    assert.equal(__private.canUsePos({ role: "staff", permissions: { permissions: { pos: true } } }), true);
    assert.equal(__private.canUsePos({ role: "chef", permissions: {} }), false);
    assert.equal(__private.canUsePos({}), false);
});
