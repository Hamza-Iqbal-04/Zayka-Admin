"use strict";

/**
 * aggregatorCatalogClient.js
 * =============================
 * Handles catalog and menu push, channel pricing overrides, and promotion/coupon sync
 * across aggregators:
 *   - Talabat (Delivery Hero v2 Catalog API & Promotion API)
 *   - Keeta (Keeta SPU/SKU Catalog Sync API)
 */

const { logger } = require("firebase-functions");
const {
    executeRequest,
    createAxiosInstance,
    AggregatorApiError,
    resolveAggregatorBaseUrl,
    getTalabatAccessToken,
    getKeetaAccessToken,
    buildKeetaSignature,
    toPositiveNumber,
    toStr,
} = require("./baseAggregatorClient");

// ─────────────────────────────────────────────────────────────────────────────
// Payload Builders
// ─────────────────────────────────────────────────────────────────────────────

function _resolveBranchChannelAvailable(item, channel, branchId = "") {
    if (item.isAvailable === false) return false;
    if (branchId && Array.isArray(item.outOfStockBranches) && item.outOfStockBranches.includes(branchId)) {
        return false;
    }
    if (branchId && Array.isArray(item.manualOutOfStockBranches) && item.manualOutOfStockBranches.includes(branchId)) {
        return false;
    }
    if (branchId && Array.isArray(item.computedIngredientOutOfStockBranches) && item.computedIngredientOutOfStockBranches.includes(branchId)) {
        return false;
    }
    if (branchId && item.channelAvailabilityByBranch && typeof item.channelAvailabilityByBranch === "object") {
        const branchAvail = item.channelAvailabilityByBranch[branchId];
        if (branchAvail && typeof branchAvail === "object" && branchAvail[channel] === false) {
            return false;
        }
    }
    if (item.channelAvailability && item.channelAvailability[channel] === false) {
        return false;
    }
    return true;
}

/**
 * Build Delivery Hero v2 catalog JSON payload.
 *
 * By default (`excludeUnavailable: false`), 86'd / channel-disabled items remain
 * in the catalog payload with `isAvailable: false` so `PUT /catalog` never
 * permanently deletes them from the aggregator menu.
 *
 * @param {Array<object>} menuItems
 * @param {Array<object>} categories
 * @param {string} branchId
 * @param {{ excludeUnavailable?: boolean }} [options]
 * @returns {object} Delivery Hero Catalog payload
 */
function buildTalabatCatalogPayload(menuItems = [], categories = [], branchId = "", options = {}) {
    const excludeUnavailable = options.excludeUnavailable === true;
    const categoryMap = new Map();
    categories.forEach((cat) => {
        categoryMap.set(cat.id, {
            id: cat.id,
            name: cat.name || "Menu",
            name_ar: cat.name_ar || cat.name || "",
            sortOrder: typeof cat.sortOrder === "number" ? cat.sortOrder : 0,
            items: [],
        });
    });

    const defaultCategory = {
        id: "uncategorized",
        name: "General Menu",
        name_ar: "القائمة العامة",
        sortOrder: 999,
        items: [],
    };

    let totalItemsAdded = 0;

    menuItems.forEach((item) => {
        // Check branch access if item specifies branchIds
        if (branchId && Array.isArray(item.branchIds) && item.branchIds.length > 0) {
            if (!item.branchIds.includes(branchId)) return;
        }

        const isTalabatAvailable = _resolveBranchChannelAvailable(item, "talabat", branchId);
        if (!isTalabatAvailable && excludeUnavailable) {
            return;
        }

        // Price override resolution
        let price = toPositiveNumber(item.price);
        if (item.channelPrices && toPositiveNumber(item.channelPrices.talabat) > 0) {
            price = toPositiveNumber(item.channelPrices.talabat);
        }

        const sku = toStr(item.sku || item.id);
        const name = toStr(item.name, "Item");
        const nameAr = toStr(item.name_ar || item.name, name);
        const description = toStr(item.description, "");
        const descriptionAr = toStr(item.description_ar, description);

        // Variants / Modifiers
        const modifierGroups = [];
        if (item.variants && typeof item.variants === "object") {
            const optionsList = Object.entries(item.variants).map(([vId, vData]) => ({
                id: vId,
                name: toStr(vData.name, "Variant"),
                price: toPositiveNumber(vData.variantprice || vData.price),
                available: true,
            }));
            if (optionsList.length > 0) {
                modifierGroups.push({
                    id: `group_${sku}`,
                    name: "Options",
                    minChoices: 0,
                    maxChoices: 1,
                    options: optionsList,
                });
            }
        }

        const catalogItem = {
            id: sku,
            name,
            name_ar: nameAr,
            description,
            description_ar: descriptionAr,
            price,
            isAvailable: isTalabatAvailable,
            imageUrl: toStr(item.imageUrl),
            modifierGroups: modifierGroups.length > 0 ? modifierGroups : undefined,
        };

        const catId = item.categoryId;
        if (catId && categoryMap.has(catId)) {
            categoryMap.get(catId).items.push(catalogItem);
            totalItemsAdded++;
        } else {
            defaultCategory.items.push(catalogItem);
            totalItemsAdded++;
        }
    });

    const categoryList = Array.from(categoryMap.values()).filter((cat) => cat.items.length > 0);
    if (defaultCategory.items.length > 0) {
        categoryList.push(defaultCategory);
    }
    categoryList.sort((a, b) => a.sortOrder - b.sortOrder);

    return {
        categories: categoryList,
        totalItems: totalItemsAdded,
    };
}

