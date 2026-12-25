"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

const {
    creditCompanyWalletTopUp,
    reserveDeliveryFeeForDispatch,
    confirmDeliveryFeeReservation,
    releaseDeliveryFeeReservation,
    deductDeliveryFeeForDispatch,
    creditRefundForCancelledDispatch,
    __private,
} = require("./companyWalletFunctions");
const { verifyWebhookSignature } = require("./integrations/myFatoorahClient");

function createMockFirestore(initialDocs = {}) {
    const store = new Map();
    for (const [path, data] of Object.entries(initialDocs)) {
        store.set(path, JSON.parse(JSON.stringify(data)));
    }

    const FieldValue = {
        serverTimestamp: () => "__SERVER_TS__",
    };

    function makeDocRef(collectionName, docId) {
        const path = `${collectionName}/${docId}`;
        return {
            path,
            id: docId,
            async get() {
                const val = store.get(path);
                return {
                    exists: val !== undefined,
                    data: () => (val ? JSON.parse(JSON.stringify(val)) : undefined),
                };
            },
            async set(data, options = {}) {
                const existing = store.get(path) || {};
                store.set(path, options.merge ? { ...existing, ...data } : { ...data });
            },
        };
    }

    const db = {
        collection(name) {
            return {
                doc(id) {
                    return makeDocRef(name, id);
                },
            };
        },
        async runTransaction(fn) {
            const tx = {
                async get(ref) {
                    const val = store.get(ref.path);
                    return {
                        exists: val !== undefined,
                        data: () => (val ? JSON.parse(JSON.stringify(val)) : undefined),
                    };
                },
                set(ref, data, options = {}) {
                    const existing = store.get(ref.path) || {};
                    store.set(ref.path, options.merge ? { ...existing, ...data } : { ...data });
                },
                update(ref, data) {
                    const existing = store.get(ref.path);
                    if (!existing) throw new Error(`Missing doc ${ref.path}`);
                    store.set(ref.path, { ...existing, ...data });
                },
            };
            return fn(tx);
        },
        _get(path) {
            return store.get(path);
        },
    };

    const logger = {
        info() {},
        warn() {},
        error() {},
    };

    return { db, FieldValue, logger };
}

test("walletDocId & helper status/config resolvers", () => {
    assert.equal(__private.walletDocId("branch_1"), "branch_wallet_branch_1");
    assert.throws(() => __private.walletDocId(""));

    assert.equal(__private.isPaidMyFatoorahStatus("Paid"), true);
    assert.equal(__private.isPaidMyFatoorahStatus("Captured"), true);
    assert.equal(__private.isPaidMyFatoorahStatus("Pending"), false);

    assert.equal(__private.isFailedMyFatoorahStatus("Failed"), true);
    assert.equal(__private.isFailedMyFatoorahStatus("Cancelled"), true);
    assert.equal(__private.isFailedMyFatoorahStatus("Paid"), false);

    assert.equal(
        __private.isCompanyWalletBillingEnabledForBranch(
            { walletBillingEnabled: true, branchWalletBillingEnabled: { b1: false } },
            "b1"
        ),
        false
    );
    assert.equal(
        __private.isCompanyWalletBillingEnabledForBranch(
            { walletBillingEnabled: false, branchWalletBillingEnabled: { b2: true } },
            "b2"
        ),
        true
    );

    assert.equal(
        __private.resolveRafeeqDeliveryFee(
            { riderRatePerDelivery: 9, branchRates: { b1: { riderRatePerDelivery: 11 } } },
            { deliveryFeeAmount: 10, branchDeliveryFees: { b2: 14 } },
            "b2"
        ),
        14
    );
    assert.equal(
        __private.resolveRafeeqDeliveryFee(
            { riderRatePerDelivery: 9, branchRates: { b1: { riderRatePerDelivery: 11 } } },
            { deliveryFeeAmount: 0 },
            "b1"
        ),
        11
    );

    const row = __private.formatTransactionRow("tx_1", {
        type: "credit",
        amount: 250.5,
        balanceAfter: 500,
        referenceId: "inv_99",
        description: "Top up",
        timestamp: new Date("2026-01-01T00:00:00.000Z"),
    });
    assert.equal(row.id, "tx_1");
    assert.equal(row.amount, 250.5);
    assert.equal(row.timestamp, "2026-01-01T00:00:00.000Z");
});

