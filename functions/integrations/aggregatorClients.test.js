"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const admin = require("firebase-admin");

if (!admin.apps.length) {
    admin.initializeApp({ projectId: "test-project" });
}

const {
    AGGREGATOR_DEFAULTS,
    resolveAggregatorBaseUrl,
    buildTokenCacheKey,
    setCachedToken,
    getCachedToken,
    invalidateCachedToken,
    inferTalabatAuthMode,
    inferKeetaApiProfile,
    buildKeetaSignature,
    executeRequest,
    classifyAxiosError,
} = require("./baseAggregatorClient");

const {
    __private: ingestionPrivate,
} = require("./aggregatorOrderIngestion");

const {
    __private: controlsPrivate,
} = require("../aggregatorControls");

test("resolveAggregatorBaseUrl returns unified documented defaults and honors overrides", () => {
    assert.equal(resolveAggregatorBaseUrl("talabat", "production"), AGGREGATOR_DEFAULTS.talabat.production);
    assert.equal(resolveAggregatorBaseUrl("talabat", "sandbox"), AGGREGATOR_DEFAULTS.talabat.sandbox);
    assert.equal(resolveAggregatorBaseUrl("keeta", "production"), "https://open.mykeeta.com");
    assert.equal(resolveAggregatorBaseUrl("keeta", "sandbox", "https://custom.keeta.test/"), "https://custom.keeta.test");
});

test("buildTokenCacheKey isolates sandbox, production, and auth variants", () => {
    const k1 = buildTokenCacheKey("talabat", "https://integration-middleware.stg.restaurant-partners.com", "user_1", "dh_v2_login");
    const k2 = buildTokenCacheKey("talabat", "https://integration-middleware.restaurant-partners.com", "user_1", "dh_v2_login");
    assert.notEqual(k1, k2);

    setCachedToken(k1, "tok_sandbox", 3600);
    assert.equal(getCachedToken(k1).token, "tok_sandbox");
    assert.equal(getCachedToken(k2), null);
    invalidateCachedToken(k1);
    assert.equal(getCachedToken(k1), null);
});

test("inferTalabatAuthMode & inferKeetaApiProfile select protocol automatically or by override", () => {
    assert.equal(inferTalabatAuthMode("https://integration-middleware.stg.restaurant-partners.com"), "dh_v2_login");
    assert.equal(inferTalabatAuthMode("https://talabat.partner.deliveryhero.io"), "oauth_token");
    assert.equal(inferTalabatAuthMode("https://integration-middleware.stg.restaurant-partners.com", "oauth_token"), "oauth_token");

    assert.equal(inferKeetaApiProfile("https://open.mykeeta.com"), "open_platform");
    assert.equal(inferKeetaApiProfile("https://custom-proxy.example.com"), "middleware_proxy");
});

test("buildKeetaSignature sorts parameters ASCII-wise and excludes sig field", () => {
    const url = "https://open.mykeeta.com/api/open/order/confirm";
    const params = {
        timestamp: 1700000000,
        appId: "app_1",
        accessToken: "tok_9",
        shopId: "shop_42",
        sig: "should_be_ignored",
    };
    const expectedRaw = `${url}accessToken=tok_9&appId=app_1&shopId=shop_42&timestamp=1700000000secret_xyz`;
    const expectedHash = crypto.createHash("sha256").update(expectedRaw, "utf8").digest("hex");

    assert.equal(buildKeetaSignature(url, params, "secret_xyz"), expectedHash);
});

test("executeRequest refreshes expired token once on 401 and retries", async () => {
    const cacheKey = buildTokenCacheKey("talabat", "https://integration-middleware.stg.restaurant-partners.com", "k", "dh_v2_login");
    setCachedToken(cacheKey, "stale_tok", 3600);

    let calls = 0;
    let refreshed = false;

    const result = await executeRequest(
        "talabat_test_refresh",
        "probe",
        async () => {
            calls += 1;
            if (calls === 1) {
                throw classifyAxiosError({ response: { status: 401, data: { error: "expired" } } });
            }
            return { data: { ok: true } };
        },
        {
            tokenCacheKey: cacheKey,
            onAuthRefresh: async () => {
                refreshed = true;
            },
        }
    );

    assert.equal(calls, 2);
    assert.equal(refreshed, true);
    assert.equal(result.data.ok, true);
});

test("_collectStoreIds and _validateConfig accept branchStoreIds when default storeId is empty", () => {
    const cfg = {
        sourceKey: "talabat",
        orderApiConfig: {
            enabled: true,
            apiKey: "dh_user",
            apiSecret: "dh_pass",
            storeId: "",
            branchStoreIds: { b1: "vendor_101", b2: "vendor_102" },
        },
    };
    assert.deepEqual(ingestionPrivate._collectStoreIds(cfg.orderApiConfig), ["vendor_101", "vendor_102"]);
    assert.deepEqual(ingestionPrivate._validateConfig(cfg), { valid: true });

    const missingSecretTalabat = {
        sourceKey: "talabat",
        orderApiConfig: {
            enabled: true,
            apiKey: "dh_user",
            apiSecret: "",
            storeId: "vendor_101",
        },
    };
    assert.equal(ingestionPrivate._validateConfig(missingSecretTalabat).reason, "api_secret_not_set_or_still_masked");
});

test("_assertBranchAccess rejects empty branchIds for non-super-admins", () => {
    assert.throws(
        () => controlsPrivate._assertBranchAccess({ role: "staff", branchIds: [] }, "branch_1"),
        /does not have access/i
    );
    assert.doesNotThrow(
        () => controlsPrivate._assertBranchAccess({ role: "branch_admin", branchIds: ["branch_1"] }, "branch_1")
    );
    assert.doesNotThrow(
        () => controlsPrivate._assertBranchAccess({ role: "super_admin", branchIds: [] }, "branch_1")
    );
});