/**
 * Build Keeta SPU / SKU catalog payload.
 *
 * @param {Array<object>} menuItems
 * @param {Array<object>} categories
 * @param {string} branchId
 * @returns {object} Keeta Merchant Catalog payload
 */
function buildKeetaCatalogPayload(menuItems = [], categories = [], branchId = "", options = {}) {
    const excludeUnavailable = options.includeDisabledForSync === true ? false : options.excludeUnavailable === true;
    const items = [];

    menuItems.forEach((item) => {
        if (branchId && Array.isArray(item.branchIds) && item.branchIds.length > 0) {
            if (!item.branchIds.includes(branchId)) return;
        }

        const isKeetaAvailable = _resolveBranchChannelAvailable(item, "keeta", branchId);
        if (!isKeetaAvailable && excludeUnavailable) {
            return;
        }

        let price = toPositiveNumber(item.price);
        if (item.channelPrices && toPositiveNumber(item.channelPrices.keeta) > 0) {
            price = toPositiveNumber(item.channelPrices.keeta);
        }

        const skuId = toStr(item.sku || item.id);
        const name = toStr(item.name, "Item");

        items.push({
            spuId: skuId,
            skuId: skuId,
            name: name,
            price: price,
            status: isKeetaAvailable ? "available" : "sold_out",
            categoryId: toStr(item.categoryId),
            description: toStr(item.description),
            imageUrl: toStr(item.imageUrl),
        });
    });

    return {
        items,
        totalItems: items.length,
    };
}

/**
 * Build Snoonu Merchant Catalog payload.
 *
 * @param {Array<object>} menuItems
 * @param {Array<object>} categories
 * @param {string} branchId
 * @param {{ excludeUnavailable?: boolean }} [options]
 * @returns {object} Snoonu Catalog payload
 */
function buildSnoonuCatalogPayload(menuItems = [], categories = [], branchId = "", options = {}) {
    const excludeUnavailable = options.includeDisabledForSync === true ? false : options.excludeUnavailable === true;
    const items = [];

    menuItems.forEach((item) => {
        if (branchId && Array.isArray(item.branchIds) && item.branchIds.length > 0) {
            if (!item.branchIds.includes(branchId)) return;
        }

        const isSnoonuAvailable = _resolveBranchChannelAvailable(item, "snoonu", branchId);
        if (!isSnoonuAvailable && excludeUnavailable) {
            return;
        }

        let price = toPositiveNumber(item.price);
        if (item.channelPrices && toPositiveNumber(item.channelPrices.snoonu) > 0) {
            price = toPositiveNumber(item.channelPrices.snoonu);
        }

        const sku = toStr(item.sku || item.id);
        const name = toStr(item.name, "Item");
        const nameAr = toStr(item.name_ar || item.name, name);
        const description = toStr(item.description, "");
        const descriptionAr = toStr(item.description_ar, description);

        items.push({
            id: sku,
            name,
            name_ar: nameAr,
            description,
            description_ar: descriptionAr,
            price,
            is_available: isSnoonuAvailable,
            image_url: toStr(item.imageUrl),
            category_id: toStr(item.categoryId),
        });
    });

    return {
        items,
        totalItems: items.length,
    };
}

