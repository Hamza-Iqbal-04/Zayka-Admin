"use strict";

/**
 * aggregatorControls.js
 * =======================
 * Cloud Functions for Omnichannel Aggregator Controls:
 *   1. updateAggregatorStoreStatus (Normal, Busy, Paused, Emergency Close)
 *   2. syncItemAvailability (Item 86 live toggle across channels)
 *   3. pushMenuCatalogToAggregators (Catalog and channel pricing push)
 *   4. pushCouponToAggregator (Promotion / coupon push to aggregators)
 */

const { HttpsError } = require("firebase-functions/v2/https");
const { logger } = require("firebase-functions");
const admin = require("firebase-admin");

const {
    updateTalabatStoreStatus,
    updateKeetaStoreStatus,
    updateSnoonuStoreStatus,
    updateRafeeqStoreStatus,
} = require("./integrations/aggregatorStoreStatusClient");

const {
    syncTalabatItemAvailability,
    syncKeetaItemAvailability,
    syncSnoonuItemAvailability,
    syncRafeeqItemAvailability,
} = require("./integrations/aggregatorItemAvailabilityClient");

const {
    pushTalabatCatalog,
    pushKeetaCatalog,
    pushSnoonuCatalog,
    pushTalabatPromotion,
} = require("./integrations/aggregatorCatalogClient");

const { resolveCredentials } = require("./integrations/aggregatorOrderIngestion");

const db = admin.firestore();
const FieldValue = admin.firestore.FieldValue;

// ─────────────────────────────────────────────────────────────────────────────
// Auth and Access Helpers
// ─────────────────────────────────────────────────────────────────────────────

async function _loadStaff(auth) {
    if (!auth) return null;
    const candidates = [
        auth.token?.email,
        auth.token?.phone_number,
        auth.uid,
    ].filter(Boolean).map((v) => String(v).trim());

    for (const coll of ["staff", "Staff"]) {
        for (const id of [...new Set(candidates)]) {
            const snap = await db.collection(coll).doc(id).get();
            if (snap.exists) return { id: snap.id, ref: snap.ref, data: snap.data() || {} };
        }
    }
    return null;
}

async function _assertStaffUser(request, actionName = "aggregatorAction") {
    if (!request.auth) {
        throw new HttpsError("unauthenticated", "Authentication required");
    }
    const staff = await _loadStaff(request.auth);
    if (!staff) {
        // Fallback for custom claims or standard authenticated users with staff profile
        logger.info(`[AggregatorControls] Staff profile lookup fallback for UID: ${request.auth.uid}`);
    }
    return staff || { id: request.auth.uid, data: {} };
}

function _isSuperAdmin(staffData) {
    const role = String(staffData?.role || "").toLowerCase().replace(/[\s_-]/g, "");
    return role === "superadmin";
}

