"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

const {
    verifyWebhookSignature,
    __private: mfPrivate,
} = require("./myFatoorahClient");
const {
    __private: payPrivate,
} = require("../paymentFunctions");

test("MyFatoorah Webhook V2 canonical signature builds exact ordered fields and replaces nulls with empty strings", () => {
    const payload = {
        Event: { Code: 1, Name: "PAYMENT_STATUS_CHANGED" },
        Data: {
            Invoice: { Id: "6409988", Status: "PAID" },
            Transaction: { Status: "SUCCESS", PaymentId: null },
        },
    };
    assert.equal(
        mfPrivate.buildV2StatusChangedString(payload),
        "Invoice.Id=6409988,Invoice.Status=PAID,Transaction.Status=SUCCESS,Transaction.PaymentId="
    );
});

test("MyFatoorah verifyWebhookSignature validates authentic V2 HMAC-SHA256 Base64 signature", async () => {
    const secret = "test-webhook-secret-key";
    const payload = {
        Event: { Code: 1, Name: "PAYMENT_STATUS_CHANGED" },
        Data: {
            Invoice: { Id: "991122", Status: "PAID" },
            Transaction: { Status: "SUCCESS", PaymentId: "0707991122" },
        },
    };
    const rawMsg = mfPrivate.buildV2StatusChangedString(payload);
    const sig = mfPrivate.computeHmacBase64(rawMsg, secret);

    const ok = await verifyWebhookSignature(
        { headers: { "myfatoorah-signature": sig }, body: payload },
        { secretOverride: secret, requireSecret: true }
    );
    assert.equal(ok, true);
});

test("MyFatoorah verifyWebhookSignature validates V1 sorted flat Data signature", async () => {
    const secret = "flat-secret";
    const payload = {
        EventType: 1,
        Data: {
            PaymentId: "888111",
            CustomerReference: "ord_123",
            InvoiceStatus: "Paid",
            InvoiceError: null,
        },
    };
    const flat = mfPrivate.buildSortedFlatSignatureString(payload.Data);
    assert.equal(
        flat,
        "CustomerReference=ord_123,InvoiceError=,InvoiceStatus=Paid,PaymentId=888111"
    );
    const sig = mfPrivate.computeHmacBase64(flat, secret);
    const ok = await verifyWebhookSignature(
        { headers: { "MyFatoorah-Signature": sig }, body: payload },
        { secretOverride: secret, requireSecret: true }
    );
    assert.equal(ok, true);
});

test("MyFatoorah verifyWebhookSignature rejects tampered payload, missing signature, and missing required secret", async () => {
    const secret = "test-webhook-secret-key";
    const payload = {
        Data: {
            Invoice: { Id: "991122", Status: "PAID" },
            Transaction: { Status: "SUCCESS", PaymentId: "0707991122" },
        },
    };
    const validSig = mfPrivate.computeHmacBase64(mfPrivate.buildV2StatusChangedString(payload), secret);

    const tampered = {
        Data: {
            Invoice: { Id: "991122", Status: "PENDING" },
            Transaction: { Status: "SUCCESS", PaymentId: "0707991122" },
        },
    };
    assert.equal(
        await verifyWebhookSignature(
            { headers: { "myfatoorah-signature": validSig }, body: tampered },
            { secretOverride: secret, requireSecret: true }
        ),
        false
    );
    assert.equal(
        await verifyWebhookSignature(
            { headers: {}, body: payload },
            { secretOverride: secret, requireSecret: true }
        ),
        false
    );
    assert.equal(
        await verifyWebhookSignature(
            { headers: { "myfatoorah-signature": validSig }, body: payload },
            { secretOverride: "", requireSecret: true }
        ),
        false
    );
});

test("orderMatchesAuthUser authorizes customerId, userId, verified email, or phone while blocking mismatched users", () => {
    const auth = {
        uid: "uid_123",
        token: { email: "User@Example.com", email_verified: true, phone_number: "+97455001122" },
    };

    assert.equal(payPrivate.orderMatchesAuthUser({ customerId: "uid_123" }, auth), true);
    assert.equal(payPrivate.orderMatchesAuthUser({ userId: "uid_123" }, auth), true);
    assert.equal(payPrivate.orderMatchesAuthUser({ customerEmail: "user@example.com" }, auth), true);
    assert.equal(payPrivate.orderMatchesAuthUser({ customerPhone: "+97455001122" }, auth), true);
    assert.equal(payPrivate.orderMatchesAuthUser({ customerId: "other_user", userId: "other_uid" }, auth), false);
    assert.equal(
        payPrivate.orderMatchesAuthUser(
            { customerEmail: "user@example.com" },
            { uid: "other", token: { email: "User@Example.com", email_verified: false } }
        ),
        false
    );
});
