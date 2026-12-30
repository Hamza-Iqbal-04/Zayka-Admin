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
const { resolveStoreIdForBranch } = require("./integrations/baseAggregatorClient");
const { lookupCallableStaffData } = require("./staffLookup");
const { isActiveStaff, hasAssignedBranchAccess } = require("./posRoleAccess");
const {
    PROMOTION_PERMISSION_KEYS,
    normalizeCouponDoc,
    evaluateCouponEligibility,
} = require("./promotionsBackend");

const db = admin.firestore();
const FieldValue = admin.firestore.FieldValue;

// ─────────────────────────────────────────────────────────────────────────────
// Auth and Access Helpers
// ─────────────────────────────────────────────────────────────────────────────

async function _loadStaff(auth) {
    return lookupCallableStaffData(db, auth);
}

async function _assertStaffUser(request, actionName = "aggregatorAction") {
    if (request?._isInternalWorker === true) {
        return {
            id: request.auth?.uid || "system_worker",
            data: { role: "super_admin", branchIds: ["*"], email: request.auth?.token?.email || "system@zayka.internal" },
        };
    }
    if (!request?.auth) {
        throw new HttpsError("unauthenticated", "Authentication required");
    }
    const staff = await _loadStaff(request.auth);
    if (!staff || staff.data?.isActive === false || String(staff.data?.status || "active").toLowerCase() === "inactive") {
        throw new HttpsError("permission-denied", `Active staff profile is required for ${actionName}`);
    }
    return staff;
}

function _isSuperAdmin(staffData) {
    const role = String(staffData?.role || "").toLowerCase().replace(/[\s_-]/g, "");
    return ["superadmin", "devadmin", "developer", "developeradmin", "master", "owner", "admin"].includes(role);
}

function _canManagePromotions(staffData) {
    if (!isActiveStaff(staffData)) return false;
    const role = String(staffData?.role || staffData?.roleNormalized || staffData?.staffType || "")
        .toLowerCase()
        .replace(/[\s_-]/g, "");
    if ([
        "superadmin", "devadmin", "developer", "developeradmin", "master", "owner", "admin",
        "branchadmin", "branchmanager", "manager",
    ].includes(role)) {
        return true;
    }
    const rawPerms = staffData?.permissions;
    const perms = rawPerms && typeof rawPerms === "object"
        ? (rawPerms.permissions && typeof rawPerms.permissions === "object" ? rawPerms.permissions : rawPerms)
        : {};
    return PROMOTION_PERMISSION_KEYS.some((key) => perms[key] === true);
}

function _canManageMenu(staffData) {
    if (!isActiveStaff(staffData)) return false;
    const role = String(staffData?.role || staffData?.roleNormalized || staffData?.staffType || "")
        .toLowerCase()
        .replace(/[\s_-]/g, "");
    if ([
        "superadmin", "devadmin", "developer", "developeradmin", "master", "owner", "admin",
        "branchadmin", "branchmanager", "manager", "chef",
    ].includes(role)) {
        return true;
    }
    const rawPerms = staffData?.permissions;
    const perms = rawPerms && typeof rawPerms === "object"
        ? (rawPerms.permissions && typeof rawPerms.permissions === "object" ? rawPerms.permissions : rawPerms)
        : {};
    return perms.menu === true || perms.manageMenu === true || perms.canEditMenu === true || perms.inventory === true;
}

function _assertBranchAccess(staffData, branchId) {
    if (!branchId || _isSuperAdmin(staffData)) return;
    if (!hasAssignedBranchAccess(staffData, [branchId])) {
        throw new HttpsError("permission-denied", `Staff member does not have access to branch ${branchId}`);
    }
}

function _assertMenuItemAccess(staffData, itemData, branchId, actionName) {
    if (_isSuperAdmin(staffData)) return;
    if (!_canManageMenu(staffData)) {
        throw new HttpsError("permission-denied", `Menu management permission is required for ${actionName}`);
    }
    if (branchId) {
        _assertBranchAccess(staffData, branchId);
        return;
    }
    const itemBranches = Array.isArray(itemData?.branchIds) ? itemData.branchIds.filter(Boolean) : [];
    if (itemBranches.length > 0 && !hasAssignedBranchAccess(staffData, itemBranches)) {
        throw new HttpsError("permission-denied", `Staff member does not have access to this menu item's branches`);
    }
}

