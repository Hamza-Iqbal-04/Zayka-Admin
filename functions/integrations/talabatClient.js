"use strict";

/**
 * talabatClient.js — Production Talabat / Delivery Hero API Client
 * =================================================================
 * Implements the Delivery Hero Integration Middleware API v2.
 *
 * Auth:    OAuth 2.0 client_credentials → Bearer token (2-hour TTL)
 * Orders:  Webhook-push primary (handled by aggregatorWebhookReceiver)
 *           + Polling fallback via GET /v2/orders
 * Status:  POST /v2/order/status/{orderToken}
 *
 * Base URL (production): https://talabat.partner.deliveryhero.io
 * Base URL (sandbox):    https://sandbox.talabat.partner.deliveryhero.io
 *
 * Credentials obtained from: Delivery Hero Developer Portal / Account Manager
 * Docs: https://talabat.partner.deliveryhero.io/docs
 *
 * NOTE: The base URLs and endpoint paths are configurable via `baseUrl` and
 * `orderApiConfig` in Firestore — no code change required when moving from
 * sandbox to production.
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

const AGGREGATOR_ID = "talabat";

const PRODUCTION_BASE_URL = "https://talabat.partner.deliveryhero.io";
const SANDBOX_BASE_URL = "https://sandbox.talabat.partner.deliveryhero.io";

/** Delivery Hero order statuses mapped to our internal schema */
const DH_STATUS_MAP = {
    // DH → Zayka
    "NEW": "pending",
    "ACCEPTED": "preparing",
    "PREPARED": "prepared",
    "PICKED_UP": "out_for_delivery",
    "DELIVERED": "delivered",
    "CANCELLED": "cancelled",
    "REJECTED": "cancelled",
};

/** Order action types for the status update endpoint */
const ORDER_ACTION = {
    ACCEPT: "ACCEPTED",
    REJECT: "CANCELLED",
    READY:  "PREPARED",
};

// Required fields for validation — fail fast before writing garbage to Firestore
const REQUIRED_ORDER_FIELDS = ["orderId", "restaurantId", "payment.totalAmount"];

// ─────────────────────────────────────────────────────────────────────────────
// Auth — OAuth2 Client Credentials
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Fetch or return a cached OAuth2 Bearer token.
 *
 * Delivery Hero issues tokens via:
 *   POST /v2/oauth/token
 *   Content-Type: application/x-www-form-urlencoded
 *   Body: grant_type=client_credentials&client_id=...&client_secret=...
 *
 * @param {string} clientId      - Mapped from orderApiConfig.apiKey
 * @param {string} clientSecret  - Mapped from orderApiConfig.apiSecret
 * @param {string} baseUrl
 * @returns {Promise<string>} Bearer token
 */
async function _getAccessToken(clientId, clientSecret, baseUrl) {
    const cacheKey = `${AGGREGATOR_ID}:${clientId}`;
    const cached = getCachedToken(cacheKey);
    if (cached) return cached.token;

    logger.info(`[TalabatClient] Fetching new OAuth2 token`);

    const axiosInstance = createAxiosInstance(baseUrl);
    const response = await executeRequest(
        AGGREGATOR_ID,
        "getAccessToken",
        () => axiosInstance.post(
            "/v2/oauth/token",
            new URLSearchParams({
                grant_type: "client_credentials",
                client_id: clientId,
                client_secret: clientSecret,
            }).toString(),
            { headers: { "Content-Type": "application/x-www-form-urlencoded" } }
        ),
        { maxRetries: 2 }
    );

    const { access_token, expires_in } = response.data;
    if (!access_token) {
        throw new AggregatorApiError(
            "Talabat OAuth token response missing access_token",
            "auth", null, false
        );
    }

    const ttl = typeof expires_in === "number" ? expires_in : 7200;
    setCachedToken(cacheKey, access_token, ttl);
    logger.info(`[TalabatClient] Token cached, expires in ${ttl}s`);
    return access_token;
}

// ─────────────────────────────────────────────────────────────────────────────
// Resolve base URL from config
// ─────────────────────────────────────────────────────────────────────────────

