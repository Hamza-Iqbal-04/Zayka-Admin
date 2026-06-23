"use strict";

const { logger } = require("firebase-functions");

/**
 * Fetch new orders from Snoonu API (stubbed / mock)
 */
async function fetchNewOrders(apiKey, apiSecret, storeId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[SnoonuClient] Fetching new orders for store ${storeId} (${environment})`);
    
    // Simulate API delay
    await new Promise((resolve) => setTimeout(resolve, 500));

    const now = new Date();
    const mockOrder = {
        id: `SNO-${Math.floor(100000 + Math.random() * 900000)}`,
        merchant_id: storeId,
        customer_info: {
            name: "Snoonu Customer",
            phone: "+97433334444"
        },
        delivery_location: {
            address_text: "Pearl Qatar, Tower 4, Doha, Qatar"
        },
        billing: {
            grand_total: 180.00
        },
        cart: {
            items: [
                {
                    item_name: "Mutton Biryani",
                    quantity: 2,
                    unit_price: 75.00
                },
                {
                    item_name: "Fresh Orange Juice",
                    quantity: 2,
                    unit_price: 15.00
                }
            ]
        },
        created_at: now.toISOString()
    };

    // Return mock order 60% of the time
    return Math.random() > 0.4 ? [mockOrder] : [];
}

/**
 * Accept a Snoonu order
 */
async function acceptOrder(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[SnoonuClient] Accept order ${orderId} for store ${storeId}`);
    return { success: true, message: "Order accepted in Snoonu" };
}

/**
 * Reject a Snoonu order
 */
async function rejectOrder(apiKey, apiSecret, storeId, orderId, reason, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[SnoonuClient] Reject order ${orderId} for store ${storeId}. Reason: ${reason}`);
    return { success: true, message: "Order rejected in Snoonu" };
}

/**
 * Mark a Snoonu order as ready for pickup
 */
async function markReady(apiKey, apiSecret, storeId, orderId, environment = "sandbox", baseUrlOverride = "") {
    logger.info(`[SnoonuClient] Order ${orderId} marked ready for store ${storeId}`);
    return { success: true, message: "Order marked ready in Snoonu" };
}

/**
 * Map Snoonu-specific fields to Zayka internal order schema
 */
function mapSnoonuOrder(rawOrder, branchStoreIds = {}) {
    const totalAmount = Number(rawOrder.billing?.grand_total || 0);
    const items = (rawOrder.cart?.items || []).map((item) => {
        const qty = Number(item.quantity || 1);
        const price = Number(item.unit_price || 0);
        return {
            name: String(item.item_name || "Unknown Item"),
            quantity: qty,
            price: price,
            total: qty * price
        };
    });

    // Resolve branch ID from storeId mapping
    let resolvedBranchIds = [];
    const storeId = String(rawOrder.merchant_id || "");
    if (storeId) {
        for (const [branchId, bStoreId] of Object.entries(branchStoreIds)) {
            if (String(bStoreId).trim() === storeId.trim()) {
                resolvedBranchIds.push(branchId);
                break;
            }
        }
    }

    return {
        externalOrderId: String(rawOrder.id),
        source: "snoonu",
        aggregatorSource: "snoonu",
        isAggregatorOrder: true,
        customerName: String(rawOrder.customer_info?.name || "Snoonu Customer"),
        customerPhone: String(rawOrder.customer_info?.phone || ""),
        deliveryAddress: String(rawOrder.delivery_location?.address_text || "Snoonu Delivery Address"),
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
    mapSnoonuOrder
};
