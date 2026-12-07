"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

const {
    creditCompanyWalletTopUp,
    deductDeliveryFeeForDispatch,
    creditRefundForCancelledDispatch,
    __private,
} = require("./companyWalletFunctions");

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
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 100 },
    });
    assert.equal(underpaid.success, false);
    assert.equal(underpaid.status, "AmountMismatch");
    assert.equal(db._get("company_wallets/branch_wallet_branch_a").balance, 50);

    const credited = await creditCompanyWalletTopUp({
        db,
        FieldValue,
        logger,
        invoiceId: "inv_100",
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 200 },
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
        statusData: { InvoiceStatus: "Paid", InvoiceValue: 200 },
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
});
