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
    resolveStoreIdForBranch,
    normalizeWebhookSignature,
    safeTimingEqual,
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

const { mapTalabatOrder, normalizeTalabatOrderPayload } = require("./talabatClient");
const { mapKeetaOrder, normalizeKeetaOrderPayload } = require("./keetaClient");
const { mapSnoonuOrder, normalizeSnoonuOrderPayload } = require("./snoonuClient");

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

test("inferKeetaApiProfile detects Keeta sandbox-open.mykeeta.com as open_platform", () => {
    assert.equal(inferKeetaApiProfile("https://sandbox-open.mykeeta.com"), "open_platform");
    assert.equal(inferKeetaApiProfile("https://sandbox-open.keeta.com"), "open_platform");
    assert.equal(inferKeetaApiProfile("https://open.mykeeta.com"), "open_platform");
    assert.equal(inferKeetaApiProfile("https://proxy.example.com"), "middleware_proxy");
});

test("resolveStoreIdForBranch prioritizes branch mapping over default storeId", () => {
    const orderApi = {
        storeId: "default_store",
        branchStoreIds: {
            al_meera: "vendor_al_meera",
            dar_salam: "vendor_dar_salam",
        },
    };
    assert.equal(resolveStoreIdForBranch(orderApi, ["dar_salam"]), "vendor_dar_salam");
    assert.equal(resolveStoreIdForBranch(orderApi, ["unknown_branch"]), "default_store");
    assert.equal(resolveStoreIdForBranch({ branchStoreIds: { b1: "v1" } }, [], ["fallback_v"]), "fallback_v");
    assert.equal(resolveStoreIdForBranch({ branchStoreIds: { b1: "v1" } }, []), "v1");
});

test("normalizeWebhookSignature strips sha256= prefix and safeTimingEqual matches securely", () => {
    assert.equal(normalizeWebhookSignature("sha256=abcdef1234"), "abcdef1234");
    assert.equal(normalizeWebhookSignature("  SHA256=xyz987  "), "xyz987");
    assert.equal(normalizeWebhookSignature(""), "");
    assert.equal(safeTimingEqual("abc123", "abc123"), true);
    assert.equal(safeTimingEqual("abc123", "abc124"), false);
    assert.equal(safeTimingEqual("short", "muchlonger"), false);
});

test("wrapped payload normalizers support DH v2, Keeta Open Platform, and Snoonu variants", () => {
    const dhWrapped = {
        data: {
            code: "DH-CODE-1",
            token: "dh-tok-xyz",
            vendor: { id: "vendor_dh_9" },
            price: { grandTotal: 77.5 },
            customer: { firstName: "Sara", mobilePhone: "+97450001111" },
            delivery: { address: { street: "Salwa Rd", building: "12", city: "Doha", latitude: 25.27, longitude: 51.49 } },
            products: [{ name: "Halo Halo", quantity: 2, paidPrice: 20 }],
        },
    };
    const normDh = normalizeTalabatOrderPayload(dhWrapped);
    assert.equal(normDh.orderId, "DH-CODE-1");
    assert.equal(normDh.orderToken, "dh-tok-xyz");
    assert.equal(normDh.restaurantId, "vendor_dh_9");
    const mappedDh = mapTalabatOrder(dhWrapped, { al_meera: "vendor_dh_9" });
    assert.equal(mappedDh.externalOrderId, "DH-CODE-1");
    assert.equal(mappedDh.externalOrderToken, "dh-tok-xyz");
    assert.deepEqual(mappedDh.branchIds, ["al_meera"]);
    assert.equal(mappedDh.totalAmount, 77.5);
    assert.equal(mappedDh.items.length, 1);

    const keetaWrapped = {
        order: {
            orderId: "KT-WRAP-2",
            merchantId: "shop_kt_2",
            status: "created",
            totalAmount: 42.0,
            items: [{ id: "d1", name: "Lauriat", qty: 1, price: 42.0 }],
        },
    };
    const normKt = normalizeKeetaOrderPayload(keetaWrapped);
    assert.equal(normKt.keetaOrderId, "KT-WRAP-2");
    assert.equal(normKt.shopId, "shop_kt_2");
    const mappedKt = mapKeetaOrder(keetaWrapped, { dar_salam: "shop_kt_2" });
    assert.equal(mappedKt.internalStatus, "pending");
    assert.deepEqual(mappedKt.branchIds, ["dar_salam"]);
    assert.equal(mappedKt.totalAmount, 42.0);

    const snoonuWrapped = {
        data: {
            order_id: "SN-WRAP-3",
            store_id: "merch_sn_3",
            totalAmount: 55.0,
            items: [{ item_name: "Pancit", quantity: 1, unit_price: 55.0 }],
        },
    };
    const normSn = normalizeSnoonuOrderPayload(snoonuWrapped);
    assert.equal(normSn.id, "SN-WRAP-3");
    assert.equal(normSn.merchant_id, "merch_sn_3");
    const mappedSn = mapSnoonuOrder(snoonuWrapped, { branch_3: "merch_sn_3" });
    assert.equal(mappedSn.externalOrderId, "SN-WRAP-3");
    assert.deepEqual(mappedSn.branchIds, ["branch_3"]);
    assert.equal(mappedSn.totalAmount, 55.0);
});

