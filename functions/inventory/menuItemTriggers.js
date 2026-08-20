const { onDocumentUpdated } = require("firebase-functions/v2/firestore");
const { getFirestore } = require("firebase-admin/firestore");
const { logger } = require("firebase-functions");

const db = getFirestore();
const FIRESTORE_TRIGGER_REGION = process.env.FIRESTORE_REGION || 'me-central1';

/**
 * Syncs denormalized linkedMenuItemName on recipes when a menu item is renamed.
 */
exports.onMenuItemNameUpdated = onDocumentUpdated({
    document: "menu_items/{menuItemId}",
    region: FIRESTORE_TRIGGER_REGION,
}, async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!before || !after) return;

    const oldName = (before.name || "").toString().trim();
    const newName = (after.name || "").toString().trim();

    if (!newName || oldName === newName) return;

    const menuItemId = event.params.menuItemId;
    logger.info(`[onMenuItemNameUpdated] Syncing menu item name change for ID ${menuItemId}: "${oldName}" -> "${newName}"`);

    try {
        const snap = await db.collection("recipes")
            .where("linkedMenuItemId", "==", menuItemId)
            .where("isActive", "==", true)
            .get();

        if (snap.empty) {
            logger.info(`[onMenuItemNameUpdated] No active recipes linked to menu item ${menuItemId}`);
            return;
        }

        const batch = db.batch();
        snap.docs.forEach((doc) => {
            batch.update(doc.ref, {
                linkedMenuItemName: newName,
                updatedAt: new Date(),
            });
        });

        await batch.commit();
        logger.info(`[onMenuItemNameUpdated] Successfully updated ${snap.docs.length} recipe(s) with new menu item name "${newName}"`);
    } catch (err) {
        logger.error(`[onMenuItemNameUpdated] Error updating recipe linkedMenuItemName:`, err);
    }
});
