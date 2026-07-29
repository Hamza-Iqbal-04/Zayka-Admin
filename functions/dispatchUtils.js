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
    
    // Check Requesting State
    const extStatus = cleanString(extDel.status || orderData.rafeeqStatus);
    if (extStatus === "requesting") {
        throw errorFactory("External delivery is currently being requested.");
    }
}

module.exports = {
    assertDeliveryOwnershipLock
};