test("creditCompanyWalletTopUp credits idempotently and blocks underpaid amounts", async () => {
    const { db, FieldValue, logger } = createMockFirestore({
        "wallet_topups/inv_100": {
            branchId: "branch_a",
            walletId: "branch_wallet_branch_a",
            amount: 200,
            currency: "QAR",
            status: "pending",
        },
        "company_wallets/branch_wallet_branch_a": {
            branchId: "branch_a",
            balance: 50,
            currency: "QAR",
        },
    });

    const underpaid = await creditCompanyWalletTopUp({
        db,
        FieldValue,
        logger,
        invoiceId: "inv_100",
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 100, CurrencyIso: "QAR" },
    });
    assert.equal(underpaid.success, false);
    assert.equal(underpaid.status, "AmountMismatch");
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 50);

    const credited = await creditCompanyWalletTopUp({
        db,
        FieldValue,
        logger,
        invoiceId: "inv_100",
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 200, CurrencyIso: "QAR" },
    });
    assert.equal(credited.success, true);
    assert.equal(credited.alreadyCredited, false);
    assert.equal(credited.balanceAfter, 250);
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 250);
    assert.equal(db._get("wallet_topups/inv_100").status, "completed");

    // Second invocation must be idempotent
    const second = await creditCompanyWalletTopUp({
        db,
        FieldValue,
        logger,
        invoiceId: "inv_100",
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 200, CurrencyIso: "QAR" },
    });
    assert.equal(second.success, true);
    assert.equal(second.alreadyCredited, true);
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 250);
});

test("deductDeliveryFeeForDispatch & creditRefundForCancelledDispatch handle atomic debit + single refund", async () => {
    const { db, FieldValue, logger } = createMockFirestore({
        "company_wallets/branch_wallet_branch_a": {
            branchId: "branch_a",
            balance: 100,
            currency: "QAR",
        },
    });

    const debit1 = await deductDeliveryFeeForDispatch({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_777",
        feeAmount: 12,
    });
    assert.equal(debit1.deducted, true);
    assert.equal(debit1.balanceAfter, 88);

    // Duplicate debit for same order is ignored
    const debit2 = await deductDeliveryFeeForDispatch({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_777",
        feeAmount: 12,
    });
    assert.equal(debit2.deducted, false);
    assert.equal(debit2.alreadyDeducted, true);
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 88);

    // Refund restores exact debited fee once
    const refund1 = await creditRefundForCancelledDispatch({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_777",
        reason: "Cancelled before pickup",
    });
    assert.equal(refund1.refunded, true);
    assert.equal(refund1.amount, 12);
    assert.equal(refund1.balanceAfter, 100);

    const refund2 = await creditRefundForCancelledDispatch({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_777",
    });
    assert.equal(refund2.refunded, false);
    assert.equal(refund2.reason, "already_refunded");
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 100);

    // Overdraft rejected unless explicitly allowed
    await assert.rejects(
        () => deductDeliveryFeeForDispatch({
            db,
            FieldValue,
            logger,
            branchId: "branch_a",
            orderId: "ord_overdraft",
            feeAmount: 500,
        }),
        /Insufficient/i
    );
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 100);
});

