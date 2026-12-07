const { HttpsError } = require("firebase-functions/v2/https");

/**
 * Delivery Ownership Mutual-Exclusion Lock
 * 
 * Provides a single canonical source of truth for delivery assignment.
 * Throws an error if the order is already assigned, preventing race conditions
 * between internal drivers, external aggregators, and manual assignments.
 */
function assertDeliveryOwnershipLock(orderData, errorFactory = (msg) => new HttpsError("failed-precondition", msg)) {
    if (!orderData) {
        throw errorFactory("Order data is missing.");
    }

    const cleanString = (val) => (typeof val === 'string' ? val.trim().toLowerCase() : '');

    const status = cleanString(orderData.status || orderData.orderStatus);
    const terminalStatuses = ['delivered', 'completed', 'cancelled', 'refunded', 'failed'];
    
    if (terminalStatuses.includes(status)) {
        throw errorFactory("Order is already completed or cancelled.");
    }
    
    // Check Internal Rider
    if (orderData.riderId) {
        throw errorFactory("Order is already assigned to an internal rider.");
    }
    
    // Check External Delivery
    const extDel = orderData.externalDelivery || {};
    const existingExternalId = cleanString(extDel.externalOrderId || orderData.rafeeqOrderId);
    if (existingExternalId) {
        throw errorFactory("Order is already assigned to an external delivery provider.");
    }
    
    // Check Requesting State (allow stale >10m lock recovery)
    const extStatus = cleanString(extDel.status || orderData.rafeeqStatus);
    if (extStatus === "requesting") {
        const requestedAt = extDel.requestedAt;
        if (requestedAt) {
            const reqMs = typeof requestedAt.toMillis === "function" ? requestedAt.toMillis() : Number(requestedAt);
            if (Number.isFinite(reqMs) && (Date.now() - reqMs) / 60000 > 10) {
                return { isStaleSenditLock: false, isStaleRafeeqLock: true };
            }
        }
        throw errorFactory("External delivery is currently being requested.");
    }
    
    // Check Sendit Active Dispatch
    if (orderData.senditDispatching === true && !orderData.riderId) {
        const startedAt = orderData.senditStartedAt;
        if (startedAt) {
            const ageMinutes = (Date.now() - (startedAt.toMillis ? startedAt.toMillis() : startedAt)) / 60000;
            // 15 minute safeguard: If Sendit is completely dead, inform caller to clear the stale lock
            if (ageMinutes > 15) {
                return { isStaleSenditLock: true };
            }
        }
        throw errorFactory("Order is actively being processed by Sendit Last Mile. Cancel or wait for it to fail before assigning manually.");
    }

    return { isStaleSenditLock: false };
}

module.exports = {
    assertDeliveryOwnershipLock
};
