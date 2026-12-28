"use strict";

/**
 * aggregatorItemAvailabilityClient.js
 * =====================================
 * Handles Item 86 (live availability / sold-out) synchronization across aggregators:
 *   - Talabat (Delivery Hero v2: POST /v2/item/availability)
 *   - Keeta (Keeta Open API: POST /open/api/v1/merchantUpdate)
 *   - Snoonu (Stub with audit log + portal reminder)
 *   - Rafeeq (Not applicable)
 */

const { logger } = require("firebase-functions");
const {
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    resolveAggregatorBaseUrl,
    getTalabatAccessToken,
    getKeetaAccessToken,
    buildKeetaSignature,
    toStr,
} = require("./baseAggregatorClient");

// ─────────────────────────────────────────────────────────────────────────────
// Talabat Item Availability
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Update item availability (86 status) on Talabat.
 * Uses Delivery Hero PUT /v2/chains/{chainId}/vendors/{vendorId}/catalog/items/availability
 * when chainId + vendorId/storeId are provided, otherwise falls back to /v2/item/availability.
 */
async function syncTalabatItemAvailability({
    apiKey,
    apiSecret,
    chainId = "",
    vendorId = "",
    storeId = "",
    sku,
    isAvailable,
    environment = "sandbox",
    baseUrlOverride = "",
    authMode = "",
}) {
    const baseUrl = resolveAggregatorBaseUrl("talabat", environment, baseUrlOverride);
    let auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode });
    const axiosInstance = createAxiosInstance(baseUrl);

    const itemId = toStr(sku);
    if (!itemId) {
        throw new AggregatorApiError("Talabat itemId/sku is required", "validation", 400, false);
    }

    const targetVendorId = toStr(vendorId || storeId);
    const cleanChainId = toStr(chainId);
    const useDhV2Endpoint = Boolean(cleanChainId && targetVendorId);
    const endpoint = useDhV2Endpoint
        ? `/v2/chains/${encodeURIComponent(cleanChainId)}/vendors/${encodeURIComponent(targetVendorId)}/catalog/items/availability`
        : "/v2/item/availability";
    const payload = useDhV2Endpoint
        ? { items: [{ remoteCode: itemId, isAvailable: Boolean(isAvailable) }] }
        : { itemId, available: Boolean(isAvailable), ...(targetVendorId ? { vendorId: targetVendorId } : {}) };

    await executeRequest(
        "talabat",
        "syncItemAvailability",
        () => {
            const headers = {
                Authorization: `Bearer ${auth.token}`,
                "Content-Type": "application/json",
            };
            return useDhV2Endpoint
                ? axiosInstance.put(endpoint, payload, { headers })
                : axiosInstance.post(endpoint, payload, { headers });
        },
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode, forceRefresh: true });
            },
        }
    );

    logger.info(`[TalabatItem86] Updated item ${itemId} available=${isAvailable}`);
    return {
        success: true,
        aggregator: "talabat",
        sku: itemId,
        isAvailable: Boolean(isAvailable),
        message: `Talabat item ${itemId} marked as ${isAvailable ? "available" : "out of stock"}`,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Keeta Item Availability
// ─────────────────────────────────────────────────────────────────────────────

async function syncKeetaItemAvailability({
    apiKey,
    apiSecret,
    storeId,
    skuId,
    isAvailable,
    environment = "sandbox",
    baseUrlOverride = "",
    apiProfile = "",
}) {
    const baseUrl = resolveAggregatorBaseUrl("keeta", environment, baseUrlOverride);
    let auth = await getKeetaAccessToken({ apiKey, apiSecret, baseUrl, apiProfile });
    const axiosInstance = createAxiosInstance(baseUrl);

    const shopId = toStr(storeId);
    const targetSkuId = toStr(skuId);
    if (!shopId || !targetSkuId) {
        throw new AggregatorApiError("Keeta shopId and skuId are required", "validation", 400, false);
    }

    const payload = {
        shopId,
        items: [
            {
                skuId: targetSkuId,
                status: isAvailable ? "available" : "sold_out",
            },
        ],
    };

    await executeRequest(
        "keeta",
        "syncItemAvailability",
        () => {
            if (auth.profile === "open_platform") {
                const path = "/api/open/product/sku/stockUpdate";
                const signedBody = {
                    appId: toStr(apiKey),
                    accessToken: auth.token,
                    timestamp: Math.floor(Date.now() / 1000),
                    ...payload,
                };
                signedBody.sig = buildKeetaSignature(`${baseUrl}${path}`, signedBody, apiSecret);
                return axiosInstance.post(path, signedBody, {
                    headers: { Authorization: `Bearer ${auth.token}`, "Content-Type": "application/json" },
                });
            }
            return axiosInstance.post("/open/api/v1/merchantUpdate", payload, {
                headers: { Authorization: `Bearer ${auth.token}`, "Content-Type": "application/json" },
            });
        },
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getKeetaAccessToken({ apiKey, apiSecret, baseUrl, apiProfile, forceRefresh: true });
            },
        }
    );

    logger.info(`[KeetaItem86] Updated item ${targetSkuId} available=${isAvailable} for shop ${shopId}`);
    return {
        success: true,
        aggregator: "keeta",
        storeId: shopId,
        skuId: targetSkuId,
        isAvailable: Boolean(isAvailable),
        message: `Keeta SKU ${targetSkuId} marked as ${isAvailable ? "available" : "sold_out"}`,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Snoonu Item Availability (Stub)
// ─────────────────────────────────────────────────────────────────────────────

async function syncSnoonuItemAvailability({
    apiKey,
    merchantId,
    itemId,
    isAvailable,
    environment = "production",
}) {
    const targetItemId = toStr(itemId);
    logger.info(`[SnoonuItem86] Item 86 status logged for item ${targetItemId} (available=${isAvailable}). Snoonu automated item availability API is not available.`);
    return {
        success: false,
        configured: false,
        aggregator: "snoonu",
        storeId: merchantId,
        itemId: targetItemId,
        isAvailable: Boolean(isAvailable),
        manualActionRequired: true,
        message: `Snoonu does not support automated item 86 via API. Status logged; please toggle item ${targetItemId} in Snoonu Merchant Portal manually.`,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Rafeeq Item Availability (Stub)
// ─────────────────────────────────────────────────────────────────────────────

async function syncRafeeqItemAvailability({
    itemId,
    isAvailable,
}) {
    return {
        success: false,
        configured: false,
        aggregator: "rafeeq",
        itemId: toStr(itemId),
        isAvailable: Boolean(isAvailable),
        manualActionRequired: false,
        message: "Rafeeq is last-mile dispatch only; item availability is not applicable.",
    };
}

module.exports = {
    syncTalabatItemAvailability,
    syncKeetaItemAvailability,
    syncSnoonuItemAvailability,
    syncRafeeqItemAvailability,
};
