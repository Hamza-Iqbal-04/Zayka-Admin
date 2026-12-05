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
// ─────────────────────────────────────────────────────────────────────────────
// Price Bounds Validation & Retry Enqueue Helpers
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Validates channel prices against profit margins (cost floor),
 * maximum allowable ceiling, and currency-specific decimal precision.
 */
function validateChannelPrice(price, basePrice = 0, foodCost = 0, currency = "QAR") {
    const numPrice = Number(price);
    if (isNaN(numPrice) || numPrice <= 0) {
        throw new HttpsError("invalid-argument", `Channel price must be a positive number. Received: ${price}`);
    }

    // Decimal quantization: 3 decimals for KWD, BHD, OMR; 2 decimals for QAR, AED, SAR, USD, etc.
    const decimals = ["KWD", "BHD", "OMR"].includes(String(currency).toUpperCase()) ? 3 : 2;
    const factor = Math.pow(10, decimals);
    const quantizedPrice = Math.round(numPrice * factor) / factor;

    // Minimum Floor Check: Price cannot be lower than raw ingredient food cost
    if (foodCost > 0 && quantizedPrice < foodCost) {
        throw new HttpsError(
            "failed-precondition",
            `Margin Protection: Channel price (${quantizedPrice} ${currency}) cannot be lower than ingredient food cost (${foodCost} ${currency}).`
        );
    }

    // Maximum Ceiling Check: Cannot exceed +150% markup over base price (2.5x base) or absolute maximum of 9,999
    if (basePrice > 0 && quantizedPrice > basePrice * 2.5) {
        throw new HttpsError(
            "invalid-argument",
            `Aggregator Price Ceiling: Price (${quantizedPrice} ${currency}) cannot exceed 150% markup over base price (${basePrice} ${currency}).`
        );
    }
    if (quantizedPrice > 9999) {
        throw new HttpsError(
            "invalid-argument",
            `Aggregator Price Ceiling: Price (${quantizedPrice} ${currency}) exceeds the platform maximum allowable limit of 9,999 ${currency}.`
        );
    }

    return quantizedPrice;
}

/**
 * Enqueue a failed retryable update into the persistent retry queue collection.
 */