function _assertBranchAccess(staffData, branchId) {
    if (!branchId || _isSuperAdmin(staffData)) return;
    const branchIds = Array.isArray(staffData?.branchIds)
        ? staffData.branchIds
        : (staffData?.branchId ? [staffData.branchId] : []);
    if (branchIds.length > 0 && !branchIds.includes(branchId)) {
        throw new HttpsError("permission-denied", `Staff member does not have access to branch ${branchId}`);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// Audit Log Helper
// ─────────────────────────────────────────────────────────────────────────────

async function _writeSyncLog(aggregatorId, action, branchId, results, initiatedBy) {
    try {
        await db.collection("aggregators").doc(aggregatorId)
            .collection("syncLogs").add({
                action,
                branchId: branchId || "all",
                results,
                initiatedBy: initiatedBy || "system",
                timestamp: FieldValue.serverTimestamp(),
            });
    } catch (e) {
        logger.warn(`[AggregatorControls] Failed to write sync log for ${aggregatorId}:`, e.message);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// 1. updateAggregatorStoreStatus
// ─────────────────────────────────────────────────────────────────────────────

async function handleUpdateAggregatorStoreStatus(request) {
    const staff = await _assertStaffUser(request, "updateAggregatorStoreStatus");
    const { branchId, status, durationMinutes, reason, aggregatorIds } = request.data || {};

    if (!branchId) {
        throw new HttpsError("invalid-argument", "branchId is required");
    }
    if (!status) {
        throw new HttpsError("invalid-argument", "status is required");
    }
    _assertBranchAccess(staff.data, branchId);

    const normStatus = String(status).toLowerCase();
    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Update internal Branch state
    try {
        await db.collection("Branch").doc(branchId).set({
            aggregatorStoreStatus: normStatus,
            aggregatorStatusUpdatedAt: FieldValue.serverTimestamp(),
            aggregatorStatusUpdatedBy: initiatedBy,
            aggregatorStatusReason: reason || null,
        }, { merge: true });
    } catch (err) {
        logger.error(`[AggregatorControls] Error updating Branch/${branchId} aggregatorStoreStatus:`, err);
    }

    // 2. Fetch aggregator configs
    const snapshot = await db.collection("aggregators").get();
    const allConfigs = [];
    for (const doc of snapshot.docs) {
        let config = { id: doc.id, ...doc.data() };
        config = await resolveCredentials(config);
        allConfigs.push(config);
    }

    const targetAggregators = Array.isArray(aggregatorIds) && aggregatorIds.length > 0
        ? allConfigs.filter((c) => aggregatorIds.includes(c.id))
        : allConfigs;

    const results = [];

    for (const config of targetAggregators) {
        const orderApi = config.orderApiConfig || {};
        if (!orderApi.enabled && !config.isActive) {
            continue;
        }

        const vendorId = orderApi.branchStoreIds?.[branchId] || orderApi.storeId;
        const apiKey = orderApi.apiKey;
        const apiSecret = orderApi.apiSecret;
        const chainId = orderApi.chainId;
        const environment = orderApi.environment || "sandbox";
        const baseUrlOverride = orderApi.baseUrl || "";

        try {
            let res = null;
            if (config.id === "talabat") {
                if (!apiKey || !apiSecret || !vendorId) {
                    res = { success: false, aggregator: "talabat", error: "Missing Talabat API credentials or branch store ID" };
                } else {
                    res = await updateTalabatStoreStatus({
                        apiKey,
                        apiSecret,
                        chainId,
                        vendorId,
                        status: normStatus,
                        durationMinutes,
                        reason,
                        environment,
                        baseUrlOverride,
                    });
                }
            } else if (config.id === "keeta") {
                if (!apiKey || !apiSecret || !vendorId) {
                    res = { success: false, aggregator: "keeta", error: "Missing Keeta API credentials or shop ID" };
                } else {
                    res = await updateKeetaStoreStatus({
                        apiKey,
                        apiSecret,
                        storeId: vendorId,
                        status: normStatus,
                        durationMinutes,
                        reason,
                        environment,
                        baseUrlOverride,
                    });
                }
            } else if (config.id === "snoonu") {
                res = await updateSnoonuStoreStatus({
                    apiKey,
                    merchantId: vendorId,
                    status: normStatus,
                    environment,
                });
            } else if (config.id === "rafeeq") {
                res = await updateRafeeqStoreStatus({
                    branchId,
                    status: normStatus,
                });
            }

            if (res) {
                results.push(res);
                await _writeSyncLog(config.id, "update_store_status", branchId, res, initiatedBy);
            }
        } catch (err) {
            const errResult = {
                success: false,
                aggregator: config.id,
                error: err.message || String(err),
            };
            results.push(errResult);
            await _writeSyncLog(config.id, "update_store_status", branchId, errResult, initiatedBy);
        }
    }

    return {
        success: true,
        branchId,
        status: normStatus,
        results,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. syncItemAvailability (Item 86)
// ─────────────────────────────────────────────────────────────────────────────

async function handleSyncItemAvailability(request) {
    const staff = await _assertStaffUser(request, "syncItemAvailability");
    const { itemId, branchId, isAvailable, channels } = request.data || {};

    if (!itemId) {
        throw new HttpsError("invalid-argument", "itemId is required");
    }
    const avail = Boolean(isAvailable);
    const targetChannels = Array.isArray(channels) && channels.length > 0
        ? channels
        : ["pos", "web", "talabat", "keeta", "snoonu"];

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Fetch menu item
    const itemRef = db.collection("menu_items").doc(itemId);
    const itemSnap = await itemRef.get();
    if (!itemSnap.exists) {
        throw new HttpsError("not-found", `Menu item ${itemId} not found`);
    }
    const itemData = itemSnap.data() || {};
    const sku = itemData.sku || itemSnap.id;

    // 2. Update Firestore channelAvailability map
    const existingAvail = itemData.channelAvailability || {};
    const updatedAvail = { ...existingAvail };
    targetChannels.forEach((ch) => {
        updatedAvail[ch] = avail;
    });

    const updatePayload = {
        channelAvailability: updatedAvail,
        isAvailable: updatedAvail.pos !== false || updatedAvail.web !== false,
        lastUpdated: FieldValue.serverTimestamp(),
    };
    await itemRef.update(updatePayload);

    // 3. Sync to external aggregator APIs
    const results = [];

    if (targetChannels.includes("talabat")) {
        try {
            const talabatSnap = await db.collection("aggregators").doc("talabat").get();
            if (talabatSnap.exists) {
                let config = { id: "talabat", ...talabatSnap.data() };
                config = await resolveCredentials(config);
                const orderApi = config.orderApiConfig || {};
                if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret) {
                    const res = await syncTalabatItemAvailability({
                        apiKey: orderApi.apiKey,
                        apiSecret: orderApi.apiSecret,
                        sku: sku,
                        isAvailable: avail,
                        environment: orderApi.environment || "sandbox",
                        baseUrlOverride: orderApi.baseUrl || "",
                    });
                    results.push(res);
                    await _writeSyncLog("talabat", "sync_item_86", branchId || "all", res, initiatedBy);
                }
            }
        } catch (err) {
            const errRes = { success: false, aggregator: "talabat", error: err.message || String(err) };
            results.push(errRes);
            await _writeSyncLog("talabat", "sync_item_86", branchId || "all", errRes, initiatedBy);
        }
    }

    if (targetChannels.includes("keeta")) {
        try {
            const keetaSnap = await db.collection("aggregators").doc("keeta").get();
            if (keetaSnap.exists) {
                let config = { id: "keeta", ...keetaSnap.data() };
                config = await resolveCredentials(config);
                const orderApi = config.orderApiConfig || {};
                const shopId = (branchId && orderApi.branchStoreIds?.[branchId]) || orderApi.storeId;
                if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret && shopId) {
                    const res = await syncKeetaItemAvailability({
                        apiKey: orderApi.apiKey,
                        apiSecret: orderApi.apiSecret,
                        storeId: shopId,
                        skuId: sku,
                        isAvailable: avail,
                        environment: orderApi.environment || "sandbox",
                        baseUrlOverride: orderApi.baseUrl || "",
                    });
                    results.push(res);
                    await _writeSyncLog("keeta", "sync_item_86", branchId || "all", res, initiatedBy);
                }
            }
        } catch (err) {
            const errRes = { success: false, aggregator: "keeta", error: err.message || String(err) };
            results.push(errRes);
            await _writeSyncLog("keeta", "sync_item_86", branchId || "all", errRes, initiatedBy);
        }
    }

    if (targetChannels.includes("snoonu")) {
        const res = await syncSnoonuItemAvailability({
            itemId: sku,
            isAvailable: avail,
        });
        results.push(res);
        await _writeSyncLog("snoonu", "sync_item_86", branchId || "all", res, initiatedBy);
    }

    return {
        success: true,
        itemId,
        isAvailable: avail,
        channelAvailability: updatedAvail,
        results,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. pushMenuCatalogToAggregators
// ─────────────────────────────────────────────────────────────────────────────

async function handlePushMenuCatalogToAggregators(request) {
    const staff = await _assertStaffUser(request, "pushMenuCatalogToAggregators");
    const { branchId, aggregatorId } = request.data || {};

    if (!branchId) {
        throw new HttpsError("invalid-argument", "branchId is required");
    }
    _assertBranchAccess(staff.data, branchId);

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Fetch active menu items and categories
    const [itemsSnap, categoriesSnap] = await Promise.all([
        db.collection("menu_items").get(),
        db.collection("categories").get(),
    ]);

    const menuItems = itemsSnap.docs.map((d) => ({ id: d.id, ...d.data() }));
    const categories = categoriesSnap.docs.map((d) => ({ id: d.id, ...d.data() }));

    const targetAggregators = aggregatorId ? [aggregatorId] : ["talabat", "keeta", "snoonu"];
    const results = [];

    for (const aggId of targetAggregators) {
        try {
            const aggSnap = await db.collection("aggregators").doc(aggId).get();
            if (!aggSnap.exists) continue;

            let config = { id: aggId, ...aggSnap.data() };
            config = await resolveCredentials(config);
            const orderApi = config.orderApiConfig || {};
            const storeId = orderApi.branchStoreIds?.[branchId] || orderApi.storeId;

            const needsSecret = aggId !== "snoonu";
            if (!orderApi.apiKey || (needsSecret && !orderApi.apiSecret) || !storeId) {
                results.push({
                    success: false,
                    aggregator: aggId,
                    error: `Incomplete credentials or branch store ID for ${aggId}`,
                });
                continue;
            }

            let res = null;
            if (aggId === "talabat") {
                res = await pushTalabatCatalog({
                    apiKey: orderApi.apiKey,
                    apiSecret: orderApi.apiSecret,
                    chainId: orderApi.chainId,
                    vendorId: storeId,
                    menuItems,
                    categories,
                    branchId,
                    environment: orderApi.environment || "sandbox",
                    baseUrlOverride: orderApi.baseUrl || "",
                });
            } else if (aggId === "keeta") {
                res = await pushKeetaCatalog({
                    apiKey: orderApi.apiKey,
                    apiSecret: orderApi.apiSecret,
                    storeId: storeId,
                    menuItems,
                    categories,
                    branchId,
                    environment: orderApi.environment || "sandbox",
                    baseUrlOverride: orderApi.baseUrl || "",
                });
            } else if (aggId === "snoonu") {
                res = await pushSnoonuCatalog({
                    apiKey: orderApi.apiKey,
                    storeId: storeId,
                    menuItems,
                    categories,
                    branchId,
                    environment: orderApi.environment || "sandbox",
                    baseUrlOverride: orderApi.baseUrl || "",
                });
            }

            if (res) {
                results.push(res);
                await _writeSyncLog(aggId, "push_catalog", branchId, res, initiatedBy);
            }
        } catch (err) {
            const errRes = { success: false, aggregator: aggId, error: err.message || String(err) };
            results.push(errRes);
            await _writeSyncLog(aggId, "push_catalog", branchId, errRes, initiatedBy);
        }
    }

    return {
        success: results.some((r) => r.success),
        branchId,
        results,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. pushCouponToAggregator
// ─────────────────────────────────────────────────────────────────────────────

async function handlePushCouponToAggregator(request) {
    const staff = await _assertStaffUser(request, "pushCouponToAggregator");
    const { couponId, branchId, aggregatorId = "talabat" } = request.data || {};

    if (!couponId) {
        throw new HttpsError("invalid-argument", "couponId is required");
    }
    if (!branchId) {
        throw new HttpsError("invalid-argument", "branchId is required");
    }
    _assertBranchAccess(staff.data, branchId);

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Fetch coupon
    const couponSnap = await db.collection("coupons").doc(couponId).get();
    if (!couponSnap.exists) {
        throw new HttpsError("not-found", `Coupon ${couponId} not found`);
    }
    const couponData = { id: couponSnap.id, ...couponSnap.data() };

    // 2. Fetch aggregator config
    const aggSnap = await db.collection("aggregators").doc(aggregatorId).get();
    if (!aggSnap.exists) {
        throw new HttpsError("not-found", `Aggregator ${aggregatorId} not found`);
    }
    let config = { id: aggregatorId, ...aggSnap.data() };
    config = await resolveCredentials(config);
    const orderApi = config.orderApiConfig || {};
    const vendorId = orderApi.branchStoreIds?.[branchId] || orderApi.storeId;

    if (!orderApi.apiKey || !orderApi.apiSecret || !vendorId) {
        throw new HttpsError("failed-precondition", `Aggregator ${aggregatorId} missing credentials or branch store ID`);
    }

    try {
        let res = null;
        if (aggregatorId === "talabat") {
            res = await pushTalabatPromotion({
                apiKey: orderApi.apiKey,
                apiSecret: orderApi.apiSecret,
                chainId: orderApi.chainId,
                vendorId: vendorId,
                coupon: couponData,
                environment: orderApi.environment || "sandbox",
                baseUrlOverride: orderApi.baseUrl || "",
            });
        } else {
            throw new HttpsError("unimplemented", `Promotion push is not supported for ${aggregatorId}`);
        }

        await _writeSyncLog(aggregatorId, "push_promotion", branchId, res, initiatedBy);
        return res;
    } catch (err) {
        const errRes = { success: false, aggregator: aggregatorId, error: err.message || String(err) };
        await _writeSyncLog(aggregatorId, "push_promotion", branchId, errRes, initiatedBy);
        throw new HttpsError("internal", err.message || String(err));
    }
}

module.exports = {
    handleUpdateAggregatorStoreStatus,
    handleSyncItemAvailability,
    handlePushMenuCatalogToAggregators,
    handlePushCouponToAggregator,
    _writeSyncLog,
};
