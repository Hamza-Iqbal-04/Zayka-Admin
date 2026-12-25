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
        { lotId: "early", points: 7, expiresAt: "2026-01-01T00:00:00.000Z" },
        { lotId: "late", points: 2, expiresAt: "2026-12-31T00:00:00.000Z" },
    ]);
    assert.equal(result.lots.length, 1);
    assert.equal(result.lots[0].lotId, "late");
    assert.equal(result.lots[0].pointsRemaining, 8);
});

test("M8: restoreExpiryLots preserves original lot expiresAt timestamps", () => {
    const settings = __private.normalizeSettings({
        enabled: true,
        expiryEnabled: true,
        expiryDays: 365,
    });
    const consumedLots = [
        { lotId: "early", points: 7, expiresAt: "2026-01-01T00:00:00.000Z" },
        { lotId: "late", points: 2, expiresAt: "2026-12-31T00:00:00.000Z" },
    ];
    const restored = __private.restoreExpiryLots([], "refund_op_1", 9, settings, consumedLots);
    assert.equal(restored.length, 2);
    assert.equal(restored[0].expiresAt, "2026-01-01T00:00:00.000Z");
    assert.equal(restored[0].pointsRemaining, 7);
    assert.equal(restored[1].expiresAt, "2026-12-31T00:00:00.000Z");
    assert.equal(restored[1].pointsRemaining, 2);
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

test("W-C1: selectAndVerifyWalletIdentity rejects spoofed phone paired with own uid and unverified email", () => {
    const customer = {
        kind: "customer",
        uid: "attacker_uid",
        auth: {
            uid: "attacker_uid",
            token: {
                phone_number: "+97455000001",
                email: "attacker@example.com",
                email_verified: false,
            },
        },
    };

    // Mixed victim phone + attacker uid MUST be rejected because selected candidate is phone
    assert.throws(
        () => __private.selectAndVerifyWalletIdentity({ phone: "+97455999999", uid: "attacker_uid" }, customer),
        /own wallet/i
    );

    // Unverified email MUST be rejected
    assert.throws(
        () => __private.selectAndVerifyWalletIdentity({ email: "attacker@example.com" }, customer),
        /own wallet/i
    );

    // Verified email passes
    const verifiedCustomer = {
        ...customer,
        auth: { uid: "attacker_uid", token: { ...customer.auth.token, email_verified: true } },
    };
    const emailIdentity = __private.selectAndVerifyWalletIdentity({ email: "attacker@example.com" }, verifiedCustomer);
    assert.equal(emailIdentity.identityType, "email");

    // Matching own phone passes
    const phoneIdentity = __private.selectAndVerifyWalletIdentity({ phone: "+97455000001" }, customer);
    assert.equal(phoneIdentity.identityType, "phone");

    // Matching own uid passes when phone not supplied
    const uidIdentity = __private.selectAndVerifyWalletIdentity({ uid: "attacker_uid" }, customer);
    assert.equal(uidIdentity.identityType, "uid");
});

test("W-C2: verifyHoldMatchesOrder blocks cross-customer, cross-branch, and cross-draft capture", () => {
    const ownerWalletId = __private.walletIdFor("phone", "+97455001003");
    const hold = {
        holdId: "hold_abc",
        walletId: ownerWalletId,
        branchId: "branch_a",
        orderDraftId: "draft_1",
    };

    // Matching order succeeds
    assert.doesNotThrow(() => __private.verifyHoldMatchesOrder(hold, {
        branchId: "branch_a",
        orderDraftId: "draft_1",
        customerPhone: "+97455001003",
    }, "order_1"));

    // Cross-branch rejected
    assert.throws(
        () => __private.verifyHoldMatchesOrder(hold, { branchId: "branch_b", orderDraftId: "draft_1" }, "order_1"),
        /branch/i
    );

    // Cross-draft rejected
    assert.throws(
        () => __private.verifyHoldMatchesOrder(hold, { branchId: "branch_a", orderDraftId: "draft_2" }, "order_1"),
        /draft/i
    );

    // Cross-customer rejected
    assert.throws(
        () => __private.verifyHoldMatchesOrder(hold, {
            branchId: "branch_a",
            orderDraftId: "draft_1",
            customerPhone: "+97455999999",
        }, "order_1"),
        /customer/i
    );
});

test("H1: redemption cap requires orderAmountMinor when maxRedeemPercent < 100 and blocks customer pos spoofing", () => {
    const settings = __private.normalizeSettings({ enabled: true, maxRedeemPercent: 50, pointValueMinor: 100 });
    assert.throws(() => __private.validateRedemptionCaps(5, 0, settings), /order amount/i);
    assert.doesNotThrow(() => __private.validateRedemptionCaps(5, 2000, settings));
    assert.throws(() => __private.validateRedemptionCaps(15, 2000, settings), /percentage/i);

    assert.throws(() => __private.resolveHoldSourceApp("pos", { kind: "customer" }), /source app/i);
    assert.throws(() => __private.resolveHoldSourceApp("admin", { kind: "customer" }), /source app/i);
    assert.equal(__private.resolveHoldSourceApp("user_app", { kind: "customer" }), "user_app");
    assert.equal(__private.resolveHoldSourceApp("qr", { kind: "customer" }), "qr");
    assert.equal(__private.resolveHoldSourceApp("pos", { kind: "staff" }), "pos");
});

test("H6: branch-scoped staff fail closed on empty branch assignment", () => {
    assert.throws(
        () => __private.assertHoldOwnership({ holdId: "h1", branchId: "" }, { kind: "staff", role: "branch_admin", branchIds: ["branch_a"] }, "wallet_capture"),
        /branch/i
    );
    assert.throws(
        () => __private.assertActorCanAccessWalletAccount({ kind: "staff", role: "branch_admin", branchIds: ["branch_a"] }, { branchIds: [] }, "wallet_list"),
        /branch/i
    );
    assert.doesNotThrow(
        () => __private.assertActorCanAccessWalletAccount({ kind: "staff", role: "super_admin", branchIds: [] }, { branchIds: [] }, "wallet_list")
    );
});

test("M4: isPaidOrder handles fractional amounts like 0.75 QAR", () => {
    assert.equal(__private.isPaidOrder({ paidAmount: 0.75 }), true);
    assert.equal(__private.isPaidOrder({ amountPaid: 0.01 }), true);
    assert.equal(__private.isPaidOrder({ collectedAmount: "0.50" }), true);
    assert.equal(__private.isPaidOrder({ paidAmount: 0, paymentStatus: "unpaid" }), false);
});

test("walletHoldIdsFromOrder recovers walletPendingHoldIds and nested splits", () => {
    const ids = __private.walletHoldIdsFromOrder({
        walletPendingHoldIds: ["hold_pending_1"],
        splits: [
            { method: "card", amount: 10 },
            { method: "wallet_points", walletHoldId: "hold_split_1" },
            { method: "wallet_points", walletHoldId: "hold_pending_1" },
        ],
    });
    assert.deepEqual(ids, ["hold_pending_1", "hold_split_1"]);
});

test("cross-branch and cross-customer IDOR guards block mismatched actors and orders", () => {
    const victimWalletId = __private.walletIdFor("phone", "+97455112233");
    const hold = {
        holdId: "hold_idor",
        walletId: victimWalletId,
        branchId: "branch_a",
        orderDraftId: "draft_a",
        actor: { uid: "victim_uid" },
    };

    // Another branch's manager cannot capture or release branch_a hold
    assert.throws(
        () => __private.assertHoldOwnership(hold, { kind: "staff", role: "branch_admin", branchIds: ["branch_b"] }, "wallet_capture"),
        /branch/i
    );
    // Customer cannot capture hold onto another customer's order via email mismatch
    assert.throws(
        () => __private.verifyHoldMatchesOrder(hold, {
            branchId: "branch_a",
            orderDraftId: "draft_a",
            customerPhone: "+97455999000",
        }, "order_victim"),
        /customer/i
    );
    // Waiter / unrelated role cannot call POS wallet actions
    assert.equal(__private.canUsePos({ role: "driver", permissions: {} }), false);
});

test("3dp currency minor divisor maps KWD/BHD/OMR/JOD/TND to 1000 and QAR to 100", () => {
    assert.equal(__private.currencyMinorDivisor("QAR"), 100);
    assert.equal(__private.currencyMinorDivisor("USD"), 100);
    assert.equal(__private.currencyMinorDivisor("KWD"), 1000);
    assert.equal(__private.currencyMinorDivisor("bhd"), 1000);
    assert.equal(__private.currencyMinorDivisor("OMR"), 1000);
    assert.equal(__private.currencyMinorDivisor("JOD"), 1000);
    assert.equal(__private.currencyMinorDivisor("TND"), 1000);
});
