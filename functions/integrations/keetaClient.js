"use strict";

const { logger } = require("firebase-functions");

/**
 * Fetch new orders from Keeta API (stubbed / mock)
 */
async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[KeetaClient] Fetching new orders for store ${storeId} (${environment})`);
    
    // Simulate API delay
    await new Promise((resolve) => setTimeout(resolve, 500));

    const now = new Date();
    const mockOrder = {
        keetaOrderId: `KEE-${Math.floor(100000 + Math.random() * 900000)}`,
        shopId: storeId,
        buyerInfo: {
            nickname: "Keeta User",
            phoneNumber: "+97444445555"
        },
        deliveryInfo: {
            shippingAddress: "West Bay, Tower A, Doha, Qatar"
        },
        paymentDetails: {
            payAmount: 95.00
        },
        dishList: [
            {
                dishName: "Butter Chicken",
                quantity: 2,
                unitPrice: 40.00
            },
            {
                dishName: "Garlic Naan",
                quantity: 2,
                unitPrice: 7.50
            }
        ],
        orderTime: now.toISOString()
    };

    // Return mock order 60% of the time
    return Math.random() > 0.4 ? [mockOrder] : [];
}

/**
 * Accept a Keeta order
 */
async function acceptOrder(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[KeetaClient] Accept order ${orderId} for store ${storeId}`);
    return { success: true, message: "Order accepted in Keeta" };
}

/**
 * Reject a Keeta order
 */
async function rejectOrder(apiKey, apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[KeetaClient] Reject order ${orderId} for store ${storeId}. Reason: ${reason}`);
    return { success: true, message: "Order rejected in Keeta" };
}

/**
 * Mark a Keeta order as ready for pickup
 */
async function markReady(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[KeetaClient] Order ${orderId} marked ready for store ${storeId}`);
    return { success: true, message: "Order marked ready in Keeta" };
}

/**
 * Map Keeta-specific fields to Zayka internal order schema
 */
function mapKeetaOrder(rawOrder, branchStoreIds = {}) {
    const totalAmount = Number(rawOrder.paymentDetails?.payAmount || 0);
    const items = (rawOrder.dishList || []).map((item) => {
        const qty = Number(item.quantity || 1);
        const price = Number(item.unitPrice || 0);
        return {
            name: String(item.dishName || "Unknown Item"),
            quantity: qty,
            price: price,
            total: qty * price
        };
    });

    // Resolve branch ID from storeId mapping
    let resolvedBranchIds = [];
    const storeId = String(rawOrder.shopId || "");
    if (storeId) {
        for (const [branchId, bStoreId] of Object.entries(branchStoreIds)) {
            if (String(bStoreId).trim() === storeId.trim()) {
                resolvedBranchIds.push(branchId);
                break;
            }
        }
    }

    return {
        externalOrderId: String(rawOrder.keetaOrderId),
        source: "keeta",
        aggregatorSource: "keeta",
        isAggregatorOrder: true,
        customerName: String(rawOrder.buyerInfo?.nickname || "Keeta Customer"),
        customerPhone: String(rawOrder.buyerInfo?.phoneNumber || ""),
        deliveryAddress: String(rawOrder.deliveryInfo?.shippingAddress || "Keeta Delivery Address"),
        totalAmount: totalAmount,
        orderType: "delivery",
        status: "pending",
        items: items,
        branchIds: resolvedBranchIds,
        usingAggregatorRider: true, // Default to aggregator rider
    };
}

module.exports = {
    fetchNewOrders,
    acceptOrder,
    rejectOrder,
    markReady,
    mapKeetaOrder
};