test("_applyBranchFallback and _buildPolledOrderDoc ensure POS visibility and flag unmapped stores", () => {
    const withDefault = ingestionPrivate._applyBranchFallback(
        { externalOrderId: "o1", branchIds: [] },
        { defaultBranchId: "al_meera" }
    );
    assert.deepEqual(withDefault.branchIds, ["al_meera"]);
    assert.equal(withDefault.branchMappingFallback, true);

    const unmapped = ingestionPrivate._applyBranchFallback(
        { externalOrderId: "o2", branchIds: [] },
        {}
    );
    assert.deepEqual(unmapped.branchIds, []);
    assert.equal(unmapped.needsBranchMapping, true);

    const doc = ingestionPrivate._buildPolledOrderDoc(
        { externalOrderId: "o1", source: "talabat", orderType: "delivery", branchIds: ["al_meera"] },
        "Talabat",
        "talabat"
    );
    assert.ok(doc.timestamp, "polled order must set timestamp for POS queries");
    assert.equal(doc.orderStatus, "pending");
    assert.equal(doc.Order_type, "delivery");
    assert.equal(doc.aggregatorName, "Talabat");
    assert.equal(doc.isAggregatorOrder, true);
});

test("normalizeTalabatOrderPayload treats remoteId and vendor.remoteId as branch restaurantId, never orderId", () => {
    const withTopLevelRemoteId = normalizeTalabatOrderPayload({
        code: "TLB-555",
        remoteId: "Abu_Sidra_Mall",
        payment: { totalAmount: 30 },
    });
    assert.equal(withTopLevelRemoteId.orderId, "TLB-555");
    assert.equal(withTopLevelRemoteId.restaurantId, "Abu_Sidra_Mall");

    const missingOrderId = normalizeTalabatOrderPayload({
        remoteId: "Abu_Sidra_Mall",
        payment: { totalAmount: 30 },
    });
    assert.equal(missingOrderId.orderId, "");
    assert.equal(missingOrderId.restaurantId, "Abu_Sidra_Mall");

    const mapped = mapTalabatOrder(
        {
            code: "TLB-777",
            vendor: { remoteId: "Abu_Sidra_Mall" },
            payment: { totalAmount: 45 },
        },
        { Abu_Sidra_Mall: "719029" }
    );
    assert.equal(mapped.externalOrderId, "TLB-777");
    assert.deepEqual(mapped.branchIds, ["Abu_Sidra_Mall"]);
});

test("Keeta Open Platform orderViewId normalization and numeric conversion work safely", () => {
    const raw = {
        orderViewId: "756823555555859",
        shopId: "466663",
        orderStatus: "created",
        paymentDetails: { payAmount: "QAR 55.50" },
        buyerInfo: { name: "Noura", phone: "+97455110022" },
        deliveryInfo: { address: "Lusail", latitude: "N/A", longitude: "51.5" },
        dishList: [{ dishId: "d1", dishName: "Wonton Soup", quantity: 1, unitPrice: 55.5 }],
    };
    const norm = normalizeKeetaOrderPayload(raw);
    assert.equal(norm.keetaOrderId, "756823555555859");
    assert.equal(norm.orderViewId, 756823555555859);
    const mapped = mapKeetaOrder(raw, { Abu_Sidra_Mall: "466663" });
    assert.equal(mapped.externalOrderId, "756823555555859");
    assert.equal(mapped.totalAmount, 55.5);
    assert.equal(mapped.customerName, "Noura");
    assert.equal(mapped.customerPhone, "+97455110022");
    assert.equal(mapped.deliveryAddress, "Lusail");
    assert.equal(mapped.deliveryLatitude, null);
    assert.equal(mapped.deliveryLongitude, 51.5);
    assert.deepEqual(mapped.branchIds, ["Abu_Sidra_Mall"]);

    const remoteMapped = mapKeetaOrder(
        { orderViewId: 12345, shopId: "Al_Mansoura", paymentDetails: { payAmount: 20 } },
        { Al_Mansoura: "998877" }
    );
    assert.deepEqual(remoteMapped.branchIds, ["Al_Mansoura"]);
});

