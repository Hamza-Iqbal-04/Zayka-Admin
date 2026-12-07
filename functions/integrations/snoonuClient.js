"use strict";

/**
 * snoonuClient.js — Production Snoonu Partner API Client
 * =======================================================
 * Implements the Snoonu S-Cloud / Partner API for POS order integration.
 *
 * Auth:    API Key via Authorization: Bearer header (no token exchange needed)
 * Orders:  Webhook-push primary + Polling fallback
 * Status:  PUT /partner/v1/orders/{orderId}/confirm|cancel|ready
 *
 * Base URL (production): https://api.snoonu.com
 * Base URL (sandbox):    https://sandbox-api.snoonu.com
 *
 * To get credentials: contact Snoonu merchant support → request S-Cloud API access.
 * API key is stored as-is from `orderApiConfig.apiKey` (Snoonu uses direct API key auth,
 * no OAuth flow — the key IS the bearer token).
 *
 * NOTE: All base URLs and paths are overridable via `baseUrl` in Firestore config.
 * Once Snoonu provides a sandbox endpoint, set environment=sandbox + baseUrl in settings.
 */

const { logger } = require("firebase-functions");
const {
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    validateOrderFields,
    resolveAggregatorBaseUrl,
    toPositiveNumber,
    toStr,
} = require("./baseAggregatorClient");

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

const AGGREGATOR_ID = "snoonu";

/** Snoonu order statuses → Zayka statuses */
const SNOONU_STATUS_MAP = {
    "new": "pending",
    "accepted": "preparing",
    "preparing": "preparing",
    "ready": "prepared",
    "picked_up": "out_for_delivery",
    "delivered": "delivered",
    "cancelled": "cancelled",
    "rejected": "cancelled",
};

/** Required fields for validation */
const REQUIRED_ORDER_FIELDS = ["id", "merchant_id", "billing.grand_total"];

// ─────────────────────────────────────────────────────────────────────────────
// Resolve base URL
// ─────────────────────────────────────────────────────────────────────────────

function _resolveBaseUrl(environment, baseUrlOverride) {
    return resolveAggregatorBaseUrl(AGGREGATOR_ID, environment, baseUrlOverride);
}

// ─────────────────────────────────────────────────────────────────────────────
// Build auth headers
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Snoonu uses a static API key (no OAuth exchange).
 * The key is sent as `Authorization: Bearer <apiKey>` on every request.
 * Some Snoonu implementations use `X-Api-Key` header — both are tried.
 *
 * @param {string} apiKey
 * @returns {object} headers object
 */