// ─────────────────────────────────────────────────────────────────────────────
// Public APIs
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Push full menu catalog to Talabat.
 */
async function pushTalabatCatalog({
    apiKey,
    apiSecret,
    chainId,
    vendorId,
    storeId,
    menuItems = [],
    categories = [],
    branchId = "",
    environment = "sandbox",
    baseUrlOverride = "",
    authMode = "",
}) {
    const baseUrl = resolveAggregatorBaseUrl("talabat", environment, baseUrlOverride);
    let auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode });
    const axiosInstance = createAxiosInstance(baseUrl);

    const targetVendorId = toStr(vendorId || storeId);
    if (!targetVendorId) {
        throw new AggregatorApiError("Talabat vendorId or storeId is required", "validation", 400, false);
    }

    const { categories: catalogCategories, totalItems } = buildTalabatCatalogPayload(menuItems, categories, branchId);

    const endpoint = chainId
        ? `/v2/chains/${encodeURIComponent(chainId)}/vendors/${encodeURIComponent(targetVendorId)}/catalog`
        : `/v2/catalog`;

    const payload = {
        vendorId: targetVendorId,
        chainId: chainId || undefined,
        categories: catalogCategories,
    };

    await executeRequest(
        "talabat",
        "pushCatalog",
        () => axiosInstance.put(endpoint, payload, {
            headers: {
                Authorization: `Bearer ${auth.token}`,
                "Content-Type": "application/json",
            },
        }),
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode, forceRefresh: true });
            },
        }
    );

    logger.info(`[TalabatCatalog] Pushed catalog with ${totalItems} items across ${catalogCategories.length} categories for vendor ${targetVendorId}`);
    return {
        success: true,
        aggregator: "talabat",
        vendorId: targetVendorId,
        itemCount: totalItems,
        categoryCount: catalogCategories.length,
        message: `Catalog pushed to Talabat (${totalItems} items)`,
    };
}

/**
 * Push catalog batch update to Keeta.
 */
async function pushKeetaCatalog({
    apiKey,
    apiSecret,
    storeId,
    menuItems = [],
    categories = [],
    branchId = "",
    environment = "sandbox",
    baseUrlOverride = "",
    apiProfile = "",
    includeDisabledForSync = false,
}) {
    const baseUrl = resolveAggregatorBaseUrl("keeta", environment, baseUrlOverride);
    let auth = await getKeetaAccessToken({ apiKey, apiSecret, baseUrl, apiProfile });
    const axiosInstance = createAxiosInstance(baseUrl);

    const shopId = toStr(storeId);
    if (!shopId) {
        throw new AggregatorApiError("Keeta shopId is required", "validation", 400, false);
    }

    const { items, totalItems } = buildKeetaCatalogPayload(menuItems, categories, branchId, { includeDisabledForSync });
    const payload = { shopId, items };

    await executeRequest(
        "keeta",
        "pushCatalog",
        () => {
            if (auth.profile === "open_platform") {
                const path = "/api/open/product/sku/batchUpdate";
                const signedBody = {
                    appId: toStr(apiKey),
                    accessToken: auth.token,
                    timestamp: Math.floor(Date.now() / 1000),
                    ...payload,
                };
                signedBody.sig = buildKeetaSignature(`${baseUrl}${path}`, signedBody, apiSecret);
                return axiosInstance.post(path, signedBody, {
                    headers: { Authorization: `Bearer ${auth.token}`, "Content-Type": "application/json" },
                });
            }
            return axiosInstance.post("/open/api/v1/merchantUpdate", payload, {
                headers: { Authorization: `Bearer ${auth.token}`, "Content-Type": "application/json" },
            });
        },
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getKeetaAccessToken({ apiKey, apiSecret, baseUrl, apiProfile, forceRefresh: true });
            },
        }
    );

    logger.info(`[KeetaCatalog] Pushed ${totalItems} items for shop ${shopId}`);
    return {
        success: true,
        aggregator: "keeta",
        storeId: shopId,
        itemCount: totalItems,
        message: `Catalog pushed to Keeta (${totalItems} items)`,
    };
}

