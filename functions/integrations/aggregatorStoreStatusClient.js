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
    authMode = "",
}) {
    const baseUrl = resolveAggregatorBaseUrl("talabat", environment, baseUrlOverride);
    let auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode });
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

    await executeRequest(
        "talabat",
        "updateStoreStatus",
        () => axiosInstance.put(endpoint, payload, {
            headers: {
                Authorization: `Bearer ${auth.token}`,
                "Content-Type": "application/json",
            },
        }),
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode, forceRefresh: true });
            },
        }
    );

    logger.info(`[TalabatStoreStatus] Updated ${targetVendorId} status to ${normStatus}`);
    return {
        success: true,
        aggregator: "talabat",
        vendorId: targetVendorId,
        status: normStatus,
        message: `Talabat status updated to ${normStatus}`,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Keeta Store Status
// ─────────────────────────────────────────────────────────────────────────────

async function updateKeetaStoreStatus({
    apiKey,
    apiSecret,
    storeId,
    status,
    durationMinutes,
    reason,
    environment = "sandbox",
    baseUrlOverride = "",
    apiProfile = "",
}) {
    const baseUrl = resolveAggregatorBaseUrl("keeta", environment, baseUrlOverride);
    let auth = await getKeetaAccessToken({ apiKey, apiSecret, baseUrl, apiProfile });
    const axiosInstance = createAxiosInstance(baseUrl);

    const shopId = toStr(storeId);
    if (!shopId) {
        throw new AggregatorApiError("Keeta shopId is required", "validation", 400, false);
    }

    const normStatus = toStr(status).toLowerCase();

    let openPath = "/api/open/scm/shop/status/open";
    let legacyPath = "/open/api/v1/shop/resume";
    let payload = { shopId };

    if (normStatus === "busy") {
        openPath = "/api/open/scm/shop/prepTime";
        legacyPath = "/open/api/v1/shop/prepTime";
        payload = { shopId, prepBufferMinutes: durationMinutes || 15 };
    } else if (normStatus.startsWith("paused") || normStatus === "emergency_close" || normStatus === "closed") {
        const mins = normStatus === "emergency_close" || normStatus === "closed"
            ? 1440
            : (durationMinutes || (normStatus === "paused_60" ? 60 : 30));
        openPath = "/api/open/scm/shop/status/rest";
        legacyPath = "/open/api/v1/shop/suspend";
        payload = {
            shopId,
            duration: mins,
            reason: reason || (normStatus === "emergency_close" ? "Emergency Close" : `Paused for ${mins} mins`),
        };
    }

    await executeRequest(
        "keeta",
        "updateStoreStatus",
        () => {
            const headers = { Authorization: `Bearer ${auth.token}`, "Content-Type": "application/json" };
            if (auth.profile === "open_platform") {
                const signedBody = {
                    appId: toStr(apiKey),
                    accessToken: auth.token,
                    timestamp: Math.floor(Date.now() / 1000),
                    ...payload,
                };
                signedBody.sig = buildKeetaSignature(`${baseUrl}${openPath}`, signedBody, apiSecret);
                return axiosInstance.post(openPath, signedBody, { headers });
            }
            return axiosInstance.post(legacyPath, payload, { headers });
        },
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getKeetaAccessToken({ apiKey, apiSecret, baseUrl, apiProfile, forceRefresh: true });
            },
        }
    );

    logger.info(`[KeetaStoreStatus] Updated ${shopId} status to ${normStatus}`);
    return {
        success: true,
        aggregator: "keeta",
        storeId: shopId,
        status: normStatus,
        message: `Keeta status updated to ${normStatus}`,
    };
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
