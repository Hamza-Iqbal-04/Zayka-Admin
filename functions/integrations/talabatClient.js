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
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    validateOrderFields,
    resolveAggregatorBaseUrl,
    getTalabatAccessToken,
    unwrapAggregatorPayload,
    safeCoord,
    toPositiveNumber,
    toStr,
} = require("./baseAggregatorClient");

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

const AGGREGATOR_ID = "talabat";

/** Delivery Hero order statuses mapped to our internal schema */
const DH_STATUS_MAP = {
    // DH → Qore
    "NEW": "pending",
    "ACCEPTED": "preparing",
    "PREPARED": "prepared",
    "PICKED_UP": "out_for_delivery",
    "DELIVERED": "delivered",
    "CANCELLED": "cancelled",
    "CANCELED": "cancelled",
    "REJECTED": "cancelled",
};

function _firstNumeric(...candidates) {
    for (const c of candidates) {
        if (c === undefined || c === null || c === "") continue;
        return c;
    }
    return 0;
}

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
async function _getAccessToken(clientId, clientSecret, baseUrl, opts = {}) {
    return getTalabatAccessToken({
        apiKey: clientId,
        apiSecret: clientSecret,
        baseUrl,
        authMode: opts.authMode,
        authPath: opts.authPath,
        forceRefresh: opts.forceRefresh === true,
    });
}

// ─────────────────────────────────────────────────────────────────────────────
// Resolve base URL from config
// ─────────────────────────────────────────────────────────────────────────────

