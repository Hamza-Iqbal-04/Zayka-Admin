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
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    validateOrderFields,
    resolveAggregatorBaseUrl,
    getKeetaAccessToken,
    buildKeetaSignature,
    toPositiveNumber,
    toStr,
} = require("./baseAggregatorClient");

// ─────────────────────────────────────────────────────────────────────────────
// Constants
// ─────────────────────────────────────────────────────────────────────────────

const AGGREGATOR_ID = "keeta";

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
    return resolveAggregatorBaseUrl(AGGREGATOR_ID, environment, baseUrlOverride);
}

// ─────────────────────────────────────────────────────────────────────────────
// Auth — OAuth2 Client Credentials + Open Platform Signing
// ─────────────────────────────────────────────────────────────────────────────

async function _getAccessToken(appId, appSecret, baseUrl, opts = {}) {
    return getKeetaAccessToken({
        apiKey: appId,
        apiSecret: appSecret,
        baseUrl,
        apiProfile: opts.apiProfile,
        authPath: opts.authPath,
        forceRefresh: opts.forceRefresh === true,
    });
}

function _buildKeetaOpenRequest(baseUrl, path, apiKey, apiSecret, token, body) {
    const signedBody = {
        appId: toStr(apiKey),
        accessToken: token,
        timestamp: Math.floor(Date.now() / 1000),
        ...body,
    };
    signedBody.sig = buildKeetaSignature(`${baseUrl}${path}`, signedBody, apiSecret);
    return signedBody;
}

// ─────────────────────────────────────────────────────────────────────────────
// Public API — fetchNewOrders
// ─────────────────────────────────────────────────────────────────────────────

async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    logger.info(`[KeetaClient] Polling orders for shop ${storeId} (${environment})`);

    let auth = await _getAccessToken(apiKey, apiSecret, baseUrl, opts);
    const axiosInstance = createAxiosInstance(baseUrl);
    const pageSize = 50;
    const maxPages = 4;

    const allOrders = [];
    for (let pageNum = 1; pageNum <= maxPages; pageNum++) {
        const response = await executeRequest(
            AGGREGATOR_ID,
            "fetchNewOrders",
            () => {
                if (auth.profile === "open_platform") {
                    const path = toStr(opts.ordersPath, "/api/open/order/list");
                    const signedBody = _buildKeetaOpenRequest(baseUrl, path, apiKey, apiSecret, auth.token, {
                        shopId: storeId,
                        status: "pending",
                        pageSize,
                        pageNum,
                    });
                    return axiosInstance.post(path, signedBody, {
                        headers: { Authorization: `Bearer ${auth.token}` },
                    });
                }
                const path = toStr(opts.ordersPath, "/open/api/v1/order/list");
                return axiosInstance.get(path, {
                    headers: { Authorization: `Bearer ${auth.token}` },
                    params: {
                        shopId: storeId,
                        status: "pending",
                        pageSize,
                        pageNum,
                    },
                });
            },
            {
                tokenCacheKey: auth.cacheKey,
                onAuthRefresh: async () => {
                    auth = await _getAccessToken(apiKey, apiSecret, baseUrl, { ...opts, forceRefresh: true });
                },
            }
        );

        const data = response.data?.data || response.data;
        const batch = Array.isArray(data?.list)
            ? data.list
            : Array.isArray(data?.orders)
                ? data.orders
                : Array.isArray(data)
                    ? data
                    : [];
        allOrders.push(...batch);
        if (batch.length < pageSize) break;
    }

    const validOrders = [];
    for (const order of allOrders) {
        const missing = validateOrderFields(order, REQUIRED_ORDER_FIELDS);
        if (missing.length > 0) {
            logger.warn(`[KeetaClient] Dropping order missing fields: ${missing.join(", ")}`, { orderId: order?.keetaOrderId });
            continue;
        }
        validOrders.push(order);
    }

    logger.info(`[KeetaClient] Fetched ${allOrders.length} orders, ${validOrders.length} valid`);
    return validOrders;
}

async function _postKeetaOrderAction({ apiKey, apiSecret, storeId, environment, baseUrlOverride, label, openPath, legacyPath, payload, opts = {} }) {
    const baseUrl = _resolveBaseUrl(environment, baseUrlOverride);
    let auth = await _getAccessToken(apiKey, apiSecret, baseUrl, opts);
    const axiosInstance = createAxiosInstance(baseUrl);

    await executeRequest(
        AGGREGATOR_ID,
        label,
        () => {
            if (auth.profile === "open_platform") {
                const body = _buildKeetaOpenRequest(baseUrl, openPath, apiKey, apiSecret, auth.token, payload);
                return axiosInstance.post(openPath, body, { headers: { Authorization: `Bearer ${auth.token}` } });
            }
            return axiosInstance.post(legacyPath, payload, { headers: { Authorization: `Bearer ${auth.token}` } });
        },
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await _getAccessToken(apiKey, apiSecret, baseUrl, { ...opts, forceRefresh: true });
            },
        }
    );
}

async function acceptOrder(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    await _postKeetaOrderAction({
        apiKey,
        apiSecret,
        storeId,
        environment,
        baseUrlOverride,
        label: "acceptOrder",
        openPath: "/api/open/order/confirm",
        legacyPath: "/open/api/v1/order/accept",
        payload: {
            orderId,
            shopId: storeId,
            estimatedPrepTime: 15,
            estimatedPickupTime: 20,
        },
        opts,
    });
    logger.info(`[KeetaClient] Order ${orderId} accepted`);
    return { success: true, message: "Order accepted in Keeta" };
}

async function rejectOrder(apiKey, apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    await _postKeetaOrderAction({
        apiKey,
        apiSecret,
        storeId,
        environment,
        baseUrlOverride,
        label: "rejectOrder",
        openPath: "/api/open/order/cancel",
        legacyPath: "/open/api/v1/order/cancel",
        payload: {
            orderId,
            shopId: storeId,
            cancelReason: toStr(reason, "Cancelled by merchant").slice(0, 200),
            cancelReasonCode: "merchant_cancel",
        },
        opts,
    });
    logger.info(`[KeetaClient] Order ${orderId} rejected. Reason: ${reason}`);
    return { success: true, message: "Order rejected in Keeta" };
}

async function markReady(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "", opts = {}) {
    await _postKeetaOrderAction({
        apiKey,
        apiSecret,
        storeId,
        environment,
        baseUrlOverride,
        label: "markReady",
        openPath: "/api/open/order/prepare",
        legacyPath: "/open/api/v1/order/ready",
        payload: {
            orderId,
            shopId: storeId,
        },
        opts,
    });
    logger.info(`[KeetaClient] Order ${orderId} marked ready`);
    return { success: true, message: "Order marked ready in Keeta" };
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