async function _enqueueSyncRetry({ aggregatorId, action, itemId, branchId, payload, reason, statusCode }) {
    try {
        await db.collection("aggregator_retry_queue").add({
            aggregatorId,
            action,
            itemId: itemId || null,
            branchId: branchId || "all",
            payload: payload || {},
            attempts: 1,
            maxAttempts: 5,
            status: "pending",
            lastError: reason || "Unknown error",
            statusCode: statusCode || null,
            createdAt: FieldValue.serverTimestamp(),
            nextRetryAt: new Date(Date.now() + 60000), // 1 minute initial backoff
        });
        logger.info(`[AggregatorRetryQueue] Enqueued ${action} retry for ${aggregatorId} (item: ${itemId})`);
    } catch (e) {
        logger.error(`[AggregatorRetryQueue] Failed to enqueue retry for ${aggregatorId}:`, e.message);
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. syncItemAvailability (Item 86 - Non-Blocking Parallel Broadcast)
// ─────────────────────────────────────────────────────────────────────────────

async function handleSyncItemAvailability(request) {
    const staff = await _assertStaffUser(request, "syncItemAvailability");
    const { itemId, branchId, isAvailable, channels, autoRestoreDaily, autoRestoreAt } = request.data || {};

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

    // 2. Update Firestore channelAvailability map & auto-restore metadata
    const existingAvail = itemData.channelAvailability || {};
    const updatedAvail = { ...existingAvail };
    targetChannels.forEach((ch) => {
        updatedAvail[ch] = avail;
    });

    const updatePayload = {
        channelAvailability: updatedAvail,
        isAvailable: updatedAvail.pos !== false || updatedAvail.web !== false,
        lastUpdated: FieldValue.serverTimestamp(),
        lastUpdatedBy: initiatedBy,
        ...(autoRestoreDaily !== undefined ? { autoRestoreDaily: Boolean(autoRestoreDaily) } : {}),
        ...(autoRestoreAt ? { autoRestoreAt: autoRestoreAt } : {}),
    };
    await itemRef.update(updatePayload);

    // 3. Concurrently broadcast to external aggregator APIs using Promise.allSettled
    const externalChannels = targetChannels.filter((ch) => ["talabat", "keeta", "snoonu"].includes(ch));

    const broadcastTasks = externalChannels.map(async (channel) => {
        try {
            if (channel === "talabat") {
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
                        await _writeSyncLog("talabat", "sync_item_86", branchId || "all", res, initiatedBy);
                        return { success: true, aggregator: "talabat", ...res };
                    }
                }
                return { success: false, aggregator: "talabat", configured: false, message: "Talabat credentials not active" };
            }

            if (channel === "keeta") {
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
                        await _writeSyncLog("keeta", "sync_item_86", branchId || "all", res, initiatedBy);
                        return { success: true, aggregator: "keeta", ...res };
                    }
                }
                return { success: false, aggregator: "keeta", configured: false, message: "Keeta credentials or Shop ID not active" };
            }

            if (channel === "snoonu") {
                const res = await syncSnoonuItemAvailability({
                    itemId: sku,
                    isAvailable: avail,
                });
                await _writeSyncLog("snoonu", "sync_item_86", branchId || "all", res, initiatedBy);
                return { success: true, aggregator: "snoonu", ...res };
            }

            return { success: false, aggregator: channel, error: "Unsupported channel" };
        } catch (err) {
            const errRes = {
                success: false,
                aggregator: channel,
                error: err.message || String(err),
                retryable: err.retryable || false,
                statusCode: err.statusCode || 500,
            };
            await _writeSyncLog(channel, "sync_item_86", branchId || "all", errRes, initiatedBy);

            // Resilient retry queue enqueue on 429 or 5xx
            if (errRes.retryable || errRes.statusCode === 429 || errRes.statusCode >= 500) {
                await _enqueueSyncRetry({
                    aggregatorId: channel,
                    action: "sync_item_86",
                    itemId,
                    branchId,
                    payload: { sku, isAvailable: avail },
                    reason: errRes.error,
                    statusCode: errRes.statusCode,
                });
            }
            return errRes;
        }
    });

    const settled = await Promise.allSettled(broadcastTasks);
    const results = settled.map((s) => (s.status === "fulfilled" ? s.value : { success: false, error: s.reason?.message }));

    return {
        success: results.some((r) => r.success),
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

// ─────────────────────────────────────────────────────────────────────────────
// 5. syncMenuItemToAggregators (Single Dish Price & Availability Push)
// ─────────────────────────────────────────────────────────────────────────────

async function handleSyncMenuItemToAggregators(request) {
    const staff = await _assertStaffUser(request, "syncMenuItemToAggregators");
    const { itemId, branchId, channelPrices, channelAvailability, aggregatorIds } = request.data || {};

    if (!itemId) {
        throw new HttpsError("invalid-argument", "itemId is required");
    }

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Fetch menu item
    const itemRef = db.collection("menu_items").doc(itemId);
    const itemSnap = await itemRef.get();
    if (!itemSnap.exists) {
        throw new HttpsError("not-found", `Menu item ${itemId} not found`);
    }
    const itemData = itemSnap.data() || {};
    const sku = itemData.sku || itemSnap.id;
    const basePrice = Number(itemData.price || 0);
    const foodCost = Number(itemData.cost || itemData.ingredientCost || 0);
    const currency = itemData.currency || "QAR";

    // 2. Validate and sanitize channel prices (Profit Protection & Floor/Ceiling Bounds Guard)
    const mergedPrices = { ...(itemData.channelPrices || {}) };
    if (channelPrices && typeof channelPrices === "object") {
        for (const [ch, p] of Object.entries(channelPrices)) {
            if (p !== null && p !== undefined && p !== "") {
                mergedPrices[ch] = validateChannelPrice(p, basePrice, foodCost, currency);
            }
        }
    }

    const mergedAvail = {
        ...(itemData.channelAvailability || {}),
        ...(channelAvailability || {}),
    };

    // Update Firestore if new prices or availability are passed
    if (channelPrices || channelAvailability) {
        await itemRef.set({
            channelPrices: mergedPrices,
            channelAvailability: mergedAvail,
            isAvailable: mergedAvail.pos !== false || mergedAvail.web !== false,
            lastUpdated: FieldValue.serverTimestamp(),
            lastUpdatedBy: initiatedBy,
        }, { merge: true });
    }

    const targetItem = {
        ...itemData,
        id: itemId,
        sku: sku,
        channelPrices: mergedPrices,
        channelAvailability: mergedAvail,
        isAvailable: mergedAvail.pos !== false || mergedAvail.web !== false,
    };

    const targetAggregators = Array.isArray(aggregatorIds) && aggregatorIds.length > 0
        ? aggregatorIds
        : ["talabat", "keeta", "snoonu"];

    // 3. Concurrently execute sync tasks with Promise.allSettled (Isolated Failure Blast Radius)
    const syncTasks = targetAggregators.map(async (aggId) => {
        try {
            if (aggId === "keeta") {
                const keetaSnap = await db.collection("aggregators").doc("keeta").get();
                if (keetaSnap.exists) {
                    let config = { id: "keeta", ...keetaSnap.data() };
                    config = await resolveCredentials(config);
                    const orderApi = config.orderApiConfig || {};
                    const shopId = (branchId && orderApi.branchStoreIds?.[branchId]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret && shopId) {
                        const res = await pushKeetaCatalog({
                            apiKey: orderApi.apiKey,
                            apiSecret: orderApi.apiSecret,
                            storeId: shopId,
                            menuItems: [targetItem],
                            categories: [],
                            branchId,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                        });
                        await _writeSyncLog("keeta", "sync_menu_item", branchId || "all", res, initiatedBy);
                        return { success: true, aggregator: "keeta", ...res };
                    } else {
                        return {
                            success: false,
                            aggregator: "keeta",
                            configured: false,
                            message: "Keeta API credentials or Shop ID not configured in settings",
                        };
                    }
                }
                return { success: false, aggregator: "keeta", configured: false, message: "Keeta configuration not found" };
            }

            if (aggId === "talabat") {
                const talabatSnap = await db.collection("aggregators").doc("talabat").get();
                if (talabatSnap.exists) {
                    let config = { id: "talabat", ...talabatSnap.data() };
                    config = await resolveCredentials(config);
                    const orderApi = config.orderApiConfig || {};
                    const vendorId = (branchId && orderApi.branchStoreIds?.[branchId]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret && vendorId) {
                        // 1. Sync live 86 availability
                        const isAvail = mergedAvail.talabat !== false;
                        await syncTalabatItemAvailability({
                            apiKey: orderApi.apiKey,
                            apiSecret: orderApi.apiSecret,
                            sku: sku,
                            isAvailable: isAvail,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                        });

                        // 2. Push updated dish catalog
                        const res = await pushTalabatCatalog({
                            apiKey: orderApi.apiKey,
                            apiSecret: orderApi.apiSecret,
                            chainId: orderApi.chainId,
                            vendorId: vendorId,
                            menuItems: [targetItem],
                            categories: [],
                            branchId,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                        });
                        await _writeSyncLog("talabat", "sync_menu_item", branchId || "all", res, initiatedBy);
                        return { success: true, aggregator: "talabat", ...res };
                    } else {
                        return {
                            success: false,
                            aggregator: "talabat",
                            configured: false,
                            message: "Talabat API credentials or Vendor ID not configured in settings",
                        };
                    }
                }
                return { success: false, aggregator: "talabat", configured: false, message: "Talabat configuration not found" };
            }

            if (aggId === "snoonu") {
                const snoonuSnap = await db.collection("aggregators").doc("snoonu").get();
                if (snoonuSnap.exists) {
                    let config = { id: "snoonu", ...snoonuSnap.data() };
                    config = await resolveCredentials(config);
                    const orderApi = config.orderApiConfig || {};
                    const merchantId = (branchId && orderApi.branchStoreIds?.[branchId]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && merchantId) {
                        const res = await pushSnoonuCatalog({
                            apiKey: orderApi.apiKey,
                            storeId: merchantId,
                            menuItems: [targetItem],
                            categories: [],
                            branchId,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                        });
                        await _writeSyncLog("snoonu", "sync_menu_item", branchId || "all", res, initiatedBy);
                        return { success: true, aggregator: "snoonu", ...res };
                    } else {
                        return {
                            success: true,
                            aggregator: "snoonu",
                            configured: false,
                            manualActionRequired: true,
                            message: "Snoonu direct API credentials not yet configured in settings. Saved in database for POS & Web.",
                        };
                    }
                }
                return { success: false, aggregator: "snoonu", configured: false, message: "Snoonu configuration not found" };
            }

            return { success: false, aggregator: aggId, error: "Unsupported aggregator" };
        } catch (err) {
            const errRes = {
                success: false,
                aggregator: aggId,
                error: err.message || String(err),
                retryable: err.retryable || false,
                statusCode: err.statusCode || 500,
            };
            await _writeSyncLog(aggId, "sync_menu_item", branchId || "all", errRes, initiatedBy);

            // Resilient retry queue enqueue on 429 or 5xx
            if (errRes.retryable || errRes.statusCode === 429 || errRes.statusCode >= 500) {
                await _enqueueSyncRetry({
                    aggregatorId: aggId,
                    action: "sync_menu_item",
                    itemId,
                    branchId,
                    payload: targetItem,
                    reason: errRes.error,
                    statusCode: errRes.statusCode,
                });
            }
            return errRes;
        }
    });

    const settled = await Promise.allSettled(syncTasks);
    const results = settled.map((s) => (s.status === "fulfilled" ? s.value : { success: false, error: s.reason?.message }));

    return {
        success: results.some((r) => r.success),
        itemId,
        results,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// 6. Automated Real-Time Kitchen Throttling (Anti-Meltdown Engine)
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Pure decision engine: evaluates active KDS ticket load against thresholds.
 */
function evaluateKitchenThrottlingDecision({
    activeCount = 0,
    isCurrentlyThrottled = false,
    maxThreshold = 25,
    recoveryThreshold = 12,
    prepBufferMinutes = 15,
}) {
    const count = Number(activeCount) || 0;
    const maxLimit = Number(maxThreshold) || 25;
    const recLimit = Number(recoveryThreshold) || 12;
    const buffer = Number(prepBufferMinutes) || 15;

    if (count >= maxLimit && !isCurrentlyThrottled) {
        return {
            shouldThrottle: true,
            action: "activate_busy_mode",
            prep_time_buffer: buffer,
            reason: `High kitchen ticket load (${count} active tickets >= threshold ${maxLimit})`,
        };
    }
    if (count <= recLimit && isCurrentlyThrottled) {
        return {
            shouldThrottle: false,
            action: "restore_normal_mode",
            prep_time_buffer: 0,
            reason: `Kitchen load recovered (${count} active tickets <= threshold ${recLimit})`,
        };
    }
    return {
        shouldThrottle: Boolean(isCurrentlyThrottled),
        action: "no_change",
        prep_time_buffer: isCurrentlyThrottled ? buffer : 0,
        reason: isCurrentlyThrottled
            ? `Active tickets (${count}) still elevated above recovery threshold (${recLimit})`
            : `Active tickets (${count}) within normal kitchen capacity (< ${maxLimit})`,
    };
}

/**
 * Callable/Internal handler: evaluates branch KDS load and triggers aggregator prep buffers.
 */
async function handleEvaluateKitchenThrottling(request) {
    const {
        branchId,
        activeTicketCount,
        maxThreshold = 25,
        recoveryThreshold = 12,
        prepBufferMinutes = 15,
    } = request.data || {};

    if (!branchId) {
        throw new HttpsError("invalid-argument", "branchId is required");
    }

    // 1. Fetch branch state
    const branchRef = db.collection("Branch").doc(branchId);
    const branchSnap = await branchRef.get();
    const branchData = branchSnap.exists ? branchSnap.data() || {} : {};
    const isCurrentlyThrottled = branchData.autoThrottled === true;

    // 2. Resolve active tickets count if not provided
    let count = typeof activeTicketCount === "number" ? activeTicketCount : null;
    if (count === null) {
        try {
            const openOrdersSnap = await db.collection("orders")
                .where("branchIds", "array-contains", branchId)
                .where("status", "in", ["pending", "preparing"])
                .get();
            count = openOrdersSnap.size;
        } catch (e) {
            logger.warn(`[KitchenThrottling] Order query fallback error: ${e.message}`);
            count = 0;
        }
    }

    // 3. Evaluate decision
    const decision = evaluateKitchenThrottlingDecision({
        activeCount: count,
        isCurrentlyThrottled,
        maxThreshold,
        recoveryThreshold,
        prepBufferMinutes,
    });

    if (decision.action === "no_change") {
        return {
            branchId,
            activeCount: count,
            decision,
            updated: false,
        };
    }

    const newThrottled = decision.shouldThrottle;
    const targetStatus = newThrottled ? "busy" : "normal";

    // 4. Update branch status in Firestore
    await branchRef.set({
        autoThrottled: newThrottled,
        aggregatorStoreStatus: targetStatus,
        activeKdsTicketCount: count,
        autoThrottledAt: newThrottled ? FieldValue.serverTimestamp() : null,
        autoThrottleRecoveredAt: !newThrottled ? FieldValue.serverTimestamp() : null,
        autoThrottleReason: decision.reason,
    }, { merge: true });

    // 5. Update connected aggregators (Talabat, Keeta)
    const snapshot = await db.collection("aggregators").get();
    const allConfigs = [];
    for (const doc of snapshot.docs) {
        let config = { id: doc.id, ...doc.data() };
        config = await resolveCredentials(config);
        allConfigs.push(config);
    }

    const syncTasks = allConfigs.map(async (config) => {
        const orderApi = config.orderApiConfig || {};
        if (!orderApi.enabled && !config.isActive) return null;
        const vendorId = orderApi.branchStoreIds?.[branchId] || orderApi.storeId;
        if (!vendorId) return null;

        try {
            if (config.id === "talabat" && orderApi.apiKey && orderApi.apiSecret) {
                return await updateTalabatStoreStatus({
                    apiKey: orderApi.apiKey,
                    apiSecret: orderApi.apiSecret,
                    chainId: orderApi.chainId,
                    vendorId,
                    status: targetStatus,
                    durationMinutes: decision.prep_time_buffer,
                    reason: decision.reason,
                    environment: orderApi.environment || "sandbox",
                    baseUrlOverride: orderApi.baseUrl || "",
                });
            }
            if (config.id === "keeta" && orderApi.apiKey && orderApi.apiSecret) {
                return await updateKeetaStoreStatus({
                    apiKey: orderApi.apiKey,
                    apiSecret: orderApi.apiSecret,
                    storeId: vendorId,
                    status: targetStatus,
                    durationMinutes: decision.prep_time_buffer,
                    reason: decision.reason,
                    environment: orderApi.environment || "sandbox",
                    baseUrlOverride: orderApi.baseUrl || "",
                });
            }
            return null;
        } catch (err) {
            logger.error(`[KitchenThrottling] Error syncing ${config.id} status: ${err.message}`);
            return { aggregator: config.id, success: false, error: err.message };
        }
    });

    const settled = await Promise.allSettled(syncTasks);
    const syncResults = settled.map((s) => s.status === "fulfilled" ? s.value : { success: false, error: s.reason?.message }).filter(Boolean);

    await _writeSyncLog("kitchen_throttling", decision.action, branchId, syncResults, "automated_kds_monitor");

    return {
        branchId,
        activeCount: count,
        decision,
        updated: true,
        syncResults,
    };
}

module.exports = {
    handleUpdateAggregatorStoreStatus,
    handleSyncItemAvailability,
    handlePushMenuCatalogToAggregators,
    handlePushCouponToAggregator,
    handleSyncMenuItemToAggregators,
    evaluateKitchenThrottlingDecision,
    handleEvaluateKitchenThrottling,
    _writeSyncLog,
    _enqueueSyncRetry,
    validateChannelPrice,
};
