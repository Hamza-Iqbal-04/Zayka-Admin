"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

const {
    RAFEEQ_QA_BASE_URL,
    createRafeeqClient,
    normalizeBaseUrl,
} = require("./rafeeqClient");

test("normalizeBaseUrl keeps QA integration pinned to Rafeeq QA URL", () => {
    assert.equal(normalizeBaseUrl(RAFEEQ_QA_BASE_URL, "qa"), RAFEEQ_QA_BASE_URL);
    assert.throws(
        () => normalizeBaseUrl("https://api-pickanddrop.rafeeq.xyz", "qa"),
        /QA Rafeeq integration can only use/
    );
});

test("createRafeeqClient sends Rafeeq auth headers without exposing credentials", async () => {
    const calls = [];
    const client = createRafeeqClient({
        baseUrl: RAFEEQ_QA_BASE_URL,
        environment: "qa",
        credentials: {
            clientId: "client-id",
            clientSecret: "client-secret",
        },
        fetchImpl: async (url, options) => {
            calls.push({ url, options });
            return {
                ok: true,
                status: 200,
                text: async () => JSON.stringify([{ id: 123 }]),
            };
        },
    });

    const result = await client.listOrders();
    assert.deepEqual(result, [{ id: 123 }]);
    assert.equal(calls[0].url, `${RAFEEQ_QA_BASE_URL}/api/v1/orders/`);
    assert.equal(calls[0].options.headers.r_client_id, "client-id");
    assert.equal(calls[0].options.headers.r_client_secret, "client-secret");
    assert.equal(calls[0].options.headers.Authorization, undefined);
    assert.equal(calls[0].options.headers.authorization, undefined);
});

test("cancelOrder coerces numeric string orderId to integer", async () => {
    const calls = [];
    const client = createRafeeqClient({
        environment: "qa",
        baseUrl: RAFEEQ_QA_BASE_URL,
        credentials: { clientId: "cid", clientSecret: "csec" },
        fetchImpl: async (url, options) => {
            calls.push({ url, options });
            return {
                ok: true,
                status: 200,
                text: async () => JSON.stringify({ status: "cancelled" }),
            };
        },
    });

    await client.cancelOrder("12345", "Test cancel");
    assert.equal(calls[0].url, `${RAFEEQ_QA_BASE_URL}/api/v1/orders/lms/cancel`);
    assert.deepEqual(JSON.parse(calls[0].options.body), {
        order_id: 12345,
        comment: "Test cancel",
    });

    await client.cancelOrder("abc-99", "");
    assert.deepEqual(JSON.parse(calls[1].options.body), {
        order_id: "abc-99",
        comment: "Cancelled from Qore OS",
    });
});

test("getIntegrationConfig preserves fallback, deliveryFee, walletBilling and allowProduction flags", () => {
    const { getIntegrationConfig } = require("./rafeeqClient");
    const cfg = getIntegrationConfig({
        apiIntegration: {
            enabled: true,
            allowProduction: true,
            fallbackEnabled: true,
            branchFallback: { b1: false, b2: true },
            walletBillingEnabled: false,
            branchWalletBillingEnabled: { b2: true },
            deliveryFeeAmount: 12.5,
            branchDeliveryFees: { b1: 15 },
        },
    });
    assert.equal(cfg.enabled, true);
    assert.equal(cfg.allowProduction, true);
    assert.equal(cfg.fallbackEnabled, true);
    assert.deepEqual(cfg.branchFallback, { b1: false, b2: true });
    assert.equal(cfg.walletBillingEnabled, false);
    assert.deepEqual(cfg.branchWalletBillingEnabled, { b2: true });
    assert.equal(cfg.deliveryFeeAmount, 12.5);
    assert.deepEqual(cfg.branchDeliveryFees, { b1: 15 });
});

test("normalizeBaseUrl respects options.allowProduction for production environment", () => {
    const { normalizeBaseUrl, RafeeqApiError } = require("./rafeeqClient");
    const prev = process.env.RAFEEQ_ALLOW_PRODUCTION;
    delete process.env.RAFEEQ_ALLOW_PRODUCTION;
    try {
        assert.throws(
            () => normalizeBaseUrl("https://api-pickanddrop.rafeeq.xyz", "production", { allowProduction: false }),
            (err) => err instanceof RafeeqApiError && err.code === "production_disabled"
        );
        const prodUrl = normalizeBaseUrl("https://api-pickanddrop.rafeeq.xyz/", "production", { allowProduction: true });
        assert.equal(prodUrl, "https://api-pickanddrop.rafeeq.xyz");
    } finally {
        if (prev !== undefined) process.env.RAFEEQ_ALLOW_PRODUCTION = prev;
    }
});