test("W-C3: atomic reserve -> confirm / release delivery fee helpers prevent overdraft and double-release", async () => {
    const { db, FieldValue, logger } = createMockFirestore({
        "company_wallets/branch_wallet_branch_r": {
            branchId: "branch_r",
            balance: 20,
            currency: "QAR",
        },
    });

    // Overdraft rejected cleanly
    const over = await reserveDeliveryFeeForDispatch({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_too_big",
        amount: 25,
    });
    assert.equal(over.reserved, false);
    assert.equal(over.reason, "insufficient_balance");
    assert.equal(db._get("company_wallets/branch_wallet_branch_r").balance, 20);

    // Reserve succeeds & is idempotent
    const res1 = await reserveDeliveryFeeForDispatch({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_fail_1",
        amount: 12,
        currency: "QAR",
    });
    assert.equal(res1.reserved, true);
    assert.equal(res1.balanceAfter, 8);

    const res1Dup = await reserveDeliveryFeeForDispatch({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_fail_1",
        amount: 12,
    });
    assert.equal(res1Dup.reserved, true);
    assert.equal(res1Dup.alreadyReserved, true);
    assert.equal(db._get("company_wallets/branch_wallet_branch_r").balance, 8);

    // Release credits back exactly once
    const rel1 = await releaseDeliveryFeeReservation({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_fail_1",
        reason: "Rafeeq API timeout",
    });
    assert.equal(rel1.released, true);
    assert.equal(rel1.balanceAfter, 20);
    assert.ok(db._get("company_wallet_transactions/refund_rafeeq_fail_ord_fail_1"));

    const rel2 = await releaseDeliveryFeeReservation({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_fail_1",
    });
    assert.equal(rel2.released, false);
    assert.equal(rel2.alreadyReleased, true);
    assert.equal(db._get("company_wallets/branch_wallet_branch_r").balance, 20);

    // Reserve + Confirm blocks subsequent release
    const resOk = await reserveDeliveryFeeForDispatch({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_ok_1",
        amount: 10,
    });
    assert.equal(resOk.reserved, true);
    assert.equal(resOk.balanceAfter, 10);

    const conf1 = await confirmDeliveryFeeReservation({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_ok_1",
        externalOrderId: "RFQ-999",
    });
    assert.equal(conf1.confirmed, true);
    assert.equal(conf1.alreadyConfirmed, false);

    const conf2 = await confirmDeliveryFeeReservation({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_ok_1",
        externalOrderId: "RFQ-999",
    });
    assert.equal(conf2.confirmed, true);
    assert.equal(conf2.alreadyConfirmed, true);

    const relAfterConfirm = await releaseDeliveryFeeReservation({
        db, FieldValue, logger,
        branchId: "branch_r",
        orderId: "ord_ok_1",
    });
    assert.equal(relAfterConfirm.released, false);
    assert.equal(relAfterConfirm.reason, "already_confirmed");
    assert.equal(db._get("company_wallets/branch_wallet_branch_r").balance, 10);
});

test("H4: creditCompanyWalletTopUp enforces currency, CustomerReference, expectedAmount, ledger, overpayment, and blocks completed->failed regression", async () => {
    const { db, FieldValue, logger } = createMockFirestore({
        "wallet_topups/inv_h4": {
            branchId: "branch_a",
            walletId: "branch_wallet_branch_a",
            amount: 100,
            currency: "QAR",
            customerReference: "wallet_topup:branch_a:12345",
            status: "pending",
        },
        "wallet_topups/inv_zero": {
            branchId: "branch_a",
            walletId: "branch_wallet_branch_a",
            amount: 0,
            currency: "QAR",
            status: "pending",
        },
        "company_wallets/branch_wallet_branch_a": {
            branchId: "branch_a",
            balance: 0,
            currency: "QAR",
        },
    });

    const zeroExpected = await creditCompanyWalletTopUp({
        db, FieldValue, logger,
        invoiceId: "inv_zero",
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 50, CurrencyIso: "QAR" },
    });
    assert.equal(zeroExpected.success, false);
    assert.equal(zeroExpected.status, "InvalidExpectedAmount");

    const badCurrency = await creditCompanyWalletTopUp({
        db, FieldValue, logger,
        invoiceId: "inv_h4",
        statusData: {
            InvoiceStatus: "Paid",
            InvoiceValue: 100,
            CurrencyIso: "USD",
            CustomerReference: "wallet_topup:branch_a:12345",
        },
    });
    assert.equal(badCurrency.success, false);
    assert.equal(badCurrency.status, "CurrencyMismatch");

    const badRef = await creditCompanyWalletTopUp({
        db, FieldValue, logger,
        invoiceId: "inv_h4",
        statusData: {
            InvoiceStatus: "Paid",
            InvoiceValue: 100,
            CurrencyIso: "QAR",
            CustomerReference: "wallet_topup:branch_b:99999",
        },
    });
    assert.equal(badRef.success, false);
    assert.equal(badRef.status, "ReferenceMismatch");

    // Overpaid top-up credits expectedAmount, records overpayment flag and processed_payment_ids
    const ok = await creditCompanyWalletTopUp({
        db, FieldValue, logger,
        invoiceId: "inv_h4",
        statusData: {
            InvoiceStatus: "Paid",
            InvoiceValue: 125,
            CurrencyIso: "QAR",
            CustomerReference: "wallet_topup:branch_a:12345",
            PaymentId: "PAY_H4_1",
        },
    });
    assert.equal(ok.success, true);
    assert.equal(ok.amount, 100);
    assert.equal(ok.overpaid, true);
    assert.equal(ok.overpaidAmount, 25);
    assert.ok(db._get("processed_payment_ids/myfatoorah_PAY_H4_1"));
    assert.equal(db._get("wallet_topups/inv_h4").status, "completed");
    assert.equal(db._get("wallet_topups/inv_h4").overpaid, true);

    // Failed webhook must NOT regress completed -> failed
    await creditCompanyWalletTopUp({
        db, FieldValue, logger,
        invoiceId: "inv_h4",
        statusData: { InvoiceStatus: "Failed" },
    });
    assert.equal(db._get("wallet_topups/inv_h4").status, "completed");
});