function _deriveMasterAvailability(channelMap, fallback = true) {
    if (!channelMap || typeof channelMap !== "object") return fallback;
    const values = Object.values(channelMap).filter((v) => typeof v === "boolean");
    if (values.length === 0) return fallback;
    return values.some((v) => v === true);
}

async function _loadAggregatorBySource(sourceKey) {
    const clean = String(sourceKey || "").toLowerCase().trim();
    if (!clean) return null;
    const direct = await db.collection("aggregators").doc(clean).get();
    if (direct.exists) {
        const cfg = { id: direct.id, ...direct.data() };
        return resolveCredentials(cfg);
    }
    const bySource = await db.collection("aggregators").where("sourceKey", "==", clean).limit(1).get();
    if (bySource.empty) return null;
    const doc = bySource.docs[0];
    return resolveCredentials({ id: doc.id, ...doc.data() });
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
        if (orderApi.enabled !== true) {
            continue;
        }

        const vendorId = resolveStoreIdForBranch(orderApi, [branchId]);
        const apiKey = orderApi.apiKey;
        const apiSecret = orderApi.apiSecret;
        const chainId = orderApi.chainId;
        const environment = orderApi.environment || "sandbox";
        const baseUrlOverride = orderApi.baseUrl || "";

        try {
            let res = null;
            const aggSource = (config.sourceKey || config.id || "").toLowerCase().trim();
            if (aggSource === "talabat") {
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
                        authMode: orderApi.authMode || "",
                    });
                }
            } else if (aggSource === "keeta") {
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
                        apiProfile: orderApi.apiProfile || "",
                    });
                }
            } else if (aggSource === "snoonu") {
                res = await updateSnoonuStoreStatus({
                    apiKey,
                    merchantId: vendorId,
                    status: normStatus,
                    environment,
                });
            } else if (aggSource === "rafeeq") {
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
        : ["pos", "kiosk", "web", "talabat", "keeta", "snoonu"];

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Fetch menu item & enforce menu/branch authorization
    const itemRef = db.collection("menu_items").doc(itemId);
    const itemSnap = await itemRef.get();
    if (!itemSnap.exists) {
        throw new HttpsError("not-found", `Menu item ${itemId} not found`);
    }
    const itemData = itemSnap.data() || {};
    if (request?._isInternalWorker !== true) {
        _assertMenuItemAccess(staff.data, itemData, branchId, "syncItemAvailability");
    }
    const sku = itemData.sku || itemSnap.id;

    // 2. Update Firestore channelAvailability (plus branch-scoped map when branchId is given)
    const existingAvail = itemData.channelAvailability && typeof itemData.channelAvailability === "object"
        ? itemData.channelAvailability
        : {};
    const updatedAvail = { ...existingAvail };
    targetChannels.forEach((ch) => {
        updatedAvail[ch] = avail;
    });

    const branchKey = typeof branchId === "string" ? branchId.trim() : "";
    const existingByBranch = itemData.channelAvailabilityByBranch && typeof itemData.channelAvailabilityByBranch === "object"
        ? itemData.channelAvailabilityByBranch
        : {};
    const updatePayload = {
        channelAvailability: updatedAvail,
        isAvailable: _deriveMasterAvailability(updatedAvail, itemData.isAvailable !== false),
        lastUpdated: FieldValue.serverTimestamp(),
        lastUpdatedBy: initiatedBy,
        ...(autoRestoreDaily !== undefined ? { autoRestoreDaily: Boolean(autoRestoreDaily) } : {}),
        ...(autoRestoreAt ? { autoRestoreAt: autoRestoreAt } : {}),
    };
    if (branchKey && branchKey !== "all") {
        updatePayload[`channelAvailabilityByBranch.${branchKey}`] = {
            ...(existingByBranch[branchKey] || {}),
            ...Object.fromEntries(targetChannels.map((ch) => [ch, avail])),
        };
    }
    await itemRef.update(updatePayload);

    // 3. Concurrently broadcast to external aggregator APIs using Promise.allSettled
    const externalChannels = targetChannels.filter((ch) => ["talabat", "keeta", "snoonu", "rafeeq"].includes(ch));

    const broadcastTasks = externalChannels.map(async (channel) => {
        try {
            if (channel === "talabat") {
                const config = await _loadAggregatorBySource("talabat");
                if (config) {
                    const orderApi = config.orderApiConfig || {};
                    const vendorId = (branchId && orderApi.branchStoreIds?.[branchId]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret) {
                        const res = await syncTalabatItemAvailability({
                            apiKey: orderApi.apiKey,
                            apiSecret: orderApi.apiSecret,
                            chainId: orderApi.chainId || "",
                            vendorId: vendorId || "",
                            storeId: orderApi.storeId || "",
                            sku: sku,
                            isAvailable: avail,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                            authMode: orderApi.authMode || "",
                        });
                        await _writeSyncLog(config.id || "talabat", "sync_item_86", branchId || "all", res, initiatedBy);
                        return { ...res, aggregator: "talabat", branchId: branchKey || "all" };
                    }
                }
                return { success: false, aggregator: "talabat", branchId: branchKey || "all", configured: false, message: "Talabat credentials not active" };
            }

            if (channel === "keeta") {
                const config = await _loadAggregatorBySource("keeta");
                if (config) {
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
                            apiProfile: orderApi.apiProfile || "",
                        });
                        await _writeSyncLog(config.id || "keeta", "sync_item_86", branchId || "all", res, initiatedBy);
                        return { ...res, aggregator: "keeta", branchId: branchKey || "all" };
                    }
                }
                return { success: false, aggregator: "keeta", branchId: branchKey || "all", configured: false, message: "Keeta credentials or Shop ID not active" };
            }

            if (channel === "snoonu") {
                const res = await syncSnoonuItemAvailability({
                    itemId: sku,
                    isAvailable: avail,
                });
                await _writeSyncLog("snoonu", "sync_item_86", branchId || "all", res, initiatedBy);
                return { ...res, aggregator: "snoonu", branchId: branchKey || "all" };
            }

            if (channel === "rafeeq") {
                const res = await syncRafeeqItemAvailability({
                    itemId: sku,
                    isAvailable: avail,
                });
                return { ...res, aggregator: "rafeeq", branchId: branchKey || "all" };
            }

            return { success: false, aggregator: channel, branchId: branchKey || "all", configured: false, manualActionRequired: true, message: `Automated availability sync is not supported for ${channel}. Saved in database.` };
        } catch (err) {
            const errRes = {
                success: false,
                aggregator: channel,
                error: err.message || String(err),
                retryable: err.retryable || false,
                statusCode: err.statusCode || 500,
            };
            await _writeSyncLog(channel, "sync_item_86", branchId || "all", errRes, initiatedBy);

            const isRetryWorker = request._isInternalWorker === true && request.data?._fromRetryQueue === true;
            if (isRetryWorker) {
                throw err;
            }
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
    if (request._isInternalWorker === true && request.data?._fromRetryQueue === true) {
        const rejected = settled.find((s) => s.status === "rejected");
        if (rejected) throw rejected.reason;
    }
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
        db.collection("menu_categories").get(),
    ]);

    const menuItems = itemsSnap.docs
        .map((d) => ({ id: d.id, ...d.data() }))
        .filter((item) => item.isActive !== false && item.isDeleted !== true);
    const categories = categoriesSnap.docs
        .map((d) => ({ id: d.id, ...d.data() }))
        .filter((cat) => cat.isActive !== false && cat.isDeleted !== true);

    const targetAggregators = aggregatorId ? [aggregatorId] : ["talabat", "keeta", "snoonu"];
    const results = [];

    for (const aggId of targetAggregators) {
        let config = null;
        try {
            config = await _loadAggregatorBySource(aggId);
            if (!config) continue;

            const orderApi = config.orderApiConfig || {};
            const storeId = resolveStoreIdForBranch(orderApi, [branchId]);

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
                    authMode: orderApi.authMode || "",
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
                    apiProfile: orderApi.apiProfile || "",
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
                await _writeSyncLog(config.id || aggId, "push_catalog", branchId, res, initiatedBy);
            }
        } catch (err) {
            const errRes = { success: false, aggregator: aggId, error: err.message || String(err) };
            results.push(errRes);
            await _writeSyncLog(config?.id || aggId, "push_catalog", branchId, errRes, initiatedBy);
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
    if (!_canManagePromotions(staff.data)) {
        throw new HttpsError(
            "permission-denied",
            "Promotion management permission is required to push coupons to aggregators."
        );
    }

    const { couponId, branchId } = request.data || {};
    const aggregatorId = String(request.data?.aggregatorId || "talabat").toLowerCase().trim();

    if (!couponId) {
        throw new HttpsError("invalid-argument", "couponId is required");
    }
    if (!branchId) {
        throw new HttpsError("invalid-argument", "branchId is required");
    }
    _assertBranchAccess(staff.data, branchId);

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";

    // 1. Fetch and validate coupon eligibility before pushing externally
    const couponSnap = await db.collection("coupons").doc(couponId).get();
    if (!couponSnap.exists) {
        throw new HttpsError("not-found", `Coupon ${couponId} not found`);
    }
    const rawCoupon = { id: couponSnap.id, ...couponSnap.data() };
    const normalizedCoupon = normalizeCouponDoc(rawCoupon, couponSnap.id);

    const eligibility = evaluateCouponEligibility(normalizedCoupon, {
        now: new Date(),
        branchId,
        channel: aggregatorId,
        skipStartCheck: true,
        skipMinSubtotal: true,
        skipUsageLimits: true,
    });
    if (!eligibility.eligible) {
        throw new HttpsError(
            "failed-precondition",
            `Coupon cannot be pushed to ${aggregatorId}: ${eligibility.message}`,
            { reason: eligibility.reason }
        );
    }

    // 2. Load aggregator config via canonical source lookup
    const config = await _loadAggregatorBySource(aggregatorId);
    if (!config) {
        throw new HttpsError("not-found", `Aggregator ${aggregatorId} not found`);
    }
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
                coupon: {
                    ...rawCoupon,
                    code: normalizedCoupon.code,
                    type: normalizedCoupon.type,
                    value: normalizedCoupon.value,
                    min_subtotal: normalizedCoupon.minSubtotal,
                    max_discount: normalizedCoupon.maxDiscount,
                    valid_from: normalizedCoupon.validFrom,
                    valid_until: normalizedCoupon.validUntil,
                    active: normalizedCoupon.active,
                    maxUses: normalizedCoupon.maxUses,
                    maxUsesPerUser: normalizedCoupon.maxUsesPerUser,
                },
                environment: orderApi.environment || "sandbox",
                baseUrlOverride: orderApi.baseUrl || "",
                authMode: orderApi.authMode || "",
            });
        } else {
            throw new HttpsError("unimplemented", `Promotion push is not supported for ${aggregatorId}`);
        }

        await _writeSyncLog(config.id || aggregatorId, "push_promotion", branchId, res, initiatedBy);
        return res;
    } catch (err) {
        const errRes = { success: false, aggregator: aggregatorId, error: err.message || String(err) };
        await _writeSyncLog(config?.id || aggregatorId, "push_promotion", branchId, errRes, initiatedBy);
        if (err instanceof HttpsError) throw err;
        if (err?.code === "validation") {
            throw new HttpsError("invalid-argument", err.message || String(err));
        }
        throw new HttpsError("internal", err.message || String(err));
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// 5. syncMenuItemToAggregators (Single Dish Price & Availability Push)
// ─────────────────────────────────────────────────────────────────────────────

async function handleSyncMenuItemToAggregators(request) {
    const staff = await _assertStaffUser(request, "syncMenuItemToAggregators");
    const {
        itemId,
        branchId,
        channelPrices,
        channelAvailability,
        aggregatorIds,
        replaceChannelPrices = false,
        currency: requestedCurrency,
    } = request.data || {};

    if (!itemId) {
        throw new HttpsError("invalid-argument", "itemId is required");
    }

    const initiatedBy = staff.data?.email || staff.data?.name || staff.id || "staff";
    const branchKey = typeof branchId === "string" ? branchId.trim() : "";

    // 1. Fetch menu item & enforce menu/branch authorization
    const itemRef = db.collection("menu_items").doc(itemId);
    const itemSnap = await itemRef.get();
    if (!itemSnap.exists) {
        throw new HttpsError("not-found", `Menu item ${itemId} not found`);
    }
    const itemData = itemSnap.data() || {};
    if (request?._isInternalWorker !== true) {
        _assertMenuItemAccess(staff.data, itemData, branchKey, "syncMenuItemToAggregators");
    }
    const sku = itemData.sku || itemSnap.id;
    const basePrice = Number(itemData.price || 0);
    // Support dishCost saved by DishEditScreenLarge as well as legacy cost/ingredientCost fields
    const foodCost = Number(itemData.dishCost ?? itemData.cost ?? itemData.ingredientCost ?? 0);
    const currency = String(requestedCurrency || itemData.currency || "QAR").trim().toUpperCase();

    // 2. Validate and sanitize channel prices (supports deletion of cleared overrides)
    const hasPricePayload = channelPrices !== undefined && channelPrices !== null && typeof channelPrices === "object";
    const mergedPrices = replaceChannelPrices ? {} : { ...(itemData.channelPrices || {}) };
    if (hasPricePayload) {
        for (const [ch, p] of Object.entries(channelPrices)) {
            const cleanCh = String(ch).trim().toLowerCase();
            if (!cleanCh) continue;
            if (p === null || p === undefined || p === "") {
                delete mergedPrices[cleanCh];
            } else {
                mergedPrices[cleanCh] = validateChannelPrice(p, basePrice, foodCost, currency);
            }
        }
    }

    const mergedAvail = {
        ...(itemData.channelAvailability && typeof itemData.channelAvailability === "object"
            ? itemData.channelAvailability
            : {}),
        ...(channelAvailability && typeof channelAvailability === "object"
            ? channelAvailability
            : {}),
    };
    const derivedMasterAvail = _deriveMasterAvailability(mergedAvail, itemData.isAvailable !== false);

    // Update Firestore if new prices or availability are passed
    if (hasPricePayload || channelAvailability) {
        const writePayload = {
            ...(hasPricePayload ? { channelPrices: Object.keys(mergedPrices).length > 0 ? mergedPrices : FieldValue.delete() } : {}),
            channelAvailability: mergedAvail,
            isAvailable: derivedMasterAvail,
            lastUpdated: FieldValue.serverTimestamp(),
            lastUpdatedBy: initiatedBy,
        };
        if (channelAvailability && branchKey && branchKey !== "all") {
            const existingByBranch = itemData.channelAvailabilityByBranch && typeof itemData.channelAvailabilityByBranch === "object"
                ? itemData.channelAvailabilityByBranch
                : {};
            writePayload[`channelAvailabilityByBranch.${branchKey}`] = {
                ...(existingByBranch[branchKey] || {}),
                ...channelAvailability,
            };
        }
        await itemRef.update(writePayload);
    }

    const targetItem = {
        ...itemData,
        id: itemId,
        sku: sku,
        channelPrices: mergedPrices,
        channelAvailability: mergedAvail,
        isAvailable: derivedMasterAvail,
    };

    const targetAggregators = Array.isArray(aggregatorIds) && aggregatorIds.length > 0
        ? aggregatorIds
        : ["talabat", "keeta", "snoonu"];

    const isPricePush = hasPricePayload;

    // 3. Concurrently execute sync tasks with Promise.allSettled (Isolated Failure Blast Radius)
    const syncTasks = targetAggregators.map(async (rawAggId) => {
        const aggId = String(rawAggId || "").trim().toLowerCase();
        try {
            if (aggId === "keeta") {
                const config = await _loadAggregatorBySource("keeta");
                if (config) {
                    const orderApi = config.orderApiConfig || {};
                    const shopId = (branchKey && orderApi.branchStoreIds?.[branchKey]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret && shopId) {
                        const res = isPricePush
                            ? await pushKeetaCatalog({
                                apiKey: orderApi.apiKey,
                                apiSecret: orderApi.apiSecret,
                                storeId: shopId,
                                menuItems: [targetItem],
                                categories: [],
                                branchId: branchKey,
                                environment: orderApi.environment || "sandbox",
                                baseUrlOverride: orderApi.baseUrl || "",
                                apiProfile: orderApi.apiProfile || "",
                                includeDisabledForSync: true,
                            })
                            : await syncKeetaItemAvailability({
                                apiKey: orderApi.apiKey,
                                apiSecret: orderApi.apiSecret,
                                storeId: shopId,
                                skuId: sku,
                                isAvailable: mergedAvail.keeta !== false,
                                environment: orderApi.environment || "sandbox",
                                baseUrlOverride: orderApi.baseUrl || "",
                                apiProfile: orderApi.apiProfile || "",
                            });
                        await _writeSyncLog(config.id || "keeta", isPricePush ? "sync_menu_item" : "sync_item_86", branchKey || "all", res, initiatedBy);
                        return { ...res, aggregator: "keeta", branchId: branchKey || "all" };
                    }
                    return {
                        success: false,
                        aggregator: "keeta",
                        branchId: branchKey || "all",
                        configured: false,
                        message: "Keeta API credentials or Shop ID not configured in settings",
                    };
                }
                return { success: false, aggregator: "keeta", branchId: branchKey || "all", configured: false, message: "Keeta configuration not found" };
            }

            if (aggId === "talabat") {
                const config = await _loadAggregatorBySource("talabat");
                if (config) {
                    const orderApi = config.orderApiConfig || {};
                    const vendorId = (branchKey && orderApi.branchStoreIds?.[branchKey]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && orderApi.apiSecret && vendorId) {
                        const isAvail = mergedAvail.talabat !== false;
                        const availRes = await syncTalabatItemAvailability({
                            apiKey: orderApi.apiKey,
                            apiSecret: orderApi.apiSecret,
                            chainId: orderApi.chainId || "",
                            vendorId: vendorId,
                            storeId: orderApi.storeId || "",
                            sku: sku,
                            isAvailable: isAvail,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                            authMode: orderApi.authMode || "",
                        });

                        let res = availRes;
                        if (isPricePush) {
                            const [allItemsSnap, catsSnap] = await Promise.all([
                                db.collection("menu_items").get(),
                                db.collection("menu_categories").get(),
                            ]);
                            const allItems = allItemsSnap.docs
                                .map((d) => (d.id === itemId ? targetItem : { id: d.id, ...d.data() }))
                                .filter((item) => item.id === itemId || (item.isActive !== false && item.isDeleted !== true));
                            const categories = catsSnap.docs
                                .map((d) => ({ id: d.id, ...d.data() }))
                                .filter((cat) => cat.isActive !== false && cat.isDeleted !== true);
                            res = await pushTalabatCatalog({
                                apiKey: orderApi.apiKey,
                                apiSecret: orderApi.apiSecret,
                                chainId: orderApi.chainId,
                                vendorId: vendorId,
                                menuItems: allItems,
                                categories,
                                branchId: branchKey,
                                environment: orderApi.environment || "sandbox",
                                baseUrlOverride: orderApi.baseUrl || "",
                                authMode: orderApi.authMode || "",
                            });
                        }
                        await _writeSyncLog(config.id || "talabat", isPricePush ? "sync_menu_item" : "sync_item_86", branchKey || "all", res, initiatedBy);
                        return { ...res, aggregator: "talabat", branchId: branchKey || "all" };
                    }
                    return {
                        success: false,
                        aggregator: "talabat",
                        branchId: branchKey || "all",
                        configured: false,
                        message: "Talabat API credentials or Vendor ID not configured in settings",
                    };
                }
                return { success: false, aggregator: "talabat", branchId: branchKey || "all", configured: false, message: "Talabat configuration not found" };
            }

            if (aggId === "snoonu") {
                const config = await _loadAggregatorBySource("snoonu");
                if (config) {
                    const orderApi = config.orderApiConfig || {};
                    const merchantId = (branchKey && orderApi.branchStoreIds?.[branchKey]) || orderApi.storeId;
                    if (orderApi.enabled && orderApi.apiKey && merchantId && isPricePush) {
                        const res = await pushSnoonuCatalog({
                            apiKey: orderApi.apiKey,
                            storeId: merchantId,
                            menuItems: [targetItem],
                            categories: [],
                            branchId: branchKey,
                            environment: orderApi.environment || "sandbox",
                            baseUrlOverride: orderApi.baseUrl || "",
                            includeDisabledForSync: true,
                        });
                        await _writeSyncLog(config.id || "snoonu", "sync_menu_item", branchKey || "all", res, initiatedBy);
                        return { ...res, aggregator: "snoonu", branchId: branchKey || "all" };
                    }
                    const stubRes = await syncSnoonuItemAvailability({
                        itemId: sku,
                        merchantId: merchantId || "",
                        isAvailable: mergedAvail.snoonu !== false,
                    });
                    await _writeSyncLog("snoonu", isPricePush ? "sync_menu_item" : "sync_item_86", branchKey || "all", stubRes, initiatedBy);
                    return {
                        ...stubRes,
                        aggregator: "snoonu",
                        branchId: branchKey || "all",
                        message: isPricePush
                            ? "Snoonu direct API credentials not configured. Saved in database for POS & Web; update Snoonu Merchant Portal manually."
                            : stubRes.message,
                    };
                }
                return { success: false, aggregator: "snoonu", branchId: branchKey || "all", configured: false, message: "Snoonu configuration not found" };
            }

            if (aggId === "rafeeq") {
                return {
                    success: false,
                    aggregator: "rafeeq",
                    branchId: branchKey || "all",
                    configured: false,
                    manualActionRequired: false,
                    message: "Rafeeq is last-mile dispatch only; catalog sync is not applicable.",
                };
            }

            return {
                success: false,
                aggregator: aggId,
                branchId: branchKey || "all",
                configured: false,
                manualActionRequired: true,
                message: `Automated catalog sync is not configured for ${aggId}. Changes are saved in database for POS & Web.`,
            };
        } catch (err) {
            const errRes = {
                success: false,
                aggregator: aggId,
                error: err.message || String(err),
                retryable: err.retryable || false,
                statusCode: err.statusCode || 500,
            };
            await _writeSyncLog(aggId, "sync_menu_item", branchId || "all", errRes, initiatedBy);

            const isRetryWorker = request._isInternalWorker === true && request.data?._fromRetryQueue === true;
            if (isRetryWorker) {
                throw err;
            }
            if (errRes.retryable || errRes.statusCode === 429 || errRes.statusCode >= 500) {
                await _enqueueSyncRetry({
                    aggregatorId: aggId,
                    action: "sync_menu_item",
                    itemId,
                    branchId,
                    payload: { channelPrices: mergedPrices, channelAvailability: mergedAvail },
                    reason: errRes.error,
                    statusCode: errRes.statusCode,
                });
            }
            return errRes;
        }
    });

    const settled = await Promise.allSettled(syncTasks);
    if (request._isInternalWorker === true && request.data?._fromRetryQueue === true) {
        const rejected = settled.find((s) => s.status === "rejected");
        if (rejected) throw rejected.reason;
    }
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
    const staff = await _assertStaffUser(request, "evaluateKitchenThrottling");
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
    _assertBranchAccess(staff.data, branchId);

    // 1. Fetch branch state
    const branchRef = db.collection("Branch").doc(branchId);
    const branchSnap = await branchRef.get();
    const branchData = branchSnap.exists ? branchSnap.data() || {} : {};
    const isCurrentlyThrottled = branchData.autoThrottled === true;

    // 2. Resolve active tickets count if not provided
    let count = typeof activeTicketCount === "number" ? activeTicketCount : null;
    if (count === null) {
        try {
            const openOrdersSnap = await db.collection("Orders")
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
        if (orderApi.enabled !== true) return null;
        const vendorId = resolveStoreIdForBranch(orderApi, [branchId]);
        if (!vendorId) return null;
        const aggSource = (config.sourceKey || config.id || "").toLowerCase().trim();

        try {
            if (aggSource === "talabat" && orderApi.apiKey && orderApi.apiSecret) {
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
                    authMode: orderApi.authMode || "",
                });
            }
            if (aggSource === "keeta" && orderApi.apiKey && orderApi.apiSecret) {
                return await updateKeetaStoreStatus({
                    apiKey: orderApi.apiKey,
                    apiSecret: orderApi.apiSecret,
                    storeId: vendorId,
                    status: targetStatus,
                    durationMinutes: decision.prep_time_buffer,
                    reason: decision.reason,
                    environment: orderApi.environment || "sandbox",
                    baseUrlOverride: orderApi.baseUrl || "",
                    apiProfile: orderApi.apiProfile || "",
                });
            }
            return null;
        } catch (err) {
            logger.error(`[KitchenThrottling] Error syncing ${aggSource} status: ${err.message}`);
            return { aggregator: aggSource, success: false, error: err.message };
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
    __private: {
        _assertBranchAccess,
        _isSuperAdmin,
        _canManagePromotions,
    },
};
