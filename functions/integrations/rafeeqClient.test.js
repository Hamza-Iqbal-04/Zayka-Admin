"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

const {
    RAFEEQ_CLIENT_ID,
    RAFEEQ_QA_BASE_URL,
    createRafeeqClient,
    loadRafeeqCredentials,
    normalizeBaseUrl,
} = require("./rafeeqClient");

test("normalizeBaseUrl keeps QA integration pinned to Rafeeq QA URL", () => {
    assert.equal(normalizeBaseUrl(RAFEEQ_QA_BASE_URL, "qa"), RAFEEQ_QA_BASE_URL);
    assert.throws(
        () => normalizeBaseUrl("https://api-pickanddrop.rafeeq.xyz", "qa"),
        /QA Rafeeq integration can only use/
    );
});

test("loadRafeeqCredentials uses the fixed Rafeeq client id", () => {
    const credentials = loadRafeeqCredentials();
    assert.equal(credentials.clientId, RAFEEQ_CLIENT_ID);
});

test("createRafeeqClient sends Rafeeq auth headers without bearer tokens", async () => {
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