test("W-C5: verifyWebhookSignature fails closed when webhookSecret is missing in production", async () => {
    const prevEmu = process.env.FUNCTIONS_EMULATOR;
    const prevAllow = process.env.ALLOW_UNSIGNED_WEBHOOK_IN_DEV;
    try {
        delete process.env.FUNCTIONS_EMULATOR;
        delete process.env.ALLOW_UNSIGNED_WEBHOOK_IN_DEV;
        const okProd = await verifyWebhookSignature(
            { headers: {}, body: { Data: { PaymentId: "123" } } },
            { secretOverride: "" }
        );
        assert.equal(okProd, false);

        process.env.ALLOW_UNSIGNED_WEBHOOK_IN_DEV = "true";
        const okEnvFlagIgnored = await verifyWebhookSignature(
            { headers: {}, body: { Data: { PaymentId: "123" } } },
            { secretOverride: "" }
        );
        assert.equal(okEnvFlagIgnored, false);

        process.env.FUNCTIONS_EMULATOR = "true";
        const okEmu = await verifyWebhookSignature(
            { headers: {}, body: { Data: { PaymentId: "123" } } },
            { secretOverride: "" }
        );
        assert.equal(okEmu, true);
    } finally {
        if (prevEmu === undefined) delete process.env.FUNCTIONS_EMULATOR;
        else process.env.FUNCTIONS_EMULATOR = prevEmu;
        if (prevAllow === undefined) delete process.env.ALLOW_UNSIGNED_WEBHOOK_IN_DEV;
        else process.env.ALLOW_UNSIGNED_WEBHOOK_IN_DEV = prevAllow;
    }
});

test("releaseDeliveryFeeReservation blocks subsequent creditRefundForCancelledDispatch double-refund", async () => {
    const { db, FieldValue, logger } = createMockFirestore({
        "company_wallets/branch_wallet_branch_a": {
            branchId: "branch_a",
            balance: 100,
            currency: "QAR",
        },
    });

    const reserved = await reserveDeliveryFeeForDispatch({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_no_double_refund",
        feeAmount: 15,
    });
    assert.equal(reserved.reserved, true);
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 85);

    // Release restores the reserved fee back to 100
    const released = await releaseDeliveryFeeReservation({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_no_double_refund",
        reason: "dispatch_api_failed",
    });
    assert.equal(released.released, true);
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 100);

    // A later cancel-refund call for the same order MUST NOT refund a second time
    const refundAttempt = await creditRefundForCancelledDispatch({
        db,
        FieldValue,
        logger,
        branchId: "branch_a",
        orderId: "ord_no_double_refund",
        reason: "cancelled_after_failed_dispatch",
    });
    assert.equal(refundAttempt.refunded, false);
    assert.equal(refundAttempt.reason, "already_released");
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 100);
});
