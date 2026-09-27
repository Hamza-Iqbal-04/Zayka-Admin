"use strict";

/**
 * keetaClient.js — Production Keeta Merchant API Client
 * ======================================================
 * Implements the Keeta Open API for POS order integration.
 * Keeta is built on Meituan's logistics infrastructure with an OAuth2 flow.
 *
 * Auth:    OAuth 2.0 client_credentials → Bearer token
 * Orders:  Webhook-push primary + Polling fallback
 * Status:  POST /open/api/v1/order/accept|cancel|ready
 *
 * Base URL (production): https://open-api.keeta.com
 * Base URL (sandbox):    https://sandbox.open-api.keeta.com
 *
 * To get credentials: register on Keeta partner portal → Request API access.
 * Credentials: appId (client_id) stored as apiKey, appSecret stored as apiSecret.
 *
 * NOTE: All base URLs and paths configurable via `baseUrl` in Firestore config.
 */

const { logger } = require("firebase-functions");
const {
    getCachedToken,
    setCachedToken,
    invalidateCachedToken,
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    validateOrderFields,
    toPositiveNumber,
    toStr,
    normalizeBaseUrl,
} = require("./baseAggregatorClient");

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

const AGGREGATOR_ID = "keeta";

const PRODUCTION_BASE_URL = "https://open-api.keeta.com";
const SANDBOX_BASE_URL = "https://sandbox.open-api.keeta.com";

/** Keeta order statuses → Zayka statuses */
const KEETA_STATUS_MAP = {
    "pending": "pending",
    "confirmed": "preparing",
    "preparing": "preparing",
    "ready_for_pickup": "prepared",
    "picked_up": "out_for_delivery",
    "completed": "delivered",
    "cancelled": "cancelled",
};

/** Required fields for validation */
const REQUIRED_ORDER_FIELDS = ["keetaOrderId", "shopId", "paymentDetails.payAmount"];

// ─────────────────────────────────────────────────────────────────────────────
// Resolve base URL
// ─────────────────────────────────────────────────────────────────────────────

function _resolveBaseUrl(environment, baseUrlOverride) {
    if (normalizeBaseUrl(baseUrlOverride)) return normalizeBaseUrl(baseUrlOverride);
    return environment === "production" ? PRODUCTION_BASE_URL : SANDBOX_BASE_URL;
}

// ─────────────────────────────────────────────────────────────────────────────
// Auth — OAuth2 Client Credentials
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Fetch or return a cached OAuth2 Bearer token.
 *
 * Keeta token endpoint:
 *   POST /open/api/v1/oauth/token
 *   Body: { grant_type: "client_credentials", app_id: ..., app_secret: ... }
 *
 * @param {string} appId       - Mapped from orderApiConfig.apiKey
 * @param {string} appSecret   - Mapped from orderApiConfig.apiSecret
 * @param {string} baseUrl
 * @returns {Promise<string>} Bearer token
 */
async function _getAccessToken(appId, appSecret, baseUrl) {
    const cacheKey = `${AGGREGATOR_ID}:${appId}`;
    const cached = getCachedToken(cacheKey);
    if (cached) return cached.token;

    logger.info(`[KeetaClient] Fetching new OAuth2 token`);

    const axiosInstance = createAxiosInstance(baseUrl);

    const response = await executeRequest(
        AGGREGATOR_ID,
        "getAccessToken",
        () => axiosInstance.post("/open/api/v1/oauth/token", {
            grant_type: "client_credentials",
            app_id: appId,
            app_secret: appSecret,
        }),
        { maxRetries: 2 }
    );

    const data = response.data?.data || response.data;
    const token = data?.access_token || data?.token || data?.accessToken;
    if (!token) {
        throw new AggregatorApiError(
            "Keeta OAuth token response missing access_token",
            "auth", null, false
        );
    }

    const ttl = typeof data?.expires_in === "number" ? data.expires_in : 7200;
    setCachedToken(cacheKey, token, ttl);
    logger.info(`[KeetaClient] Token cached, expires in ${ttl}s`);
    return token;
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — fetchNewOrders
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Poll Keeta for new/pending orders.
 *
 * Endpoint: GET /open/api/v1/order/list
 * Params:   { shopId, status: "pending", pageSize: 50 }
 *
 * @param {string} apiKey       - Keeta appId
 * @param {string} apiSecret    - Keeta appSecret
 * @param {string} storeId      - Keeta shopId
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<object[]>}
 */
