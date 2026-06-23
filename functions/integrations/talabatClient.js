"use strict";

const { logger } = require("firebase-functions");

/**
 * Fetch new orders from Talabat API (stubbed / mock)
 */
async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[TalabatClient] Fetching new orders for store ${storeId} (${environment})`);
    
    // Simulate API delay
    await new Promise((resolve) => setTimeout(resolve, 500));

    const now = new Date();
    const mockOrder = {
        orderId: `TAL-${Math.floor(100000 + Math.random() * 900000)}`,
        restaurantId: storeId,
        customer: {
            firstName: "Jatin",
            lastName: "Singh",
            mobileNumber: "+97455556666"
        },
        delivery: {
            address: "Building 12, Floor 3, Al Sadd, Doha, Qatar"
        },
        payment: {
            method: "CREDIT_CARD",
            totalAmount: 110.00
        },
        items: [
            {
                itemId: "biryani_01",
                title: "Chicken Biryani",
                quantity: 2,
                price: 45.00
            },
            {
                itemId: "coke_01",
                title: "Diet Coke",
                quantity: 4,
                price: 5.00
            }
        ],
        createdAt: now.toISOString()
    };

    // Return mock order 60% of the time
    return Math.random() > 0.4 ? [mockOrder] : [];
}

/**
 * Accept a Talabat order
 */
async function acceptOrder(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[TalabatClient] Accept order ${orderId} for store ${storeId}`);
    return { success: true, message: "Order accepted in Talabat" };
}

/**
 * Reject a Talabat order
 */
async function rejectOrder(apiKey, apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[TalabatClient] Reject order ${orderId} for store ${storeId}. Reason: ${reason}`);
    return { success: true, message: "Order rejected in Talabat" };
}

/**
 * Mark a Talabat order as ready for pickup
 */
async function markReady(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[TalabatClient] Order ${orderId} marked ready for store ${storeId}`);
    return { success: true, message: "Order marked ready in Talabat" };
}

/**
 * Map Talabat-specific fields to Zayka internal order schema
 */
function mapTalabatOrder(rawOrder, branchStoreIds = {}) {
    const totalAmount = Number(rawOrder.payment?.totalAmount || 0);
    const items = (rawOrder.items || []).map((item) => {
        const qty = Number(item.quantity || 1);
        const price = Number(item.price || 0);
        return {
            name: String(item.title || "Unknown Item"),
            quantity: qty,
            price: price,
            total: qty * price
        };
    });

    // Resolve branch ID from storeId mapping
    let resolvedBranchIds = [];
    const storeId = String(rawOrder.restaurantId || "");
    if (storeId) {
        for (const [branchId, bStoreId] of Object.entries(branchStoreIds)) {
            if (String(bStoreId).trim() === storeId.trim()) {
                resolvedBranchIds.push(branchId);
                break;
            }
        }
    }

    return {
        externalOrderId: String(rawOrder.orderId),
        source: "talabat",
        aggregatorSource: "talabat",
        isAggregatorOrder: true,
        customerName: `${rawOrder.customer?.firstName || ""} ${rawOrder.customer?.lastName || ""}`.trim() || "Talabat Customer",
        customerPhone: String(rawOrder.customer?.mobileNumber || ""),
        deliveryAddress: String(rawOrder.delivery?.address || "Talabat Delivery Address"),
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
    mapTalabatOrder
};