test("Snoonu COD payment detection, alias normalization, and Remote ID fallback work", () => {
    const raw = {
        data: {
            order_id: "SN-COD-99",
            remoteId: "Dar_Al_Salam_Mall",
            payment_method: "cash_on_delivery",
            total: "QAR 48.00",
            customer: { name: "Omar", phone: "+97455009988" },
            delivery: { address: "Salwa Rd", latitude: "invalid", longitude: 51.49 },
            items: [{ name: "Chao Fan", qty: 2, price: 24 }],
        },
    };
    const mapped = mapSnoonuOrder(raw, { Dar_Al_Salam_Mall: "1234" });
    assert.equal(mapped.externalOrderId, "SN-COD-99");
    assert.equal(mapped.paymentMethod, "cod");
    assert.equal(mapped.totalAmount, 48);
    assert.equal(mapped.customerName, "Omar");
    assert.equal(mapped.deliveryAddress, "Salwa Rd");
    assert.equal(mapped.deliveryLatitude, null);
    assert.equal(mapped.deliveryLongitude, 51.49);
    assert.deepEqual(mapped.branchIds, ["Dar_Al_Salam_Mall"]);
});

test("Talabat empty-string amounts fall through and invalid coords become null", () => {
    const mapped = mapTalabatOrder({
        code: "TLB-EMPTY-1",
        restaurantId: "3654",
        status: "CANCELED",
        payment: { totalAmount: "" },
        price: { grandTotal: "QAR 62.50" },
        delivery: { address: "Doha", latitude: "N/A", longitude: 0 },
        items: [{ name: "Pancit", price: "", paidPrice: "31.25", qty: 2 }],
    }, { Al_Mansoura: "3654" });
    assert.equal(mapped.totalAmount, 62.5);
    assert.equal(mapped.internalStatus, "cancelled");
    assert.equal(mapped.deliveryLatitude, null);
    assert.equal(mapped.deliveryLongitude, null);
    assert.equal(mapped.items[0].price, 31.25);
});

test("base helpers sanitize Firestore IDs, parse currency strings, and unwrap 2-level payloads safely", () => {
    const {
        unwrapAggregatorPayload,
        sanitizeFirestoreId,
        toPositiveNumber,
        safeCoord,
        toMaybeInt,
    } = require("./baseAggregatorClient");

    assert.equal(sanitizeFirestoreId("talabat_ord/123 order#4"), "talabat_ord_123_order_4");
    assert.equal(toPositiveNumber("QAR 1,234.50"), 1234.5);
    assert.equal(toPositiveNumber(""), 0);
    assert.equal(safeCoord("N/A", -90, 90), null);
    assert.equal(safeCoord(0, -90, 90), null);
    assert.equal(safeCoord(25.28, -90, 90), 25.28);
    assert.equal(toMaybeInt("900719925474099312345"), "900719925474099312345");
    assert.equal(toMaybeInt("466663"), 466663);

    const unwrapped = unwrapAggregatorPayload({
        eventType: "order.cancelled",
        status: "cancelled",
        reason: "Customer cancelled",
        data: {
            order: {
                code: "DH-9",
                status: "NEW",
                vendor: { remoteId: "Abu_Sidra_Mall" },
            },
        },
    });
    assert.equal(unwrapped.code, "DH-9");
    assert.equal(unwrapped.eventType, "order.cancelled");
    assert.equal(unwrapped.status, "cancelled");
    assert.equal(unwrapped.reason, "Customer cancelled");
});

test("_validateConfig rejects non-HTTPS base URL overrides", () => {
    const httpCfg = {
        sourceKey: "snoonu",
        orderApiConfig: {
            enabled: true,
            apiKey: "key_1",
            storeId: "m_1",
            baseUrl: "http://api.snoonu.com",
        },
    };
    assert.equal(ingestionPrivate._validateConfig(httpCfg).reason, "base_url_must_be_https");

    const badCfg = {
        sourceKey: "snoonu",
        orderApiConfig: {
            enabled: true,
            apiKey: "key_1",
            storeId: "m_1",
            baseUrl: "api.snoonu.com",
        },
    };
    assert.equal(ingestionPrivate._validateConfig(badCfg).reason, "invalid_base_url");
});