function _resolveBaseUrl(environment, baseUrlOverride) {
    return resolveAggregatorBaseUrl(AGGREGATOR_ID, environment, baseUrlOverride);
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — fetchNewOrders
// ─────────────────────────────────────────────────────────────────────────────

async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    logger.info(`[TalabatClient] Polling orders for restaurant ${storeId} (${environment})`);

    let auth = await _getAccessToken(apiKey, apiSecret, baseUrl, opts);
    const axiosInstance = createAxiosInstance(baseUrl);
    const pageSize = 50;
    const maxPages = 4;
    const ordersPath = toStr(opts.ordersPath, "/v2/orders");

    const allOrders = [];
    for (let page = 1; page <= maxPages; page++) {
        const response = await executeRequest(
            AGGREGATOR_ID,
            "fetchNewOrders",
            () => axiosInstance.get(ordersPath, {
                headers: { Authorization: `Bearer ${auth.token}` },
                params: {
                    status: "NEW",
                    restaurantId: storeId,
                    limit: pageSize,
                    page,
                },
            }),
            {
                tokenCacheKey: auth.cacheKey,
                circuitKey: opts.circuitKey,
                onAuthRefresh: async () => {
                    auth = await _getAccessToken(apiKey, apiSecret, baseUrl, { ...opts, forceRefresh: true });
                },
            }
        );

        const raw = response.data;
        const batch = Array.isArray(raw?.data?.orders)
            ? raw.data.orders
            : Array.isArray(raw?.data)
                ? raw.data
                : Array.isArray(raw?.orders)
                    ? raw.orders
                    : Array.isArray(raw)
                        ? raw
                        : [];
        allOrders.push(...batch);
        if (batch.length < pageSize) break;
    }

    const validOrders = [];
    for (const raw of allOrders) {
        const order = normalizeTalabatOrderPayload(raw);
        const missing = validateOrderFields(order, REQUIRED_ORDER_FIELDS);
        if (missing.length > 0) {
            logger.warn(`[TalabatClient] Dropping order missing fields: ${missing.join(", ")}`, { orderId: order?.orderId });
            continue;
        }
        validOrders.push(order);
    }

    logger.info(`[TalabatClient] Fetched ${allOrders.length} orders, ${validOrders.length} valid`);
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
async function acceptOrder(apiKey, apiSecret, storeId, orderTokenOrId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    return _updateOrderStatus(apiKey, apiSecret, storeId, orderTokenOrId, ORDER_ACTION.ACCEPT, null, environment, baseUrlOverride, opts);
}

async function rejectOrder(apiKey, apiSecret, storeId, orderTokenOrId, reason, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    return _updateOrderStatus(apiKey, apiSecret, storeId, orderTokenOrId, ORDER_ACTION.REJECT, reason, environment, baseUrlOverride, opts);
}

async function markReady(apiKey, apiSecret, storeId, orderTokenOrId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    return _updateOrderStatus(apiKey, apiSecret, storeId, orderTokenOrId, ORDER_ACTION.READY, null, environment, baseUrlOverride, opts);
}

function normalizeTalabatOrderPayload(rawOrder) {
    const src = unwrapAggregatorPayload(rawOrder);
    const addrObj = src.delivery?.address && typeof src.delivery.address === "object"
        ? src.delivery.address
        : null;
    const rawItems = Array.isArray(src.items)
        ? src.items
        : Array.isArray(src.products)
            ? src.products
            : [];
    const normalizedItems = rawItems.map((item) => ({
        ...item,
        itemId: item.itemId || item.sku || item.remoteCode || item.id,
        title: item.title || item.name,
        quantity: _firstNumeric(item.quantity, item.qty, 1),
        price: _firstNumeric(item.price, item.unitPrice, item.paidPrice, 0),
        modifiers: Array.isArray(item.modifiers)
            ? item.modifiers
            : Array.isArray(item.selectedToppings)
                ? item.selectedToppings
                : Array.isArray(item.options)
                    ? item.options
                    : [],
    }));

    return {
        ...src,
        orderId: toStr(src.orderId || src.code || src.remoteOrderId || src.id),
        orderToken: toStr(src.orderToken || src.token),
        restaurantId: toStr(
            src.restaurantId ||
            src.vendorId ||
            src.platformRestaurantId ||
            src.vendor?.remoteId ||
            src.vendor?.id ||
            src.remoteVendorId ||
            src.remoteId
        ),
        status: toStr(src.status || src.orderStatus || "NEW").toUpperCase(),
        payment: {
            ...(src.payment && typeof src.payment === "object" ? src.payment : {}),
            totalAmount: _firstNumeric(src.payment?.totalAmount, src.price?.grandTotal, src.totalAmount, src.grandTotal, 0),
            method: src.payment?.method || src.payment?.type || "unknown",
            discountAmount: _firstNumeric(src.payment?.discountAmount, src.price?.discountAmountTotal, src.voucher?.amount, 0),
            discountFundedBy: src.payment?.discountFundedBy || src.voucher?.fundedBy || "",
        },
        customer: {
            ...(src.customer && typeof src.customer === "object" ? src.customer : {}),
            firstName: src.customer?.firstName || src.customer?.name || "",
            lastName: src.customer?.lastName || "",
            mobileNumber: src.customer?.mobileNumber || src.customer?.mobilePhone || src.customer?.phone || "",
            email: src.customer?.email || "",
        },
        delivery: {
            ...(src.delivery && typeof src.delivery === "object" ? src.delivery : {}),
            address: addrObj
                ? [addrObj.street, addrObj.building, addrObj.number, addrObj.flatNumber].filter(Boolean).join(", ")
                : toStr(src.delivery?.address),
            city: addrObj?.city || src.delivery?.city || "",
            latitude: addrObj?.latitude ?? src.delivery?.latitude ?? null,
            longitude: addrObj?.longitude ?? src.delivery?.longitude ?? null,
        },
        items: normalizedItems,
        specialInstructions: src.specialInstructions || src.comments?.customerComment || src.note || "",
        createdAt: src.createdAt || src.created_at || null,
        estimatedDeliveryTime: src.estimatedDeliveryTime || src.delivery?.expectedDeliveryTime || null,
    };
}

async function _updateOrderStatus(apiKey, apiSecret, storeId, orderTokenOrId, action, reason, environment, baseUrlOverride, opts = {}) {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    let auth = await _getAccessToken(apiKey, apiSecret, baseUrl, opts);
    const axiosInstance = createAxiosInstance(baseUrl);

    const body = { status: action };
    if (reason) body.cancellationReason = toStr(reason).slice(0, 200);
    if (action === ORDER_ACTION.ACCEPT) {
        body.estimatedPickupTime = new Date(Date.now() + 15 * 60 * 1000).toISOString();
    }

    const statusPathTemplate = toStr(opts.statusPath);
    const resolvedPath = statusPathTemplate
        ? statusPathTemplate.replace("{orderId}", encodeURIComponent(orderTokenOrId)).replace("{orderToken}", encodeURIComponent(orderTokenOrId))
        : `/v2/order/status/${encodeURIComponent(orderTokenOrId)}`;
    const method = toStr(opts.acceptMethod, "post").toLowerCase() === "put" ? "put" : "post";

    await executeRequest(
        AGGREGATOR_ID,
        `updateOrderStatus(${action})`,
        () => axiosInstance[method](resolvedPath, body, {
            headers: { Authorization: `Bearer ${auth.token}` },
        }),
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            circuitKey: opts.circuitKey,
            onAuthRefresh: async () => {
                auth = await _getAccessToken(apiKey, apiSecret, baseUrl, { ...opts, forceRefresh: true });
            },
        }
    );
    logger.info(`[TalabatClient] Order ${orderTokenOrId} updated to ${action}`);
    return { success: true, message: `Order ${action} in Talabat` };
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
function mapTalabatOrder(rawInput, branchStoreIds = {}) {
    const rawOrder = normalizeTalabatOrderPayload(rawInput);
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
        deliveryLatitude: safeCoord(rawOrder.delivery?.latitude, -90, 90),
        deliveryLongitude: safeCoord(rawOrder.delivery?.longitude, -180, 180),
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
            return resolvedBranchIds; // Exact Vendor/Store ID match first
        }
    }
    for (const branchId of Object.keys(branchStoreIds)) {
        if (toStr(branchId) === storeId) {
            resolvedBranchIds.push(branchId);
            return resolvedBranchIds; // Fallback: Remote ID matches Firebase Branch id directly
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
    normalizeTalabatOrderPayload,
};
