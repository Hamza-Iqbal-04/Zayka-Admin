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
    getCachedToken,
    setCachedToken,
    invalidateCachedToken,
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    toStr,
    normalizeBaseUrl,
} = require("./baseAggregatorClient");

const TALABAT_PROD_BASE_URL = "https://talabat.partner.deliveryhero.io";
const TALABAT_SANDBOX_BASE_URL = "https://sandbox.talabat.partner.deliveryhero.io";

const KEETA_PROD_BASE_URL = "https://open.keeta.com";
const KEETA_SANDBOX_BASE_URL = "https://sandbox-open.keeta.com";

// ─────────────────────────────────────────────────────────────────────────────
// Auth Helpers
// ─────────────────────────────────────────────────────────────────────────────

async function _getTalabatToken(apiKey, apiSecret, baseUrl) {
    const cacheKey = `talabat:${apiKey}`;
    const cached = getCachedToken(cacheKey);
    if (cached) return cached.token;

    const axiosInstance = createAxiosInstance(baseUrl);
    const response = await executeRequest(
        "talabat",
        "getAccessToken",
        () => axiosInstance.post(
            "/v2/oauth/token",
            new URLSearchParams({
                grant_type: "client_credentials",
                client_id: apiKey,
                client_secret: apiSecret,
            }).toString(),
            { headers: { "Content-Type": "application/x-www-form-urlencoded" } }
        ),
        { maxRetries: 2 }
    );

    const { access_token, expires_in } = response.data;
    if (!access_token) {
        throw new AggregatorApiError("Talabat OAuth token response missing access_token", "auth", null, false);
    }
    const ttl = typeof expires_in === "number" ? expires_in : 7200;
    setCachedToken(cacheKey, access_token, ttl);
    return access_token;
}

async function _getKeetaToken(apiKey, apiSecret, baseUrl) {
    const cacheKey = `keeta:${apiKey}`;
    const cached = getCachedToken(cacheKey);
    if (cached) return cached.token;

    const axiosInstance = createAxiosInstance(baseUrl);
    const response = await executeRequest(
        "keeta",
        "getAccessToken",
        () => axiosInstance.post("/open/api/v1/oauth/token", {
            grant_type: "client_credentials",
            app_id: apiKey,
            app_secret: apiSecret,
        }),
        { maxRetries: 2 }
    );

    const data = response.data?.data || response.data;
    const token = data?.access_token || data?.token || data?.accessToken;
    if (!token) {
        throw new AggregatorApiError("Keeta OAuth token response missing access_token", "auth", null, false);
    }
    const ttl = typeof data?.expires_in === "number" ? data.expires_in : 7200;
    setCachedToken(cacheKey, token, ttl);
    return token;
}

// ─────────────────────────────────────────────────────────────────────────────
// Talabat Item Availability
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Update item availability (86 status) on Talabat.
 *
 * Endpoint: POST /v2/item/availability
 * Payload:  { itemId: sku, available: boolean }
 *
 * @param {object} params
 * @param {string} params.apiKey
 * @param {string} params.apiSecret
 * @param {string} params.sku - Talabat itemId / SKU
 * @param {boolean} params.isAvailable
 * @param {string} [params.environment]
 * @param {string} [params.baseUrlOverride]
 */
async function syncTalabatItemAvailability({
    apiKey,
    apiSecret,
    sku,
    isAvailable,
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? TALABAT_PROD_BASE_URL : TALABAT_SANDBOX_BASE_URL);
    const token = await _getTalabatToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const itemId = toStr(sku);
    if (!itemId) {
        throw new AggregatorApiError("Talabat itemId/sku is required", "validation", 400, false);
    }

    const payload = {
        itemId,
        available: Boolean(isAvailable),
    };

    try {
        await executeRequest(
            "talabat",
            "syncItemAvailability",
            () => axiosInstance.post("/v2/item/availability", payload, {
                headers: {
                    Authorization: `Bearer ${token}`,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[TalabatItem86] Updated item ${itemId} available=${isAvailable}`);
        return {
            success: true,
            aggregator: "talabat",
            sku: itemId,
            isAvailable: Boolean(isAvailable),
            message: `Talabat item ${itemId} marked as ${isAvailable ? "available" : "out of stock"}`,
        };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`talabat:${apiKey}`);
        logger.error(`[TalabatItem86] Failed to update item ${itemId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Keeta Item Availability
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Update item availability (86 status) on Keeta.
 *
 * Endpoint: POST /open/api/v1/merchantUpdate
 * Payload:  { shopId, items: [{ skuId, status: 'available' | 'sold_out' }] }
 *
 * @param {object} params
 * @param {string} params.apiKey
 * @param {string} params.apiSecret
 * @param {string} params.storeId - Keeta shopId
 * @param {string} params.skuId - Keeta SKU / dish ID
 * @param {boolean} params.isAvailable
 * @param {string} [params.environment]
 * @param {string} [params.baseUrlOverride]
 */
async function syncKeetaItemAvailability({
    apiKey,
    apiSecret,
    storeId,
    skuId,
    isAvailable,
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? KEETA_PROD_BASE_URL : KEETA_SANDBOX_BASE_URL);
    const token = await _getKeetaToken(apiKey, apiSecret, baseUrl);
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

    try {
        await executeRequest(
            "keeta",
            "syncItemAvailability",
            () => axiosInstance.post("/open/api/v1/merchantUpdate", payload, {
                headers: {
                    Authorization: `Bearer ${token}`,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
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
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`keeta:${apiKey}`);
        logger.error(`[KeetaItem86] Failed to update SKU ${targetSkuId}:`, err.message);
        throw err;
    }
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
        success: true,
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
        success: true,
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