function _resolveBaseUrl(environment, baseUrlOverride) {
    if (normalizeBaseUrl(baseUrlOverride)) return normalizeBaseUrl(baseUrlOverride);
    return environment === "production" ? PRODUCTION_BASE_URL : SANDBOX_BASE_URL;
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — fetchNewOrders
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Poll Talabat for new/pending orders.
 *
 * Endpoint: GET /v2/orders?status=NEW&restaurantId={storeId}
 *
 * Returns an array of raw order objects from the Delivery Hero API.
 * Each order is validated for required fields before being returned.
 *
 * @param {string} apiKey       - OAuth2 client_id
 * @param {string} apiSecret    - OAuth2 client_secret
 * @param {string} storeId      - Talabat restaurant ID
 * @param {string} environment  - "sandbox" | "production"
 * @param {string} baseUrlOverride
 * @returns {Promise<object[]>}
 */
async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    logger.info(`[TalabatClient] Polling orders for restaurant ${storeId} (${environment})`);

    let token;
    try {
        token = await _getAccessToken(apiKey, apiSecret, baseUrl);
    } catch (err) {
        logger.error("[TalabatClient] Auth failed:", err.message);
        throw err;
    }

    const axiosInstance = createAxiosInstance(baseUrl);

    let response;
    try {
        response = await executeRequest(
            AGGREGATOR_ID,
            "fetchNewOrders",
            () => axiosInstance.get("/v2/orders", {
                headers: { Authorization: `Bearer ${token}` },
                params: {
                    status: "NEW",
                    restaurantId: storeId,
                    limit: 50,
                },
            })
        );
    } catch (err) {
        // If token expired mid-session, invalidate and surface the error
        if (err.type === "auth") {
            invalidateCachedToken(`${AGGREGATOR_ID}:${apiKey}`);
        }
        throw err;
    }

    const orders = Array.isArray(response.data?.orders)
        ? response.data.orders
        : Array.isArray(response.data)
            ? response.data
            : [];

    // Validate each order — drop malformed ones with a warning
    const validOrders = [];
    for (const order of orders) {
        const missing = validateOrderFields(order, REQUIRED_ORDER_FIELDS);
        if (missing.length > 0) {
            logger.warn(`[TalabatClient] Dropping order missing fields: ${missing.join(", ")}`, { orderId: order?.orderId });
            continue;
        }
        validOrders.push(order);
    }

    logger.info(`[TalabatClient] Fetched ${orders.length} orders, ${validOrders.length} valid`);
    return validOrders;
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — acceptOrder
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Accept a Talabat order.
 *
 * Endpoint: POST /v2/order/status/{orderToken}
 * Body: { status: "ACCEPTED", estimatedPickupTime: <ISO8601> }
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId   - The external Talabat order ID (used as orderToken)
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function acceptOrder(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    return _updateOrderStatus(apiKey, apiSecret, storeId, orderId, ORDER_ACTION.ACCEPT, null, environment, baseUrlOverride);
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — rejectOrder
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Reject / cancel a Talabat order.
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId
 * @param {string} reason   - Cancellation reason (passed to API)
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function rejectOrder(apiKey, apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "") {
    return _updateOrderStatus(apiKey, apiSecret, storeId, orderId, ORDER_ACTION.REJECT, reason, environment, baseUrlOverride);
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — markReady
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Mark a Talabat order as ready for pickup.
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
    return _updateOrderStatus(apiKey, apiSecret, storeId, orderId, ORDER_ACTION.READY, null, environment, baseUrlOverride);
}

// ─────────────────────────────────────────────────────────────────────────────
// Internal — _updateOrderStatus
// ─────────────────────────────────────────────────────────────────────────────

async function _updateOrderStatus(apiKey, apiSecret, storeId, orderId, action, reason, environment, baseUrlOverride) {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const token = await _getAccessToken(apiKey, apiSecret, baseUrl);
    const axiosInstance = createAxiosInstance(baseUrl);

    const body = { status: action };
    if (reason) body.cancellationReason = toStr(reason).slice(0, 200);
    if (action === ORDER_ACTION.ACCEPT) {
        // Provide a reasonable estimated pickup time (15 min from now)
        body.estimatedPickupTime = new Date(Date.now() + 15 * 60 * 1000).toISOString();
    }

    try {
        await executeRequest(
            AGGREGATOR_ID,
            `updateOrderStatus(${action})`,
            () => axiosInstance.post(`/v2/order/status/${encodeURIComponent(orderId)}`, body, {
                headers: { Authorization: `Bearer ${token}` },
            }),
            { maxRetries: 2 }
        );
        logger.info(`[TalabatClient] Order ${orderId} updated to ${action}`);
        return { success: true, message: `Order ${action} in Talabat` };
    } catch (err) {
        if (err.type === "auth") invalidateCachedToken(`${AGGREGATOR_ID}:${apiKey}`);
        logger.error(`[TalabatClient] Failed to update order ${orderId} to ${action}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Order Mapper — Talabat schema → Zayka schema
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Map a raw Talabat order payload to the Zayka internal order schema.
 *
 * Talabat order fields (Delivery Hero v2 schema):
 *   orderId, restaurantId, status, customer.{firstName, lastName, mobileNumber, email},
 *   delivery.{address, city, latitude, longitude}, payment.{totalAmount, method},
 *   items[].{itemId, title, quantity, price, modifiers[]},
 *   specialInstructions, createdAt, orderToken, estimatedDeliveryTime
 *
 * @param {object} rawOrder         - Raw order from Talabat API
 * @param {object} branchStoreIds   - Map of { [branchId]: storeId } for branch resolution
 * @returns {object} Zayka-format order document
 */
function mapTalabatOrder(rawOrder, branchStoreIds = {}) {
    const totalAmount = toPositiveNumber(rawOrder.payment?.totalAmount);
    const paymentMethod = toStr(rawOrder.payment?.method, "unknown").toLowerCase();

    const items = (Array.isArray(rawOrder.items) ? rawOrder.items : []).map((item) => {
        const qty = toPositiveNumber(item.quantity) || 1;
        const price = toPositiveNumber(item.price);
        const modifiers = (Array.isArray(item.modifiers) ? item.modifiers : []).map((mod) => ({
            name: toStr(mod.name || mod.title),
            price: toPositiveNumber(mod.price),
        }));
        return {
            name: toStr(item.title || item.name, "Unknown Item"),
            quantity: qty,
            price: price,
            total: parseFloat((qty * price).toFixed(3)),
            sku: toStr(item.itemId || item.sku),
            modifiers: modifiers.length > 0 ? modifiers : undefined,
            notes: toStr(item.specialInstructions || item.notes),
        };
    });

    // Resolve branch from storeId mapping
    const storeId = toStr(rawOrder.restaurantId);
    const resolvedBranchIds = _resolveBranchIds(storeId, branchStoreIds);

    // Customer info
    const firstName = toStr(rawOrder.customer?.firstName);
    const lastName = toStr(rawOrder.customer?.lastName);
    const customerName = [firstName, lastName].filter(Boolean).join(" ") || "Talabat Customer";

    // Delivery address
    const deliveryAddr = rawOrder.delivery?.address
        ? [rawOrder.delivery.address, rawOrder.delivery.city].filter(Boolean).join(", ")
        : "Talabat Delivery Address";

    return {
        externalOrderId: toStr(rawOrder.orderId),
        externalOrderToken: toStr(rawOrder.orderToken),
        source: "talabat",
        aggregatorSource: "talabat",
        isAggregatorOrder: true,
        customerName,
        customerPhone: toStr(rawOrder.customer?.mobileNumber || rawOrder.customer?.phone),
        customerEmail: toStr(rawOrder.customer?.email),
        deliveryAddress: toStr(deliveryAddr).slice(0, 500),
        deliveryLatitude: rawOrder.delivery?.latitude ? Number(rawOrder.delivery.latitude) : null,
        deliveryLongitude: rawOrder.delivery?.longitude ? Number(rawOrder.delivery.longitude) : null,
        totalAmount,
        discountAmount: toPositiveNumber(rawOrder.payment?.discountAmount || rawOrder.voucher?.amount),
        discountFundedBy: toStr(rawOrder.voucher?.fundedBy || rawOrder.payment?.discountFundedBy || "unknown"),
        paymentMethod,
        orderType: "delivery",
        status: "pending",
        internalStatus: DH_STATUS_MAP[toStr(rawOrder.status)] || "pending",
        items,
        branchIds: resolvedBranchIds,
        usingAggregatorRider: true,
        specialInstructions: toStr(rawOrder.specialInstructions).slice(0, 500),
        estimatedDeliveryTime: rawOrder.estimatedDeliveryTime || null,
        aggregatorCreatedAt: rawOrder.createdAt || null,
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
            break; // One branch per store ID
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
    mapTalabatOrder,
};