async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    logger.info(`[KeetaClient] Polling orders for shop ${storeId} (${environment})`);

    let token;
    try {
        token = await _getAccessToken(apiKey, apiSecret, baseUrl);
    } catch (err) {
        logger.error("[KeetaClient] Auth failed:", err.message);
        throw err;
    }

    const axiosInstance = createAxiosInstance(baseUrl);

    let response;
    try {
        response = await executeRequest(
            AGGREGATOR_ID,
            "fetchNewOrders",
            () => axiosInstance.get("/open/api/v1/order/list", {
                headers: { Authorization: `Bearer ${token}` },
                params: {
                    shopId: storeId,
                    status: "pending",
                    pageSize: 50,
                    pageNum: 1,
                },
            })
        );
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`${AGGREGATOR_ID}:${apiKey}`);
        throw err;
    }

    // Keeta wraps responses in { code: 0, data: { list: [], total: N } }
    const data = response.data?.data || response.data;
    const orders = Array.isArray(data?.list)
        ? data.list
        : Array.isArray(data?.orders)
            ? data.orders
            : Array.isArray(data)
                ? data
                : [];

    // Validate each order — drop malformed ones with a warning
    const validOrders = [];
    for (const order of orders) {
        const missing = validateOrderFields(order, REQUIRED_ORDER_FIELDS);
        if (missing.length > 0) {
            logger.warn(`[KeetaClient] Dropping order missing fields: ${missing.join(", ")}`, { orderId: order?.keetaOrderId });
            continue;
        }
        validOrders.push(order);
    }

    logger.info(`[KeetaClient] Fetched ${orders.length} orders, ${validOrders.length} valid`);
    return validOrders;
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — acceptOrder
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Accept a Keeta order.
 *
 * Endpoint: POST /open/api/v1/order/accept
 * Body: { orderId, shopId, estimatedPrepTime }
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function acceptOrder(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const token = await _getAccessToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    try {
        await executeRequest(
            AGGREGATOR_ID,
            "acceptOrder",
            () => axiosInstance.post("/open/api/v1/order/accept", {
                orderId,
                shopId: storeId,
                estimatedPrepTime: 15,      // minutes
                estimatedPickupTime: 20,    // minutes
            }, {
                headers: { Authorization: `Bearer ${token}` },
            }),
            { maxRetries: 2 }
        );
        logger.info(`[KeetaClient] Order ${orderId} accepted`);
        return { success: true, message: "Order accepted in Keeta" };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`${AGGREGATOR_ID}:${apiKey}`);
        logger.error(`[KeetaClient] Accept failed for order ${orderId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — rejectOrder
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Reject/cancel a Keeta order.
 *
 * Endpoint: POST /open/api/v1/order/cancel
 * Body: { orderId, shopId, cancelReason, cancelReasonCode }
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId
 * @param {string} reason
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function rejectOrder(apiKey, apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const token = await _getAccessToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    try {
        await executeRequest(
            AGGREGATOR_ID,
            "rejectOrder",
            () => axiosInstance.post("/open/api/v1/order/cancel", {
                orderId,
                shopId: storeId,
                cancelReason: toStr(reason, "Cancelled by merchant").slice(0, 200),
                cancelReasonCode: "merchant_cancel",
            }, {
                headers: { Authorization: `Bearer ${token}` },
            }),
            { maxRetries: 2 }
        );
        logger.info(`[KeetaClient] Order ${orderId} rejected. Reason: ${reason}`);
        return { success: true, message: "Order rejected in Keeta" };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`${AGGREGATOR_ID}:${apiKey}`);
        logger.error(`[KeetaClient] Reject failed for order ${orderId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — markReady
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Mark a Keeta order as ready for pickup by the rider.
 *
 * Endpoint: POST /open/api/v1/order/ready
 * Body: { orderId, shopId }
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function markReady(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const token = await _getAccessToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    try {
        await executeRequest(
            AGGREGATOR_ID,
            "markReady",
            () => axiosInstance.post("/open/api/v1/order/ready", {
                orderId,
                shopId: storeId,
            }, {
                headers: { Authorization: `Bearer ${token}` },
            }),
            { maxRetries: 2 }
        );
        logger.info(`[KeetaClient] Order ${orderId} marked ready`);
        return { success: true, message: "Order marked ready in Keeta" };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`${AGGREGATOR_ID}:${apiKey}`);
        logger.error(`[KeetaClient] markReady failed for order ${orderId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Order Mapper — Keeta schema → Zayka schema
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Map a raw Keeta order payload to the Zayka internal order schema.
 *
 * Keeta order fields (Open API schema):
 *   keetaOrderId, shopId, orderStatus,
 *   buyerInfo.{ nickname, realName, phoneNumber },
 *   deliveryInfo.{ shippingAddress, latitude, longitude, district, city },
 *   paymentDetails.{ payAmount, currency, paymentMethod },
 *   dishList[].{ dishId, dishName, quantity, unitPrice, totalPrice, skuName, remarkList[] },
 *   orderRemark, orderTime, expectedDeliveryTime
 *
 * @param {object} rawOrder
 * @param {object} branchStoreIds
 * @returns {object}
 */
function mapKeetaOrder(rawOrder, branchStoreIds = {}) {
    const totalAmount = toPositiveNumber(rawOrder.paymentDetails?.payAmount);
    const currency = toStr(rawOrder.paymentDetails?.currency, "QAR");
    const paymentMethod = toStr(rawOrder.paymentDetails?.paymentMethod, "aggregator_collected").toLowerCase();

    const items = (Array.isArray(rawOrder.dishList) ? rawOrder.dishList : []).map((item) => {
        const qty = toPositiveNumber(item.quantity) || 1;
        const price = toPositiveNumber(item.unitPrice);
        // Build modifiers from SKU variants / remarks
        const modifiers = [];
        if (item.skuName && item.skuName !== item.dishName) {
            modifiers.push({ name: toStr(item.skuName), price: 0 });
        }
        if (Array.isArray(item.remarkList)) {
            item.remarkList.forEach((r) => modifiers.push({ name: toStr(r.name || r), price: toPositiveNumber(r.price) }));
        }
        return {
            name: toStr(item.dishName, "Unknown Item"),
            quantity: qty,
            price: price,
            total: toPositiveNumber(item.totalPrice) || parseFloat((qty * price).toFixed(3)),
            sku: toStr(item.dishId || item.skuId),
            modifiers: modifiers.length > 0 ? modifiers : undefined,
        };
    });

    // Resolve branch
    const storeId = toStr(rawOrder.shopId);
    const resolvedBranchIds = _resolveBranchIds(storeId, branchStoreIds);

    // Customer info — Keeta may redact real name for privacy
    const customerName =
        toStr(rawOrder.buyerInfo?.realName) ||
        toStr(rawOrder.buyerInfo?.nickname) ||
        "Keeta Customer";

    // Delivery address
    const addrParts = [
        rawOrder.deliveryInfo?.shippingAddress,
        rawOrder.deliveryInfo?.district,
        rawOrder.deliveryInfo?.city,
    ].filter(Boolean);
    const deliveryAddress = addrParts.join(", ") || "Keeta Delivery Address";

    return {
        externalOrderId: toStr(rawOrder.keetaOrderId),
        source: "keeta",
        aggregatorSource: "keeta",
        isAggregatorOrder: true,
        customerName,
        customerPhone: toStr(rawOrder.buyerInfo?.phoneNumber),
        deliveryAddress: deliveryAddress.slice(0, 500),
        deliveryLatitude: rawOrder.deliveryInfo?.latitude ? Number(rawOrder.deliveryInfo.latitude) : null,
        deliveryLongitude: rawOrder.deliveryInfo?.longitude ? Number(rawOrder.deliveryInfo.longitude) : null,
        totalAmount,
        discountAmount: toPositiveNumber(rawOrder.paymentDetails?.discountAmount || rawOrder.paymentDetails?.couponAmount),
        discountFundedBy: toStr(rawOrder.paymentDetails?.discountFundedBy || "aggregator"),
        currency,
        paymentMethod,
        orderType: "delivery",
        status: "pending",
        internalStatus: KEETA_STATUS_MAP[toStr(rawOrder.orderStatus).toLowerCase()] || "pending",
        items,
        branchIds: resolvedBranchIds,
        usingAggregatorRider: true,
        specialInstructions: toStr(rawOrder.orderRemark).slice(0, 500),
        estimatedDeliveryTime: rawOrder.expectedDeliveryTime || null,
        aggregatorCreatedAt: rawOrder.orderTime || null,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Internal helpers
// ─────────────────────────────────────────────────────────────────────────────

function _resolveBranchIds(storeId, branchStoreIds) {
    if (!storeId || !branchStoreIds) return [];
    const resolvedBranchIds = [];
    for (const [branchId, bStoreId] of Object.entries(branchStoreIds)) {
        if (toStr(bStoreId) === storeId) {
            resolvedBranchIds.push(branchId);
            break;
        }
    }
    return resolvedBranchIds;
}

// ─────────────────────────────────────────────────────────────────────────────
// Exports
// ─────────────────────────────────────────────────────────────────────────────

module.exports = {
    fetchNewOrders,
    acceptOrder,
    rejectOrder,
    markReady,
    mapKeetaOrder,
};