/**
 * Push catalog batch update to Snoonu.
 */
async function pushSnoonuCatalog({
    apiKey,
    storeId,
    menuItems = [],
    categories = [],
    branchId = "",
    environment = "sandbox",
    baseUrlOverride = "",
    includeDisabledForSync = false,
}) {
    const baseUrl = resolveAggregatorBaseUrl("snoonu", environment, baseUrlOverride);
    const axiosInstance = createAxiosInstance(baseUrl);

    const merchantId = toStr(storeId);
    if (!merchantId) {
        throw new AggregatorApiError("Snoonu merchantId/storeId is required", "validation", 400, false);
    }

    const { items, totalItems } = buildSnoonuCatalogPayload(menuItems, categories, branchId, { includeDisabledForSync });

    const payload = {
        merchant_id: merchantId,
        items,
    };

    try {
        await executeRequest(
            "snoonu",
            "pushCatalog",
            () => axiosInstance.post("/partner/v1/menu/items", payload, {
                headers: {
                    Authorization: `Bearer ${apiKey}`,
                    "X-Api-Key": apiKey,
                    "Content-Type": "application/json",
                },
            }),
            { maxRetries: 2 }
        );

        logger.info(`[SnoonuCatalog] Pushed ${totalItems} items for merchant ${merchantId}`);
        return {
            success: true,
            aggregator: "snoonu",
            storeId: merchantId,
            itemCount: totalItems,
            message: `Catalog pushed to Snoonu (${totalItems} items)`,
        };
    } catch (err) {
        logger.error(`[SnoonuCatalog] Failed to push catalog to ${merchantId}:`, err.message);
        throw err;
    }
}

/**
 * Build and validate Talabat promotion payload from a coupon document.
 *
 * Explicitly validates:
 * - non-empty coupon code
 * - type is strictly 'fixed' (or alias 'flat') or 'percentage'
 * - value > 0 (and <= 100 for percentage)
 * - valid date ordering when both start and end are provided
 * Maps max_discount, maxUses, and maxUsesPerUser when positive and records
 * any vendor-schema compatibility warnings.
 */
