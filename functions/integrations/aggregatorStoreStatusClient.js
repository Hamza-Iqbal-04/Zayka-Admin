"use strict";

/**
 * aggregatorStoreStatusClient.js
 * ================================
 * Handles operational store status updates across connected food delivery aggregators:
 *   - Talabat (Delivery Hero Integration Middleware API v2)
 *   - Keeta (Keeta Open API v1)
 *   - Snoonu (Stub with audit log + staff reminder)
 *   - Rafeeq (Last-mile provider stub)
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
// Talabat Store Status
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Update vendor / branch status on Talabat (Delivery Hero v2).
 *
 * Endpoint: PUT /v2/chains/{chainId}/vendors/{vendorId}/status
 *
 * @param {object} params
 * @param {string} params.apiKey
 * @param {string} params.apiSecret
 * @param {string} [params.chainId]
 * @param {string} [params.vendorId]
 * @param {string} [params.storeId]
 * @param {string} params.status - 'normal' | 'busy' | 'paused_30' | 'paused_60' | 'emergency_close'
 * @param {number} [params.durationMinutes]
 * @param {string} [params.reason]
 * @param {string} [params.environment]
 * @param {string} [params.baseUrlOverride]
 */
async function updateTalabatStoreStatus({
    apiKey,
    apiSecret,
    chainId,
    vendorId,
    storeId,
    status,
    durationMinutes,
    reason,
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? TALABAT_PROD_BASE_URL : TALABAT_SANDBOX_BASE_URL);
    const token = await _getTalabatToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const targetVendorId = toStr(vendorId || storeId);
    if (!targetVendorId) {
        throw new AggregatorApiError("Talabat vendorId or storeId is required", "validation", 400, false);
    }

    let payload = {};
    const normStatus = toStr(status).toLowerCase();

    if (normStatus === "normal" || normStatus === "open") {
        payload = { status: "OPEN" };
    } else if (normStatus === "busy") {
        payload = {
            status: "OPEN",
            prep_time_buffer: durationMinutes || 15,
            note: reason || "Busy mode active",
        };
    } else if (normStatus.startsWith("paused")) {
        const mins = durationMinutes || (normStatus === "paused_60" ? 60 : 30);
        const closedUntil = new Date(Date.now() + mins * 60000).toISOString();
        payload = {
            status: "CLOSED_UNTIL",
            closed_until: closedUntil,
            closed_reason: reason || `Paused for ${mins} minutes`,
        };
    } else if (normStatus === "emergency_close" || normStatus === "closed") {
        payload = {
            status: "CLOSED_TODAY",
            closed_reason: reason || "Emergency Close",
        };
    } else {
        payload = { status: "OPEN" };
    }

    const endpoint = chainId
        ? `/v2/chains/${encodeURIComponent(chainId)}/vendors/${encodeURIComponent(targetVendorId)}/status`
        : `/v2/vendors/${encodeURIComponent(targetVendorId)}/status`;

    try {
        await executeRequest(
            "talabat",
            "updateStoreStatus",
            () => axiosInstance.put(endpoint, payload, {
                headers: {
                    Authorization: `Bearer ${token}`,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[TalabatStoreStatus] Updated ${targetVendorId} status to ${normStatus}`);
        return {
            success: true,
            aggregator: "talabat",
            vendorId: targetVendorId,
            status: normStatus,
            message: `Talabat status updated to ${normStatus}`,
        };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`talabat:${apiKey}`);
        logger.error(`[TalabatStoreStatus] Failed to update status for ${targetVendorId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Keeta Store Status
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Update shop status on Keeta.
 *
 * Endpoints:
 *   - /open/api/v1/shop/resume   (normal / open)
 *   - /open/api/v1/shop/suspend  (paused / emergency close)
 *   - /open/api/v1/shop/prepTime (busy mode buffer)
 *
 * @param {object} params
 * @param {string} params.apiKey
 * @param {string} params.apiSecret
 * @param {string} params.storeId - Keeta shopId
 * @param {string} params.status
 * @param {number} [params.durationMinutes]
 * @param {string} [params.reason]
 * @param {string} [params.environment]
 * @param {string} [params.baseUrlOverride]
 */
async function updateKeetaStoreStatus({
    apiKey,
    apiSecret,
    storeId,
    status,
    durationMinutes,
    reason,
    environment = "sandbox",
    baseUrlOverride = "",
}) {
    const baseUrl = normalizeBaseUrl(baseUrlOverride) || (environment === "production" ? KEETA_PROD_BASE_URL : KEETA_SANDBOX_BASE_URL);
    const token = await _getKeetaToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const shopId = toStr(storeId);
    if (!shopId) {
        throw new AggregatorApiError("Keeta shopId is required", "validation", 400, false);
    }

    const normStatus = toStr(status).toLowerCase();
    const headers = { Authorization: `Bearer ${token}`, "Content-Type": "application/json" };

    try {
        if (normStatus === "normal" || normStatus === "open") {
            await executeRequest(
                "keeta",
                "resumeShop",
                () => axiosInstance.post("/open/api/v1/shop/resume", { shopId }, { headers }),
                { maxRetries: 2 }
            );
        } else if (normStatus === "busy") {
            await executeRequest(
                "keeta",
                "setPrepTime",
                () => axiosInstance.post("/open/api/v1/shop/prepTime", {
                    shopId,
                    prepBufferMinutes: durationMinutes || 15,
                }, { headers }),
                { maxRetries: 2 }
            );
        } else if (normStatus.startsWith("paused") || normStatus === "emergency_close" || normStatus === "closed") {
            const mins = normStatus === "emergency_close" || normStatus === "closed"
                ? 1440
                : (durationMinutes || (normStatus === "paused_60" ? 60 : 30));

            await executeRequest(
                "keeta",
                "suspendShop",
                () => axiosInstance.post("/open/api/v1/shop/suspend", {
                    shopId,
                    duration: mins,
                    reason: reason || (normStatus === "emergency_close" ? "Emergency Close" : `Paused for ${mins} mins`),
                }, { headers }),
                { maxRetries: 2 }
            );
        }

        logger.info(`[KeetaStoreStatus] Updated ${shopId} status to ${normStatus}`);
        return {
            success: true,
            aggregator: "keeta",
            storeId: shopId,
            status: normStatus,
            message: `Keeta status updated to ${normStatus}`,
        };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`keeta:${apiKey}`);
        logger.error(`[KeetaStoreStatus] Failed to update status for ${shopId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Snoonu Store Status (Stub)
// ─────────────────────────────────────────────────────────────────────────────

async function updateSnoonuStoreStatus({
    apiKey,
    merchantId,
    status,
    environment = "production",
}) {
    const normStatus = toStr(status).toLowerCase();
    logger.info(`[SnoonuStoreStatus] Store status ${normStatus} logged for merchant ${merchantId}. Automated Snoonu store status API is not available.`);
    return {
        success: true,
        aggregator: "snoonu",
        storeId: merchantId,
        status: normStatus,
        manualActionRequired: true,
        message: "Snoonu does not support automated store status updates via API. Status logged; please update Snoonu Merchant Portal manually.",
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Rafeeq Store Status (Stub)
// ─────────────────────────────────────────────────────────────────────────────

async function updateRafeeqStoreStatus({
    branchId,
    status,
}) {
    return {
        success: true,
        aggregator: "rafeeq",
        status: toStr(status),
        manualActionRequired: false,
        message: "Rafeeq is a last-mile delivery partner; customer ordering store status is not applicable.",
    };
}

module.exports = {
    updateTalabatStoreStatus,
    updateKeetaStoreStatus,
    updateSnoonuStoreStatus,
    updateRafeeqStoreStatus,
};