function _buildAuthHeaders(apiKey) {
    return {
        "Authorization": `Bearer ${apiKey}`,
        "X-Api-Key": apiKey,
        "X-Partner-Type": "pos",
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — fetchNewOrders
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Poll Snoonu for new/pending orders.
 *
 * Endpoint: GET /partner/v1/orders
 * Params:   { merchant_id, status: "new", limit: 50 }
 *
 * @param {string} apiKey
 * @param {string} apiSecret    - Not used by Snoonu (kept for interface compatibility)
 * @param {string} storeId      - Snoonu merchant ID
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<object[]>}
 */
async function fetchNewOrders(apiKey, _apiSecret, storeId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    logger.info(`[SnoonuClient] Polling orders for merchant ${storeId} (${environment})`);

    if (!apiKey || apiKey.trim() === "") {
        throw new AggregatorApiError("Snoonu API key is required", "auth", null, false);
    }

    const axiosInstance = createAxiosInstance(baseUrl);
    const limit = 50;
    const maxPages = 4;
    const ordersPath = toStr(opts.ordersPath, "/partner/v1/orders");

    const allOrders = [];
    for (let page = 0; page < maxPages; page++) {
        const offset = page * limit;
        const response = await executeRequest(
            AGGREGATOR_ID,
            "fetchNewOrders",
            () => axiosInstance.get(ordersPath, {
                headers: _buildAuthHeaders(apiKey),
                params: {
                    merchant_id: storeId,
                    status: "new",
                    limit,
                    offset,
                },
            })
        );

        const raw = response.data;
        const batch = Array.isArray(raw?.data?.orders)
            ? raw.data.orders
            : Array.isArray(raw?.orders)
                ? raw.orders
                : Array.isArray(raw)
                    ? raw
                    : [];
        allOrders.push(...batch);
        if (batch.length < limit) break;
    }

    const validOrders = [];
    for (const order of allOrders) {
        const missing = validateOrderFields(order, REQUIRED_ORDER_FIELDS);
        if (missing.length > 0) {
            logger.warn(`[SnoonuClient] Dropping order missing fields: ${missing.join(", ")}`, { orderId: order?.id });
            continue;
        }
        validOrders.push(order);
    }

    logger.info(`[SnoonuClient] Fetched ${allOrders.length} orders, ${validOrders.length} valid`);
    return validOrders;
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — acceptOrder
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Accept/confirm a Snoonu order.
 *
 * Endpoint: PUT /partner/v1/orders/{orderId}/confirm
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function acceptOrder(apiKey, _apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const axiosInstance = createAxiosInstance(baseUrl);

    try {
        await executeRequest(
            AGGREGATOR_ID,
            "acceptOrder",
            () => axiosInstance.put(
                `/partner/v1/orders/${encodeURIComponent(orderId)}/confirm`,
                {
                    merchant_id: storeId,
                    estimated_preparation_time: 15, // minutes
                },
                { headers: _buildAuthHeaders(apiKey) }
            ),
            { maxRetries: 2 }
        );
        logger.info(`[SnoonuClient] Order ${orderId} accepted`);
        return { success: true, message: "Order accepted in Snoonu" };
    } catch (err) {
        logger.error(`[SnoonuClient] Accept failed for order ${orderId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — rejectOrder
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Reject/cancel a Snoonu order.
 *
 * Endpoint: PUT /partner/v1/orders/{orderId}/cancel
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
async function rejectOrder(apiKey, _apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const axiosInstance = createAxiosInstance(baseUrl);

    try {
        await executeRequest(
            AGGREGATOR_ID,
            "rejectOrder",
            () => axiosInstance.put(
                `/partner/v1/orders/${encodeURIComponent(orderId)}/cancel`,
                {
                    merchant_id: storeId,
                    cancellation_reason: toStr(reason, "Cancelled by merchant").slice(0, 200),
                },
                { headers: _buildAuthHeaders(apiKey) }
            ),
            { maxRetries: 2 }
        );
        logger.info(`[SnoonuClient] Order ${orderId} rejected. Reason: ${reason}`);
        return { success: true, message: "Order rejected in Snoonu" };
    } catch (err) {
        logger.error(`[SnoonuClient] Reject failed for order ${orderId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — markReady
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Mark a Snoonu order as ready for pickup.
 *
 * Endpoint: PUT /partner/v1/orders/{orderId}/ready
 *
 * @param {string} apiKey
 * @param {string} apiSecret
 * @param {string} storeId
 * @param {string} orderId
 * @param {string} environment
 * @param {string} baseUrlOverride
 * @returns {Promise<{success: boolean, message: string}>}
 */
async function markReady(apiKey, _apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    const axiosInstance = createAxiosInstance(baseUrl);

    try {
        await executeRequest(
            AGGREGATOR_ID,
            "markReady",
            () => axiosInstance.put(
                `/partner/v1/orders/${encodeURIComponent(orderId)}/ready`,
                { merchant_id: storeId },
                { headers: _buildAuthHeaders(apiKey) }
            ),
            { maxRetries: 2 }
        );
        logger.info(`[SnoonuClient] Order ${orderId} marked ready`);
        return { success: true, message: "Order marked ready in Snoonu" };
    } catch (err) {
        logger.error(`[SnoonuClient] markReady failed for order ${orderId}:`, err.message);
        throw err;
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Order Mapper — Snoonu schema → Zayka schema
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Map a raw Snoonu order payload to the Zayka internal order schema.
 *
 * Snoonu order fields:
 *   id, merchant_id, order_status,
 *   customer_info.{ name, phone, email },
 *   delivery_location.{ address_text, lat, lng, area, city },
 *   billing.{ grand_total, subtotal, delivery_fee, discount },
 *   cart.items[].{ item_name, item_id, quantity, unit_price, notes, options[] },
 *   special_instructions, created_at, expected_delivery_time
 *
 * @param {object} rawOrder
 * @param {object} branchStoreIds
 * @returns {object}
 */
function mapSnoonuOrder(rawOrder, branchStoreIds = {}) {
    const totalAmount = toPositiveNumber(rawOrder.billing?.grand_total);
    const deliveryFee = toPositiveNumber(rawOrder.billing?.delivery_fee);
    const discount = toPositiveNumber(rawOrder.billing?.discount);

    const items = (Array.isArray(rawOrder.cart?.items) ? rawOrder.cart.items : []).map((item) => {
        const qty = toPositiveNumber(item.quantity) || 1;
        const price = toPositiveNumber(item.unit_price);
        const options = (Array.isArray(item.options) ? item.options : []).map((opt) => ({
            name: toStr(opt.name || opt.option_name),
            price: toPositiveNumber(opt.price),
        }));
        return {
            name: toStr(item.item_name || item.name, "Unknown Item"),
            quantity: qty,
            price: price,
            total: parseFloat((qty * price).toFixed(3)),
            sku: toStr(item.item_id || item.sku),
            notes: toStr(item.notes),
            modifiers: options.length > 0 ? options : undefined,
        };
    });

    // Resolve branch
    const storeId = toStr(rawOrder.merchant_id);
    const resolvedBranchIds = _resolveBranchIds(storeId, branchStoreIds);

    // Delivery address
    const addrParts = [
        rawOrder.delivery_location?.address_text,
        rawOrder.delivery_location?.area,
        rawOrder.delivery_location?.city,
    ].filter(Boolean);
    const deliveryAddress = addrParts.join(", ") || "Snoonu Delivery Address";

    return {
        externalOrderId: toStr(rawOrder.id),
        source: "snoonu",
        aggregatorSource: "snoonu",
        isAggregatorOrder: true,
        customerName: toStr(rawOrder.customer_info?.name, "Snoonu Customer"),
        customerPhone: toStr(rawOrder.customer_info?.phone),
        customerEmail: toStr(rawOrder.customer_info?.email),
        deliveryAddress: deliveryAddress.slice(0, 500),
        deliveryLatitude: rawOrder.delivery_location?.lat ? Number(rawOrder.delivery_location.lat) : null,
        deliveryLongitude: rawOrder.delivery_location?.lng ? Number(rawOrder.delivery_location.lng) : null,
        totalAmount,
        deliveryFee,
        discountAmount: discount,
        discountFundedBy: toStr(rawOrder.billing?.discount_funded_by || "aggregator"),
        paymentMethod: "aggregator_collected",
        orderType: "delivery",
        status: "pending",
        internalStatus: SNOONU_STATUS_MAP[toStr(rawOrder.order_status).toLowerCase()] || "pending",
        items,
        branchIds: resolvedBranchIds,
        usingAggregatorRider: true,
        specialInstructions: toStr(rawOrder.special_instructions).slice(0, 500),
        estimatedDeliveryTime: rawOrder.expected_delivery_time || null,
        aggregatorCreatedAt: rawOrder.created_at || null,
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
    mapSnoonuOrder,
};