function buildTalabatPromotionPayload(coupon = {}, targetVendorId = "") {
    const vendorId = toStr(targetVendorId);
    if (!vendorId) {
        throw new AggregatorApiError("Talabat vendorId or storeId is required", "validation", 400, false);
    }

    const code = toStr(coupon.code).toUpperCase();
    if (!code) {
        throw new AggregatorApiError("Coupon code is required", "validation", 400, false);
    }

    const rawType = toStr(coupon.type).toLowerCase();
    let type = null;
    if (rawType === "fixed" || rawType === "flat") {
        type = "AMOUNT";
    } else if (rawType === "percentage") {
        type = "PERCENTAGE";
    } else {
        throw new AggregatorApiError(
            `Unsupported coupon type "${rawType || "unknown"}". Expected "fixed" or "percentage".`,
            "validation",
            400,
            false
        );
    }

    const rawValue = coupon.value !== undefined && coupon.value !== null ? coupon.value : coupon.discount;
    const value = Number(rawValue);
    if (!Number.isFinite(value) || value <= 0) {
        throw new AggregatorApiError("Coupon value must be a finite number greater than 0", "validation", 400, false);
    }
    if (type === "PERCENTAGE" && value > 100) {
        throw new AggregatorApiError("Percentage coupon value cannot exceed 100", "validation", 400, false);
    }

    const minBasketValue = toPositiveNumber(coupon.min_subtotal ?? coupon.minOrderValue);
    const maxDiscount = toPositiveNumber(coupon.max_discount ?? coupon.maxDiscount);
    const maxUses = Math.floor(toPositiveNumber(coupon.maxUses ?? coupon.max_uses));
    const maxUsesPerUser = Math.floor(toPositiveNumber(coupon.maxUsesPerUser ?? coupon.max_uses_per_user));

    const toIso = (val, fallbackMs = null) => {
        if (val !== null && val !== undefined && val !== "") {
            const d = new Date(typeof val.toDate === "function" ? val.toDate() : val);
            if (Number.isNaN(d.getTime())) {
                throw new AggregatorApiError("Invalid coupon date value", "validation", 400, false);
            }
            return d.toISOString();
        }
        return fallbackMs !== null ? new Date(fallbackMs).toISOString() : null;
    };

    const startDate = toIso(coupon.valid_from ?? coupon.startDate, Date.now());
    const endDate = toIso(coupon.valid_until ?? coupon.endDate, Date.now() + 30 * 86400000);
    if (new Date(startDate).getTime() > new Date(endDate).getTime()) {
        throw new AggregatorApiError("Coupon valid_from must be before valid_until", "validation", 400, false);
    }

    const payload = {
        code,
        type,
        value,
        minimum_order_value: minBasketValue,
        start_time: startDate,
        end_time: endDate,
        is_active: coupon.active !== undefined ? coupon.active !== false : coupon.isActive !== false,
        vendor_ids: [vendorId],
    };

    const warnings = [];
    if (maxDiscount > 0) {
        payload.max_discount_amount = maxDiscount;
    }
    if (maxUses > 0) {
        payload.usage_limit = maxUses;
        warnings.push("usage_limit mapped from maxUses; verify Talabat tenant promotion schema support.");
    }
    if (maxUsesPerUser > 0) {
        payload.usage_limit_per_customer = maxUsesPerUser;
        warnings.push("usage_limit_per_customer mapped from maxUsesPerUser; verify Talabat tenant promotion schema support.");
    }

    return { payload, code, warnings };
}

/**
 * Push promotion / coupon to Talabat.
 */
async function pushTalabatPromotion({
    apiKey,
    apiSecret,
    chainId,
    vendorId,
    storeId,
    coupon,
    environment = "sandbox",
    baseUrlOverride = "",
    authMode = "",
}) {
    const targetVendorId = toStr(vendorId || storeId);
    const { payload, code, warnings } = buildTalabatPromotionPayload(coupon, targetVendorId);

    const baseUrl = resolveAggregatorBaseUrl("talabat", environment, baseUrlOverride);
    let auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode });
    const axiosInstance = createAxiosInstance(baseUrl);

    const endpoint = chainId
        ? `/v2/chains/${encodeURIComponent(chainId)}/vendors/${encodeURIComponent(targetVendorId)}/promotions`
        : `/v2/promotions`;

    await executeRequest(
        "talabat",
        "pushPromotion",
        () => axiosInstance.put(endpoint, payload, {
            headers: {
                Authorization: `Bearer ${auth.token}`,
                "Content-Type": "application/json",
            },
        }),
        {
            maxRetries: 2,
            tokenCacheKey: auth.cacheKey,
            onAuthRefresh: async () => {
                auth = await getTalabatAccessToken({ apiKey, apiSecret, baseUrl, authMode, forceRefresh: true });
            },
        }
    );

    logger.info(`[TalabatPromo] Successfully pushed promotion ${code} to vendor ${targetVendorId}`);
    return {
        success: true,
        aggregator: "talabat",
        vendorId: targetVendorId,
        couponCode: code,
        warnings,
        message: `Promotion ${code} pushed to Talabat`,
    };
}

module.exports = {
    buildTalabatCatalogPayload,
    buildKeetaCatalogPayload,
    buildSnoonuCatalogPayload,
    buildTalabatPromotionPayload,
    pushTalabatCatalog,
    pushKeetaCatalog,
    pushSnoonuCatalog,
    pushTalabatPromotion,
};
