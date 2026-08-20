const { onDocumentCreated } = require("firebase-functions/v2/firestore");
const { getFirestore } = require("firebase-admin/firestore");
const { logger } = require("firebase-functions");

const db = getFirestore();
const FIRESTORE_TRIGGER_REGION = process.env.FIRESTORE_REGION || 'me-central1';

exports.snapshotOrderCosts = onDocumentCreated({
    document: "Orders/{orderId}",
    region: FIRESTORE_TRIGGER_REGION,
}, async (event) => {
    const snap = event.data;
    if (!snap) return;

    const data = snap.data();
    if (!data) return;

    const rawItems = data.items || data.orderItems || data.cartItems;
    if (!Array.isArray(rawItems) || rawItems.length === 0) return;

    // Check if any item is missing dishCost
    let needsUpdate = false;
    const uniqueMenuItemIds = new Set();

    for (const item of rawItems) {
        if (!item || typeof item !== 'object') continue;
        
        // If dishCost is already explicitly set (even to 0), we trust the POS/client.
        if (item.dishCost === undefined || item.dishCost === null) {
            needsUpdate = true;
            const menuItemId = (item.menuItemId || item.itemId || item.productId || item.id || '').toString().trim();
            if (menuItemId) {
                uniqueMenuItemIds.add(menuItemId);
            }
        }
    }

    if (!needsUpdate) return;

    const menuCostCache = {};
    if (uniqueMenuItemIds.size > 0) {
        try {
            const menuItemIdsArray = Array.from(uniqueMenuItemIds);
            // Firestore 'in' queries are limited to 30 items
            for (let i = 0; i < menuItemIdsArray.length; i += 30) {
                const chunk = menuItemIdsArray.slice(i, i + 30);
                const querySnap = await db.collection('menu_items')
                    .where('__name__', 'in', chunk)
                    .get();
                
                querySnap.docs.forEach(doc => {
                    const docData = doc.data();
                    let cost = 0.0;
                    if (docData.dishCost !== undefined && docData.dishCost !== null) {
                        cost = docData.dishCost;
                    } else if (docData.recipeCost !== undefined && docData.recipeCost !== null) {
                        cost = docData.recipeCost;
                    } else if (docData.costOfDish !== undefined && docData.costOfDish !== null) {
                        cost = docData.costOfDish;
                    }
                    menuCostCache[doc.id] = Number(cost) || 0.0;
                });
            }
        } catch (error) {
            logger.error(`[snapshotOrderCosts] Error fetching menu_items:`, error);
        }
    }

    const updatedItems = rawItems.map(rawItem => {
        if (!rawItem || typeof rawItem !== 'object') return rawItem;
        const item = { ...rawItem };
        
        if (item.dishCost === undefined || item.dishCost === null) {
            const menuItemId = (item.menuItemId || item.itemId || item.productId || item.id || '').toString().trim();
            item.dishCost = menuCostCache[menuItemId] || 0.0;
        }
        
        return item;
    });

    // Determine which field to update
    const updatePayload = {};
    if (data.items) updatePayload.items = updatedItems;
    else if (data.orderItems) updatePayload.orderItems = updatedItems;
    else if (data.cartItems) updatePayload.cartItems = updatedItems;

    try {
        await snap.ref.update(updatePayload);
        logger.info(`[snapshotOrderCosts] Snapshot successful for order ${event.params.orderId}`);
    } catch (error) {
        logger.error(`[snapshotOrderCosts] Failed to update order ${event.params.orderId}:`, error);
    }
});
